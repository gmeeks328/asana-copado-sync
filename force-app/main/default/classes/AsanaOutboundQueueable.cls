/**
 * Drains the Asana outbox (AsanaOutbox): sends Copado user story changes to their Asana tasks.
 * Each row names the Copado fields that changed; their current values are sent. Every update also
 * writes the story number and status into the project's "Copado Story" field, rows marked ATTACH
 * add a link to the story as a task attachment (once), and rows marked ROUTE move a task from the
 * intake project to the project mapped to the story's Copado project. Rows for Copado user story
 * tasks (subtask sync) create or update the task's Asana subtask (SubtaskSender). Rows for Copado
 * sprints and releases add or rename their option of the mapped single-select field
 * (PlanningSender).
 *
 * Runs as whoever started it: the editing user (with the Asana_Send permission) or the admin whose
 * poll drains the outbox. Failures are handed back to the outbox, which retries them with backoff.
 */
public without sharing class AsanaOutboundQueueable implements Queueable, Database.AllowsCallouts {
    @TestVisible
    private static final Integer MAX_ROWS_PER_RUN = 25;
    /**
     * Callouts kept free per story: update, route (3), section move, attachment check and add, a
     * lookup.
     */
    @TestVisible
    private static final Integer CALLOUTS_PER_STORY = 8;

    public void execute(QueueableContext context) {
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        if (!cfg.syncEnabled) {
            return; // rows wait in the outbox until sync is switched back on
        }
        List<Asana_Outbox__c> rows = AsanaOutbox.due(MAX_ROWS_PER_RUN);
        if (rows.isEmpty()) {
            return;
        }
        Map<Id, Set<String>> batch = new Map<Id, Set<String>>();
        for (Asana_Outbox__c row : rows) {
            batch.put(AsanaOutbox.storyId(row), AsanaOutbox.fields(row));
        }
        Set<Id> storyIds = new Set<Id>();
        Set<Id> taskIds = new Set<Id>();
        Map<String, Set<Id>> planningIds = new Map<String, Set<Id>>();
        for (Id recordId : batch.keySet()) {
            String target = planningTarget(recordId);
            if (isTask(recordId)) {
                taskIds.add(recordId);
            } else if (target != null) {
                if (!planningIds.containsKey(target)) {
                    planningIds.put(target, new Set<Id>());
                }
                planningIds.get(target).add(recordId);
            } else {
                storyIds.add(recordId);
            }
        }
        Map<Id, copado__User_Story__c> stories = loadStories(storyIds, cfg);
        Map<Id, copado__User_Story_Task__c> tasks = cfg.syncSubtasks
            ? loadTasks(taskIds)
            : new Map<Id, copado__User_Story_Task__c>();
        Map<Id, SObject> planningRecords = new Map<Id, SObject>();
        for (String target : planningIds.keySet()) {
            planningRecords.putAll(AsanaPlanning.load(target, planningIds.get(target)));
        }
        AsanaClient client = new AsanaClient();
        AsanaPlanning.Options options = new AsanaPlanning.Options(client);
        Sender sender = new Sender(cfg, client, stories.values(), batch);
        sender.planningOptions = options;
        SubtaskSender subtaskSender = new SubtaskSender(client);
        PlanningSender planningSender = new PlanningSender(cfg, options);
        List<copado__User_Story_Task__c> syncedTasks = new List<copado__User_Story_Task__c>();

        List<Asana_Outbox__c> attempted = new List<Asana_Outbox__c>();
        Map<Id, String> errors = new Map<Id, String>();
        Set<Id> rejected = new Set<Id>();
        List<copado__User_Story__c> synced = new List<copado__User_Story__c>();
        for (Asana_Outbox__c row : rows) {
            Id storyId = AsanaOutbox.storyId(row);
            if (isTask(storyId)) {
                copado__User_Story_Task__c task = tasks.get(storyId);
                if (
                    task == null ||
                    (task.Asana_Task_Gid__c == null &&
                    task.copado__User_Story__r.Asana_Task_Gid__c == null)
                ) {
                    attempted.add(row); // deleted, subtask sync off, or its story is not linked yet
                    continue;
                }
                if (Limits.getCallouts() + CALLOUTS_PER_STORY > Limits.getLimitCallouts()) {
                    break;
                }
                attempted.add(row);
                try {
                    Sent sent = subtaskSender.send(task, batch.get(storyId));
                    syncedTasks.add(sent.record);
                    AsanaSyncLogger.log(
                        AsanaSyncLogger.OUTBOUND,
                        AsanaSyncLogger.SUCCESS,
                        sent.record.Asana_Task_Gid__c != null ? sent.record.Asana_Task_Gid__c : task.Asana_Task_Gid__c,
                        task.Id,
                        sent.message
                    );
                } catch (Exception e) {
                    failed(e, task.Id, task.Asana_Task_Gid__c, 'Asana subtask', 'task', errors, rejected);
                }
                continue;
            }
            if (planningTarget(storyId) != null) {
                SObject record = planningRecords.get(storyId);
                if (record == null) {
                    attempted.add(row); // deleted
                    continue;
                }
                if (Limits.getCallouts() + CALLOUTS_PER_STORY > Limits.getLimitCallouts()) {
                    break;
                }
                attempted.add(row);
                String what = AsanaPlanning.noun(planningTarget(storyId));
                try {
                    String message = planningSender.send(record, batch.get(storyId));
                    if (message != null) {
                        AsanaSyncLogger.log(
                            AsanaSyncLogger.OUTBOUND,
                            AsanaSyncLogger.SUCCESS,
                            (String) record.get('Asana_Option_Gid__c'),
                            record.Id,
                            message
                        );
                    }
                } catch (Exception e) {
                    failed(
                        e,
                        record.Id,
                        (String) record.get('Asana_Option_Gid__c'),
                        'Asana option for ' + what + ' "' + record.get('Name') + '"',
                        what,
                        errors,
                        rejected
                    );
                }
                continue;
            }
            copado__User_Story__c story = stories.get(storyId);
            if (story == null) {
                attempted.add(row); // deleted or no longer linked: nothing to send
                continue;
            }
            if (Limits.getCallouts() + CALLOUTS_PER_STORY > Limits.getLimitCallouts()) {
                break; // the rest stay due; drainSoon() below picks them up
            }
            attempted.add(row);
            try {
                Outcome outcome = sender.send(story, batch.get(storyId));
                if (!outcome.retryReasons.isEmpty()) {
                    errors.put(story.Id, String.join(outcome.retryReasons, ' '));
                }
                AsanaSyncLogger.log(
                    AsanaSyncLogger.OUTBOUND,
                    AsanaSyncLogger.SUCCESS,
                    story.Asana_Task_Gid__c,
                    story.Id,
                    outcome.summary()
                );
                copado__User_Story__c done = new copado__User_Story__c(
                    Id = story.Id,
                    Asana_Last_Synced__c = Datetime.now()
                );
                if (outcome.statusKey != null) {
                    // The status Asana shows now, so the next poll keeps Copado's status (AsanaTaskSync).
                    done.Asana_Status_Key__c = outcome.statusKey;
                }
                synced.add(done);
            } catch (Exception e) {
                failed(e, story.Id, story.Asana_Task_Gid__c, 'Asana task', 'story', errors, rejected);
            }
        }

        // DML only after every callout is done.
        List<Database.SaveResult> taskResults = new List<Database.SaveResult>();
        Map<Id, SObject> linkedRecords = new Map<Id, SObject>();
        for (SObject record : sender.linkedRecords) {
            linkedRecords.put(record.Id, record);
        }
        for (SObject record : planningSender.linkedRecords) {
            linkedRecords.put(record.Id, record);
        }
        if (!synced.isEmpty() || !syncedTasks.isEmpty() || !linkedRecords.isEmpty()) {
            AsanaSyncContext.outboundInProgress = true;
            try {
                Database.update(synced, false);
                taskResults = Database.update(syncedTasks, false);
                // Sprints and releases that got (or were linked to) an Asana option in this run.
                Database.update(linkedRecords.values(), false);
            } finally {
                AsanaSyncContext.outboundInProgress = false;
            }
        }
        for (Integer i = 0; i < taskResults.size(); i++) {
            if (!taskResults[i].isSuccess()) {
                // e.g. a poll linked the new subtask to another Copado task first (unique gid)
                AsanaSyncLogger.log(
                    AsanaSyncLogger.OUTBOUND,
                    AsanaSyncLogger.ERROR,
                    syncedTasks[i].Asana_Task_Gid__c,
                    syncedTasks[i].Id,
                    'The Asana subtask was sent, but the Copado task could not record it: ' +
                    taskResults[i].getErrors()[0].getMessage()
                );
            }
        }
        AsanaOutbox.complete(attempted, errors, rejected);
        AsanaSyncLogger.flush();
        // More rows may be due: a full batch, the callout budget ran out, or changes arrived meanwhile.
        AsanaOutbox.drainSoon();
    }

    private static Boolean isTask(Id recordId) {
        return recordId.getSObjectType() == copado__User_Story_Task__c.SObjectType;
    }

    /** 'copado__sprint__c' or 'copado__release__c' for a sprint or release, else null. */
    private static String planningTarget(Id recordId) {
        String name = String.valueOf(recordId.getSObjectType()).toLowerCase();
        return AsanaPlanning.TARGETS.contains(name) ? name : null;
    }

    /** Logs a failed send and hands it to the outbox: retried with backoff, or parked if permanent. */
    private static void failed(
        Exception e,
        Id recordId,
        String gid,
        String asanaThing,
        String copadoThing,
        Map<Id, String> errors,
        Set<Id> rejected
    ) {
        Boolean permanent = e instanceof AsanaClient.AsanaException && ((AsanaClient.AsanaException) e).permanent;
        Boolean gone = e instanceof AsanaClient.AsanaException && ((AsanaClient.AsanaException) e).statusCode == 404;
        errors.put(recordId, e.getMessage());
        if (permanent) {
            rejected.add(recordId);
        }
        AsanaSyncLogger.log(
            AsanaSyncLogger.OUTBOUND,
            AsanaSyncLogger.ERROR,
            gid,
            recordId,
            'Could not update the ' +
                asanaThing +
                (gone ? ': it was deleted, or the Asana token can no longer see it.' : permanent ? '.' : '') +
                (permanent
                    ? ' Asana refused the change, so it is not retried; the next change to this ' +
                      copadoThing +
                      ' sends it again: '
                    : '; will retry: ') +
                e.getMessage()
        );
    }

    private static Map<Id, copado__User_Story_Task__c> loadTasks(Set<Id> taskIds) {
        return new Map<Id, copado__User_Story_Task__c>(
            [
                SELECT
                    Id,
                    Name,
                    copado__Subject__c,
                    copado__Comments__c,
                    copado__Status__c,
                    Asana_Task_Gid__c,
                    copado__User_Story__r.Asana_Task_Gid__c
                FROM copado__User_Story_Task__c
                WHERE Id IN :taskIds
            ]
        );
    }

    /**
     * Sends a Copado user story task to its Asana subtask: creates the subtask under the story's
     * task when the task is not linked yet, else updates the changed fields. Subject -> name,
     * Comments -> notes, Status -> completed (only Completed completes it).
     */
    public class SubtaskSender {
        private final AsanaClient client;

        public SubtaskSender(AsanaClient client) {
            this.client = client;
        }

        public Sent send(copado__User_Story_Task__c task, Set<String> changes) {
            Boolean create = task.Asana_Task_Gid__c == null;
            Set<String> fields = new Set<String>();
            for (String field : AsanaSubtaskSync.SYNCED_FIELDS) {
                if (create || changes.contains(AsanaSubtaskSync.CREATE) || changes.contains(field)) {
                    fields.add(field);
                }
            }
            Map<String, Object> body = new Map<String, Object>();
            List<String> labels = new List<String>();
            if (fields.contains(AsanaSubtaskSync.SUBJECT)) {
                body.put('name', AsanaSubtaskSync.asanaName(task));
                labels.add('subject');
            }
            if (fields.contains(AsanaSubtaskSync.COMMENTS)) {
                body.put('notes', task.copado__Comments__c == null ? '' : task.copado__Comments__c);
                labels.add('comments');
            }
            if (fields.contains(AsanaSubtaskSync.STATUS)) {
                body.put('completed', AsanaSubtaskSync.completedFor(task.copado__Status__c));
                labels.add('status');
            }
            Sent result = new Sent();
            result.record = new copado__User_Story_Task__c(Id = task.Id, Asana_Last_Synced__c = Datetime.now());
            if (create) {
                Map<String, Object> created = (Map<String, Object>) client.send(
                    'POST',
                    '/tasks/' +
                        task.copado__User_Story__r.Asana_Task_Gid__c +
                        '/subtasks' +
                        AsanaClient.query(new Map<String, String>{ 'opt_fields' => 'modified_at,permalink_url' }),
                    body
                );
                // Safe to remember modified_at here: nobody can have edited a subtask this new.
                result.record.Asana_Task_Gid__c = (String) created.get('gid');
                result.record.Asana_URL__c = (String) created.get('permalink_url');
                result.record.Asana_Modified_At__c = (String) created.get('modified_at');
                result.message =
                    'Created Asana subtask "' +
                    AsanaSubtaskSync.asanaName(task).abbreviate(80) +
                    '" under the story\'s Asana task.';
            } else if (!body.isEmpty()) {
                client.send('PUT', '/tasks/' + task.Asana_Task_Gid__c, body);
                result.message = 'Sent ' + String.join(labels, ', ') + ' to the Asana subtask.';
            } else {
                result.message = 'Nothing to send to the Asana subtask.';
            }
            return result;
        }
    }

    /**
     * Sends a Copado sprint or release to its option of the mapped single-select field: a record
     * with no option takes the option of the same name, or a new one; a renamed record renames its
     * option. Only records in Copado projects mapped to an Asana project are sent.
     */
    public class PlanningSender {
        private final AsanaSyncConfig cfg;
        private final AsanaPlanning.Options options;
        /** Records that got (or were linked to) an option, saved after the callouts. */
        public final List<SObject> linkedRecords = new List<SObject>();

        public PlanningSender(AsanaSyncConfig cfg, AsanaPlanning.Options options) {
            this.cfg = cfg;
            this.options = options;
        }

        /** Returns the log message, or null when there is nothing to log. */
        public String send(SObject record, Set<String> changes) {
            String target = String.valueOf(record.getSObjectType()).toLowerCase();
            String what = AsanaPlanning.noun(target) + ' "' + record.get('Name') + '"';
            AsanaSyncConfig.FieldMapping m = AsanaPlanning.mappingFor(cfg, target);
            SObject project = record.getSObject('copado__Project__r');
            String projectName = project == null ? null : (String) project.get('Name');
            if (m == null || !m.isOutbound()) {
                return null; // the mapping was removed or made Asana -> Copado only
            }
            if (projectName == null || cfg.projectForCopado(projectName) == null) {
                return 'Copado ' + what + ' is not in a Copado project mapped to Asana; not sent.';
            }
            String name = (String) record.get('Name');
            String gid = (String) record.get('Asana_Option_Gid__c');
            if (gid != null && options.rename(m.customFieldGid, gid, name)) {
                SObject done = AsanaPlanning.newRecord(target);
                done.Id = record.Id;
                done.put('Asana_Last_Synced__c', Datetime.now());
                linkedRecords.add(done);
                return changes.contains('Name')
                    ? 'Renamed the Asana option of Copado ' + what + '.'
                    : 'Copado ' + what + ' already has its Asana option.';
            }
            String optionGid = options.ensure(m.customFieldGid, name);
            SObject done = AsanaPlanning.newRecord(target);
            done.Id = record.Id;
            done.put('Asana_Option_Gid__c', optionGid);
            done.put('Asana_Last_Synced__c', Datetime.now());
            linkedRecords.add(done);
            record.put('Asana_Option_Gid__c', optionGid);
            return 'Copado ' + what + ' now has its option in ' + m.label() + '.';
        }
    }

    public class Sent {
        public copado__User_Story_Task__c record;
        public String message;
    }

    private static Map<Id, copado__User_Story__c> loadStories(Set<Id> storyIds, AsanaSyncConfig cfg) {
        Set<String> fieldNames = new Set<String>{ 'id', 'name', 'asana_task_gid__c', 'asana_project_gid__c' };
        for (String field : cfg.outboundCopadoFields()) {
            fieldNames.add(field.toLowerCase());
        }
        if (cfg.statusField() != null) {
            fieldNames.add(cfg.statusField().toLowerCase());
        }
        String soql =
            'SELECT ' +
            String.join(new List<String>(fieldNames), ', ') +
            ' FROM copado__User_Story__c WHERE Id IN :storyIds AND Asana_Task_Gid__c != null';
        return new Map<Id, copado__User_Story__c>((List<copado__User_Story__c>) Database.query(soql));
    }

    /** Builds and sends one story's update. Lookups (users, single-select options) are cached for the run. */
    public class Sender {
        private final AsanaSyncConfig cfg;
        private final AsanaClient client;
        private final Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        /** Salesforce user id -> email, for the users this run may assign. */
        private final Map<Id, String> emails = new Map<Id, String>();
        /** email -> Asana user gid ('' when Asana has no such user). */
        private final Map<String, String> userGids = new Map<String, String>();
        /** custom field gid -> lower-case option name -> option gid */
        private final Map<String, Map<String, String>> options = new Map<String, Map<String, String>>();
        /** Options of Sprint and Release fields (AsanaPlanning), shared with PlanningSender. */
        public AsanaPlanning.Options planningOptions;
        /** Sprints and releases the run's stories point at, by id. */
        private final Map<Id, SObject> planningRecords = new Map<Id, SObject>();
        /** Sprints and releases that got (or were linked to) an option, saved after the callouts. */
        public final List<SObject> linkedRecords = new List<SObject>();

        public Sender(
            AsanaSyncConfig cfg,
            AsanaClient client,
            List<copado__User_Story__c> stories,
            Map<Id, Set<String>> batch
        ) {
            this.cfg = cfg;
            this.client = client;
            Set<Id> userIds = new Set<Id>();
            Map<String, Set<Id>> planningIds = new Map<String, Set<Id>>();
            for (copado__User_Story__c story : stories) {
                for (AsanaSyncConfig.FieldMapping m : cfg.fields) {
                    // Only outbound fields are queried: check before reading the value.
                    if (
                        !m.isOutbound() ||
                        !batch.get(story.Id).contains(m.copadoField) ||
                        !(story.get(m.copadoField) instanceof Id)
                    ) {
                        continue;
                    }
                    Id recordId = (Id) story.get(m.copadoField);
                    String target = planningTarget(recordId);
                    if (target == null) {
                        userIds.add(recordId);
                    } else {
                        if (!planningIds.containsKey(target)) {
                            planningIds.put(target, new Set<Id>());
                        }
                        planningIds.get(target).add(recordId);
                    }
                }
            }
            for (String target : planningIds.keySet()) {
                planningRecords.putAll(AsanaPlanning.load(target, planningIds.get(target)));
            }
            if (!userIds.isEmpty()) {
                for (User u : [SELECT Id, Email FROM User WHERE Id IN :userIds]) {
                    emails.put(u.Id, u.Email);
                }
            }
        }

        public Outcome send(copado__User_Story__c story, Set<String> changes) {
            Outcome outcome = new Outcome();
            AsanaSyncConfig.ProjectMapping project = cfg.projectFor(story.Asana_Project_Gid__c);
            Map<String, Object> body = new Map<String, Object>();
            Map<String, Object> customFields = new Map<String, Object>();
            String sectionGid;
            for (AsanaSyncConfig.FieldMapping m : cfg.fields) {
                if (!m.isOutbound() || !changes.contains(m.copadoField)) {
                    continue;
                }
                Object value = story.get(m.copadoField);
                switch on m.asanaField {
                    when 'name' {
                        body.put('name', value == null ? '' : String.valueOf(value));
                        outcome.sent.add('name');
                    }
                    when 'notes' {
                        if (describe(m.copadoField).isHtmlFormatted()) {
                            body.put('html_notes', AsanaRichText.toAsana((String) value));
                        } else {
                            body.put('notes', value == null ? '' : String.valueOf(value));
                        }
                        outcome.sent.add('description');
                    }
                    when 'due_on' {
                        body.put('due_on', toAsanaDate(value));
                        outcome.sent.add('due date');
                    }
                    when 'assignee' {
                        if (value == null) {
                            body.put('assignee', null);
                            outcome.sent.add('assignee');
                        } else {
                            String gid = userGid((Id) value, m, outcome);
                            if (gid != null) {
                                body.put('assignee', gid);
                                outcome.sent.add('assignee');
                            }
                        }
                    }
                    when 'status' {
                        AsanaSyncConfig.StatusMapping target = project == null
                            ? null
                            : cfg.outboundStatusFor(project.projectGid, (String) value);
                        if (target == null) {
                            outcome.notes.add(
                                'Copado status "' + value + '" has no Asana status mapping; status not sent.'
                            );
                        } else {
                            body.put('completed', target.completesTask);
                            if (target.valueGid != null && project.statusFromField()) {
                                customFields.put(project.statusFieldGid, target.valueGid);
                            } else if (target.valueGid != null) {
                                sectionGid = target.valueGid;
                            }
                            outcome.sent.add('status');
                            if (target.valueGid != null) {
                                outcome.statusKey = AsanaSyncConfig.statusKey(target.valueGid, target.completesTask);
                            }
                        }
                    }
                    when 'custom_field' {
                        Boolean ok = true;
                        Object converted;
                        try {
                            converted = customValue(m, value, outcome);
                        } catch (SkipException e) {
                            ok = false;
                        }
                        if (ok) {
                            customFields.put(m.customFieldGid, converted);
                            outcome.sent.add(m.label());
                        }
                    }
                }
            }
            if (project != null && project.storyFieldGid != null) {
                customFields.put(project.storyFieldGid, storyText(story).abbreviate(AsanaFieldCatalog.TEXT_FIELD_MAX));
            }
            if (!customFields.isEmpty()) {
                body.put('custom_fields', customFields);
            }
            String taskPath = '/tasks/' + story.Asana_Task_Gid__c;
            // Move first: the project's own fields ("Copado Story", a status field) can only be set
            // on a task that is in the project. Both calls are harmless when repeated by a retry.
            if (changes.contains(AsanaOutbox.ROUTE)) {
                if (project == null || cfg.intakeProjectGid == null || project.projectGid == cfg.intakeProjectGid) {
                    outcome.notes.add('No mapped Asana project to move the task to; it stays where it is.');
                } else {
                    Map<String, Object> add = new Map<String, Object>{ 'project' => project.projectGid };
                    if (sectionGid != null) {
                        add.put('section', sectionGid);
                        sectionGid = null;
                    }
                    client.send('POST', taskPath + '/addProject', add);
                    clearIntakeStoryField(taskPath);
                    client.send(
                        'POST',
                        taskPath + '/removeProject',
                        new Map<String, Object>{ 'project' => cfg.intakeProjectGid }
                    );
                    outcome.sent.add('move to ' + project.label());
                }
            }
            if (!body.isEmpty()) {
                client.send('PUT', taskPath, body);
            }
            if (sectionGid != null) {
                client.send(
                    'POST',
                    '/sections/' + sectionGid + '/addTask',
                    new Map<String, Object>{ 'task' => story.Asana_Task_Gid__c }
                );
            }
            if (changes.contains(AsanaOutbox.ATTACH) && addLink(story)) {
                outcome.sent.add('story link');
            }
            return outcome;
        }

        /**
         * Empties the intake project's own "Copado Story" field, which the intake rule filled in:
         * Asana keeps the value on a task that leaves the project, so the task would show two
         * "Copado Story" fields. Once the value is gone (e.g. when a retry repeats the move) Asana
         * answers 400 because the field is no longer on the task, which is fine.
         */
        private void clearIntakeStoryField(String taskPath) {
            if (cfg.intakeStoryFieldGid == null) {
                return;
            }
            try {
                client.send(
                    'PUT',
                    taskPath,
                    new Map<String, Object>{
                        'custom_fields' => new Map<String, Object>{ cfg.intakeStoryFieldGid => null }
                    }
                );
            } catch (AsanaClient.AsanaException e) {
                if (!e.permanent) {
                    throw e;
                }
            }
        }

        /** Adds the link to the story as an attachment, unless the task already has it. */
        private Boolean addLink(copado__User_Story__c story) {
            String url = storyUrl(story.Id);
            String name = 'Copado ' + story.Name;
            AsanaClient.ListPage page = client.getPage(
                '/attachments' +
                AsanaClient.query(
                    new Map<String, String>{
                        'parent' => story.Asana_Task_Gid__c,
                        'opt_fields' => 'name,view_url',
                        'limit' => '100'
                    }
                ),
                null
            );
            for (Object item : page.data) {
                Map<String, Object> attachment = (Map<String, Object>) item;
                if (attachment.get('view_url') == url || attachment.get('name') == name) {
                    return false;
                }
            }
            client.sendForm(
                '/attachments',
                new Map<String, String>{
                    'parent' => story.Asana_Task_Gid__c,
                    'resource_subtype' => 'external',
                    'url' => url,
                    'name' => name
                }
            );
            return true;
        }

        private String storyText(copado__User_Story__c story) {
            String statusField = cfg.statusField();
            Object status = statusField == null ? null : story.get(statusField);
            return story.Name + (status == null ? '' : ' · ' + status);
        }

        private Object customValue(AsanaSyncConfig.FieldMapping m, Object value, Outcome outcome) {
            switch on m.customFieldType {
                when 'text' {
                    if (value == null) {
                        return null;
                    }
                    String text = value instanceof Date ? String.valueOf((Date) value) : String.valueOf(value);
                    if (describe(m.copadoField).isHtmlFormatted()) {
                        text = text.stripHtmlTags();
                    }
                    return text.abbreviate(AsanaFieldCatalog.TEXT_FIELD_MAX);
                }
                when 'number' {
                    if (value == null || value instanceof Decimal) {
                        return value;
                    }
                    try {
                        return Decimal.valueOf(String.valueOf(value).trim());
                    } catch (Exception e) {
                        outcome.notes.add('"' + value + '" is not a number; ' + m.label() + ' not sent.');
                        throw new SkipException();
                    }
                }
                when 'date' {
                    String day = toAsanaDate(value);
                    return day == null ? null : new Map<String, Object>{ 'date' => day };
                }
                when 'enum' {
                    if (value == null) {
                        return null;
                    }
                    if (value instanceof Id) {
                        return planningOptionGid(m, (Id) value);
                    }
                    String gid = optionGid(m, String.valueOf(value), outcome);
                    if (gid == null) {
                        throw new SkipException();
                    }
                    return gid;
                }
                when 'multi_enum' {
                    List<String> gids = new List<String>();
                    for (String part : value == null ? new List<String>() : String.valueOf(value).split(';')) {
                        String gid = optionGid(m, part.trim(), outcome);
                        if (gid != null) {
                            gids.add(gid);
                        }
                    }
                    return gids;
                }
                when 'people' {
                    if (value == null) {
                        return new List<String>();
                    }
                    if (!(value instanceof Id)) {
                        outcome.notes.add(m.label() + ' takes a user; only user lookups can be sent to it.');
                        throw new SkipException();
                    }
                    String gid = userGid((Id) value, m, outcome);
                    if (gid == null) {
                        throw new SkipException();
                    }
                    return new List<String>{ gid };
                }
            }
            throw new SkipException();
        }

        /**
         * The option a sprint or release stands for (AsanaPlanning): its linked option, enabled
         * again if it was disabled, or else the option of its name, made if missing, now linked.
         */
        private String planningOptionGid(AsanaSyncConfig.FieldMapping m, Id recordId) {
            SObject record = planningRecords.get(recordId);
            if (record == null) {
                throw new SkipException(); // deleted since the change
            }
            if (planningOptions == null) {
                planningOptions = new AsanaPlanning.Options(client);
            }
            String gid = (String) record.get('Asana_Option_Gid__c');
            if (gid != null && planningOptions.byGid(m.customFieldGid, gid) != null) {
                planningOptions.enable(m.customFieldGid, gid);
                return gid;
            }
            gid = planningOptions.ensure(m.customFieldGid, (String) record.get('Name'));
            record.put('Asana_Option_Gid__c', gid);
            SObject done = AsanaPlanning.newRecord(String.valueOf(record.getSObjectType()).toLowerCase());
            done.Id = record.Id;
            done.put('Asana_Option_Gid__c', gid);
            done.put('Asana_Last_Synced__c', Datetime.now());
            linkedRecords.add(done);
            return gid;
        }

        /** Asana gid of a single-select option, matched by name (case-insensitive); null with a note if missing. */
        private String optionGid(AsanaSyncConfig.FieldMapping m, String optionName, Outcome outcome) {
            if (!options.containsKey(m.customFieldGid)) {
                Map<String, String> byName = new Map<String, String>();
                Map<String, Object> field = client.getObject(
                    '/custom_fields/' +
                        m.customFieldGid +
                        AsanaClient.query(
                            new Map<String, String>{ 'opt_fields' => 'enum_options.name,enum_options.enabled' }
                        )
                );
                Object optionList = field == null ? null : field.get('enum_options');
                for (
                    Object item : optionList instanceof List<Object> ? (List<Object>) optionList : new List<Object>()
                ) {
                    Map<String, Object> option = (Map<String, Object>) item;
                    if (option.get('enabled') != false && option.get('name') != null) {
                        byName.put(((String) option.get('name')).toLowerCase(), (String) option.get('gid'));
                    }
                }
                options.put(m.customFieldGid, byName);
            }
            String gid = options.get(m.customFieldGid).get(optionName.toLowerCase());
            if (gid == null) {
                outcome.notes.add(m.label() + ' has no option "' + optionName + '"; not sent.');
            }
            return gid;
        }

        /** Asana user gid for a Salesforce user, matched by email. Null (with a note or a retry reason) when unknown. */
        private String userGid(Id userId, AsanaSyncConfig.FieldMapping m, Outcome outcome) {
            String email = emails.get(userId);
            if (email == null) {
                outcome.notes.add('The Salesforce user for ' + m.label() + ' was not found; not sent.');
                return null;
            }
            String key = email.toLowerCase();
            if (!userGids.containsKey(key)) {
                String path = cfg.workspaceGid == null
                    ? '/users/' + AsanaClient.encode(key)
                    : '/workspaces/' + cfg.workspaceGid + '/users/' + AsanaClient.encode(key);
                try {
                    Map<String, Object> user = client.getObject(path + '?opt_fields=gid');
                    userGids.put(key, user == null ? '' : (String) user.get('gid'));
                } catch (AsanaClient.AsanaException e) {
                    if (e.statusCode != 404) {
                        outcome.retryReasons.add(
                            'Asana users could not be looked up (' +
                                e.getMessage() +
                                '); ' +
                                m.label() +
                                ' will be retried.'
                        );
                        return null;
                    }
                    userGids.put(key, '');
                }
            }
            String gid = userGids.get(key);
            if (String.isBlank(gid)) {
                outcome.notes.add(
                    'No Asana user in the workspace has the email of the story\'s ' + m.label() + '; not sent.'
                );
                return null;
            }
            return gid;
        }

        private Schema.DescribeFieldResult describe(String fieldName) {
            return storyFields.get(fieldName.toLowerCase()).getDescribe();
        }
    }

    /** What one story's send did, for the log. */
    public class Outcome {
        public List<String> sent = new List<String>();
        public List<String> notes = new List<String>();
        public List<String> retryReasons = new List<String>();
        /** AsanaSyncConfig.statusKey of the status this send gave the task, or null if it sent none. */
        public String statusKey;

        public String summary() {
            String text = sent.isEmpty()
                ? 'Updated the Copado story link on the Asana task.'
                : 'Sent ' + String.join(sent, ', ') + ' to the Asana task.';
            List<String> extra = new List<String>(notes);
            extra.addAll(retryReasons);
            if (!retryReasons.isEmpty()) {
                extra.add('The rest will be retried.');
            }
            return extra.isEmpty() ? text : text + ' ' + String.join(extra, ' ');
        }
    }

    public class SkipException extends Exception {
    }

    /** Asana dates are yyyy-MM-dd; null clears the date. */
    public static String toAsanaDate(Object value) {
        if (value instanceof Date) {
            return String.valueOf((Date) value);
        }
        if (value instanceof Datetime) {
            return ((Datetime) value).formatGmt('yyyy-MM-dd');
        }
        return value == null ? null : String.valueOf(value).left(10);
    }

    public static String storyUrl(Id storyId) {
        return URL.getOrgDomainUrl().toExternalForm() + '/lightning/r/copado__User_Story__c/' + storyId + '/view';
    }
}
