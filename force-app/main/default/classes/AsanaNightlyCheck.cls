/**
 * Nightly safety net. Reads every task of each mapped project from Asana (not only recent
 * changes) and compares it with its Copado user story, repairing drift the regular sync missed:
 *  - The task changed in Asana since its story was last synced, or has no story yet: applied to
 *    Copado through AsanaTaskSync, exactly like a poll.
 *  - The task has not changed, but a two-way field differs: Copado's value is newer and never
 *    reached Asana, so it is queued in the Asana outbox (AsanaTaskSync.copadoAhead).
 * Linked stories whose task is no longer in their project (deleted, or moved out) are reported,
 * never changed. With subtask sync on, the subtasks of every task that has subtasks, or whose
 * story has Copado tasks, are reconciled too (AsanaSubtaskSync), which also catches what the
 * poll's events feed missed. With single-select fields mapped to Copado sprints or releases
 * (AsanaPlanning), a first job matches the fields' options with the records of mapped Copado
 * projects: an option renamed in Asana renames its records (renaming an option does not change any
 * task, so only this check sees it), and records without an option take the option of their name,
 * or are queued to get one. Sync log rows older than the retention period are deleted. Each repair is
 * logged with Direction "Nightly", and the run ends with one summary row.
 *
 * One page of 50 tasks per job, chained. Schedule with AsanaSetup.scheduleNightlyCheck().
 */
public without sharing class AsanaNightlyCheck implements Queueable, Database.AllowsCallouts {
    /** Story names listed in the summary; the rest are counted. */
    private static final Integer MAX_LISTED = 20;
    @TestVisible
    private static final Integer PAGE_SIZE = 50;

    @TestVisible
    private Integer projectIndex = 0;
    @TestVisible
    private String offset;
    private Set<String> seenGids = new Set<String>();
    private Integer checked = 0;
    private Integer fromAsana = 0;
    private Integer toAsana = 0;
    private Integer subtaskChanges = 0;
    @TestVisible
    private Boolean planningChecked = false;
    private Integer planningChanges = 0;
    private List<String> notFound = new List<String>();
    private List<String> failedProjects = new List<String>();

    public void execute(QueueableContext context) {
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        if (!cfg.syncEnabled) {
            return;
        }
        if (!planningChecked) {
            planningChecked = true;
            if (!AsanaPlanning.mappings(cfg).isEmpty()) {
                // A job of its own: its DML would forbid the task page's callouts.
                checkPlanning(cfg);
                AsanaSyncLogger.flush();
                if (!Test.isRunningTest()) {
                    System.enqueueJob(this);
                }
                return;
            }
        }
        if (projectIndex < cfg.projects.size()) {
            checkPage(cfg.projects[projectIndex], cfg.syncSubtasks);
        }
        Boolean finished = projectIndex >= cfg.projects.size();
        if (finished) {
            Integer purged = purgeLogs(cfg.logRetentionDays);
            AsanaSyncLogger.log(
                AsanaSyncLogger.NIGHTLY,
                failedProjects.isEmpty() ? AsanaSyncLogger.SUCCESS : AsanaSyncLogger.ERROR,
                null,
                null,
                summary(cfg.projects.size(), purged, cfg.logRetentionDays)
            );
        }
        AsanaSyncLogger.flush();
        if (finished) {
            AsanaOutbox.drainSoon(); // send what was queued now rather than at the next poll
            AsanaWebhooks.checkSoon(); // instant sync: re-register webhooks Asana dropped
        } else if (!Test.isRunningTest()) {
            System.enqueueJob(this); // tests cannot chain queueables
        }
    }

    private void checkPage(AsanaSyncConfig.ProjectMapping project, Boolean withSubtasks) {
        Boolean projectDone;
        try {
            AsanaClient.ListPage page = new AsanaClient()
                .getPage(
                    '/tasks' +
                    AsanaClient.query(
                        new Map<String, String>{
                            'project' => project.projectGid,
                            'opt_fields' => AsanaClient.TASK_FIELDS,
                            'limit' => String.valueOf(PAGE_SIZE)
                        }
                    ),
                    offset
                );
            List<AsanaTask> tasks = AsanaTask.fromList(page.data);
            for (AsanaTask task : tasks) {
                seenGids.add(task.gid);
            }
            checked += tasks.size();
            // Every callout before any DML: read the subtask lists now, apply them after the tasks.
            Map<String, List<AsanaSubtaskSync.Subtask>> subtasks = withSubtasks
                ? readSubtasks(tasks)
                : new Map<String, List<AsanaSubtaskSync.Subtask>>();

            AsanaTaskSync sync = new AsanaTaskSync(AsanaSyncLogger.NIGHTLY);
            AsanaTaskSync.Result result = sync.apply(tasks, project.projectGid);
            fromAsana += result.created + result.updated + result.adopted;
            AsanaOutbox.record(result.outbound);
            Map<Id, Set<String>> ahead = sync.copadoAhead(tasks, project.projectGid);
            AsanaOutbox.record(ahead);
            toAsana += ahead.size();
            if (!subtasks.isEmpty()) {
                AsanaSubtaskSync.Result subtaskResult = new AsanaSubtaskSync(AsanaSyncLogger.NIGHTLY)
                    .reconcile(subtasks);
                AsanaOutbox.record(subtaskResult.outbound);
                subtaskChanges +=
                    subtaskResult.created +
                    subtaskResult.updated +
                    subtaskResult.unlinked +
                    subtaskResult.outbound.size();
            }

            offset = page.nextOffset;
            projectDone = offset == null;
            if (projectDone) {
                reportMissing(project.projectGid);
            }
        } catch (Exception e) {
            projectDone = true; // the next night tries again; nothing about this project is reported missing
            failedProjects.add(project.label());
            AsanaSyncLogger.log(
                AsanaSyncLogger.NIGHTLY,
                AsanaSyncLogger.ERROR,
                null,
                null,
                'Nightly check of Asana ' +
                    project.label() +
                    ' failed; it is checked again next night: ' +
                    e.getMessage()
            );
        }
        if (projectDone) {
            projectIndex++;
            offset = null;
            seenGids.clear();
        }
    }

    /**
     * Matches each planning field's options with the sprints or releases of mapped Copado projects:
     * renames records after their option, links unlinked records to the option of their name, and
     * queues the rest to get an option. Reads every field first, then saves.
     */
    private void checkPlanning(AsanaSyncConfig cfg) {
        Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        AsanaPlanning.Options options = new AsanaPlanning.Options(new AsanaClient());
        List<AsanaSyncConfig.FieldMapping> readMappings = new List<AsanaSyncConfig.FieldMapping>();
        List<List<Map<String, Object>>> readOptions = new List<List<Map<String, Object>>>();
        for (AsanaSyncConfig.FieldMapping m : AsanaPlanning.mappings(cfg)) {
            try {
                readOptions.add(options.all(m.customFieldGid));
                readMappings.add(m);
            } catch (Exception e) {
                AsanaSyncLogger.log(
                    AsanaSyncLogger.NIGHTLY,
                    AsanaSyncLogger.ERROR,
                    null,
                    null,
                    'Nightly check could not read the options of ' +
                        m.label() +
                        '; checked again next night: ' +
                        e.getMessage()
                );
            }
        }
        Set<String> projectNames = new Set<String>();
        for (AsanaSyncConfig.ProjectMapping p : cfg.projects) {
            if (String.isNotBlank(p.copadoProjectName)) {
                projectNames.add(p.copadoProjectName);
            }
        }
        List<SObject> updates = new List<SObject>();
        List<String> messages = new List<String>();
        Map<Id, Set<String>> queue = new Map<Id, Set<String>>();
        for (Integer f = 0; f < readMappings.size(); f++) {
            AsanaSyncConfig.FieldMapping m = readMappings[f];
            String target = AsanaPlanning.targetOf(storyFields.get(m.copadoField.toLowerCase()).getDescribe());
            String noun = AsanaPlanning.noun(target);
            Map<String, Map<String, Object>> byGid = new Map<String, Map<String, Object>>();
            Map<String, Map<String, Object>> byName = new Map<String, Map<String, Object>>();
            for (Map<String, Object> option : readOptions[f]) {
                byGid.put((String) option.get('gid'), option);
                if (option.get('name') != null) {
                    byName.put(((String) option.get('name')).toLowerCase(), option);
                }
            }
            List<SObject> records = Database.query(
                'SELECT Id, Name, Asana_Option_Gid__c FROM ' +
                    String.escapeSingleQuotes(target) +
                    ' WHERE copado__Project__r.Name IN :projectNames ORDER BY CreatedDate LIMIT 2000'
            );
            Set<Id> ids = new Map<Id, SObject>(records).keySet();
            Map<Id, Set<String>> waiting = AsanaOutbox.waitingFields(ids);
            for (SObject record : records) {
                String gid = (String) record.get('Asana_Option_Gid__c');
                String name = (String) record.get('Name');
                Map<String, Object> option = gid == null ? byName.get(name.toLowerCase()) : byGid.get(gid);
                if (gid != null && option != null && m.isInbound() && !waiting.containsKey(record.Id)) {
                    String optionName = ((String) option.get('name')).abbreviate(80);
                    if (!optionName.equals(name)) {
                        record.put('Name', optionName);
                        record.put('Asana_Last_Synced__c', Datetime.now());
                        updates.add(record);
                        messages.add(
                            'Renamed Copado ' + noun + ' "' + name + '" after its Asana option "' + optionName + '".'
                        );
                    }
                } else if (gid == null && option != null) {
                    record.put('Asana_Option_Gid__c', option.get('gid'));
                    record.put('Asana_Last_Synced__c', Datetime.now());
                    updates.add(record);
                    messages.add('Linked Copado ' + noun + ' "' + name + '" to the Asana option of the same name.');
                } else if (gid == null && m.isOutbound()) {
                    queue.put(record.Id, new Set<String>{ AsanaPlanning.CREATE });
                }
            }
        }
        if (!updates.isEmpty()) {
            AsanaSyncContext.inboundInProgress = true; // not changes to send back to Asana
            try {
                Database.SaveResult[] results = Database.update(updates, false);
                for (Integer i = 0; i < results.size(); i++) {
                    Boolean ok = results[i].isSuccess();
                    planningChanges += ok ? 1 : 0;
                    AsanaSyncLogger.log(
                        AsanaSyncLogger.NIGHTLY,
                        ok ? AsanaSyncLogger.SUCCESS : AsanaSyncLogger.ERROR,
                        (String) updates[i].get('Asana_Option_Gid__c'),
                        updates[i].Id,
                        ok ? messages[i] : messages[i] + ' Not saved: ' + results[i].getErrors()[0].getMessage()
                    );
                }
            } finally {
                AsanaSyncContext.inboundInProgress = false;
            }
        }
        if (!queue.isEmpty()) {
            AsanaOutbox.record(queue);
            planningChanges += queue.size();
        }
    }

    /** Subtask lists of the page's top-level tasks that have subtasks, or whose story has Copado tasks. */
    private static Map<String, List<AsanaSubtaskSync.Subtask>> readSubtasks(List<AsanaTask> tasks) {
        Set<String> parents = new Set<String>();
        Set<String> topLevel = new Set<String>();
        for (AsanaTask task : tasks) {
            if (task.parentGid == null && task.resourceSubtype != 'section') {
                topLevel.add(task.gid);
                if (task.numSubtasks != null && task.numSubtasks > 0) {
                    parents.add(task.gid);
                }
            }
        }
        for (copado__User_Story_Task__c task : [
            SELECT copado__User_Story__r.Asana_Task_Gid__c
            FROM copado__User_Story_Task__c
            WHERE copado__User_Story__r.Asana_Task_Gid__c IN :topLevel
        ]) {
            parents.add(task.copado__User_Story__r.Asana_Task_Gid__c);
        }
        Map<String, List<AsanaSubtaskSync.Subtask>> result = new Map<String, List<AsanaSubtaskSync.Subtask>>();
        AsanaClient client = new AsanaClient();
        for (String parentGid : parents) {
            result.put(parentGid, AsanaSubtaskSync.read(client, parentGid));
        }
        return result;
    }

    /** Linked stories of the project whose task was not among its tasks. */
    private void reportMissing(String projectGid) {
        for (copado__User_Story__c story : [
            SELECT Name, Asana_Task_Gid__c
            FROM copado__User_Story__c
            WHERE Asana_Project_Gid__c = :projectGid AND Asana_Task_Gid__c != NULL
            ORDER BY Name
        ]) {
            if (!seenGids.contains(story.Asana_Task_Gid__c)) {
                notFound.add(story.Name);
            }
        }
    }

    private static Integer purgeLogs(Integer retentionDays) {
        Datetime cutoff = Datetime.now().addDays(-retentionDays);
        List<Asana_Sync_Log__c> old = [SELECT Id FROM Asana_Sync_Log__c WHERE CreatedDate < :cutoff LIMIT 9000];
        Database.delete(old, false);
        return old.size();
    }

    private String summary(Integer projectCount, Integer purged, Integer retentionDays) {
        String text =
            'Nightly check: ' +
            checked +
            ' task(s) in ' +
            projectCount +
            ' Asana project(s). ' +
            fromAsana +
            ' story(ies) updated, created or linked from Asana, ' +
            toAsana +
            ' queued to send to Asana.' +
            (subtaskChanges > 0 ? ' ' + subtaskChanges + ' Copado task(s) synced with Asana subtasks.' : '') +
            (planningChanges > 0
                ? ' ' + planningChanges + ' Copado sprint(s) or release(s) synced with Asana options.'
                : '');
        if (!notFound.isEmpty()) {
            List<String> listed = new List<String>();
            for (Integer i = 0; i < Math.min(notFound.size(), MAX_LISTED); i++) {
                listed.add(notFound[i]);
            }
            text +=
                ' ' +
                notFound.size() +
                ' linked story(ies) no longer match a task in their Asana project (deleted, or moved to another project) and were left unchanged: ' +
                String.join(listed, ', ') +
                (notFound.size() > MAX_LISTED ? ', and ' + (notFound.size() - MAX_LISTED) + ' more.' : '.');
        }
        if (purged > 0) {
            text += ' Deleted ' + purged + ' sync log row(s) older than ' + retentionDays + ' days.';
        }
        if (!failedProjects.isEmpty()) {
            text += ' Not checked: Asana ' + String.join(failedProjects, ', ') + ' (see the error above).';
        }
        return text;
    }
}
