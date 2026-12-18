/**
 * Applies Asana tasks to Copado user stories (Asana -> Copado). Used by the poll and the nightly
 * check, so both behave identically.
 *
 * Rules:
 *  - A task already linked to a story (Asana_Task_Gid__c) updates it. A task whose modified_at
 *    matches Asana_Modified_At__c is already in sync and skipped.
 *  - A task whose "Copado Story" field names a story (e.g. US-0001234) is adopted: linked to that
 *    story without changing it, and the story's Copado values are sent to the task. This is how
 *    tasks made by the Asana intake rule join the sync without duplicates. A task adopted from
 *    the intake project is moved to the Asana project mapped to the story's Copado project.
 *  - Any other task of a mapped project creates a story in that project's Copado project.
 *  - Copado fields with a change still waiting in the outbox are left alone: Copado's edit is
 *    newer and on its way to Asana.
 *  - Linked stories are never deleted: removing or deleting the task only shows up in the
 *    nightly check's report.
 */
public without sharing class AsanaTaskSync {
    public class Result {
        public Integer created = 0;
        public Integer updated = 0;
        public Integer adopted = 0;
        /** Linked tasks that changed in Asana, but not in any mapped field (e.g. only our own write). */
        public Integer unchanged = 0;
        public Integer skipped = 0;
        /** Stories to send to Asana: the story link, adoption sends and intake routing. */
        public Map<Id, Set<String>> outbound = new Map<Id, Set<String>>();
    }

    private static final String CREATED = 'created';
    private static final String ADOPTED = 'adopted';
    private static final String UPDATED = 'updated';

    private class Change {
        public AsanaTask task;
        public copado__User_Story__c story;
        public String kind;
        public List<String> changed = new List<String>();
        public Set<String> send = new Set<String>();
        public List<String> notes = new List<String>();
    }

    private final String logDirection;
    private final AsanaSyncConfig cfg;
    private final Map<String, Schema.SObjectField> storyFields;
    private final Map<String, Set<String>> picklistValues = new Map<String, Set<String>>();
    /** Sprint and Release options of the run's tasks (AsanaPlanning); set per apply. */
    private AsanaPlanning.Resolver planning;
    /** Stories linked to an existing task in this run, whose Copado tasks may need subtasks. */
    private final Set<Id> adoptedIds = new Set<Id>();

    public AsanaTaskSync(String logDirection) {
        this.logDirection = logDirection;
        this.cfg = AsanaSyncConfig.get();
        this.storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
    }

    /** Applies tasks listed in one Asana project. */
    public Result apply(List<AsanaTask> tasks, String projectGid) {
        Result result = new Result();
        if (tasks == null || tasks.isEmpty()) {
            return result;
        }
        AsanaSyncConfig.ProjectMapping listedIn = cfg.projectFor(projectGid);
        Boolean fromIntake = listedIn == null && projectGid != null && projectGid == cfg.intakeProjectGid;
        Map<String, copado__User_Story__c> byGid = loadByGid(tasks);
        Map<String, copado__User_Story__c> byReference = loadByReference(tasks, byGid, listedIn, fromIntake);
        Map<String, Id> projectIds = loadProjects();
        Map<String, Id> userIds = loadUsers(tasks);
        Set<Id> linkedIds = new Set<Id>();
        for (copado__User_Story__c story : byGid.values()) {
            linkedIds.add(story.Id);
        }
        Map<Id, Set<String>> waiting = AsanaOutbox.waitingFields(linkedIds);
        planning = newResolver(tasks, byGid.values(), projectIds.values(), false);

        List<Change> changes = new List<Change>();
        for (AsanaTask task : tasks) {
            copado__User_Story__c story = byGid.get(task.gid);
            Change change = new Change();
            change.task = task;
            if (story != null) {
                if (story.Asana_Modified_At__c == task.modifiedAt) {
                    result.skipped++;
                    continue;
                }
                change.kind = UPDATED;
                change.story = story;
                String statusProject = story.Asana_Project_Gid__c != null ? story.Asana_Project_Gid__c : projectGid;
                String statusField = cfg.statusField();
                Object oldStatus = statusField == null ? null : story.get(statusField);
                change.changed = applyFields(
                    task,
                    story,
                    statusProject,
                    userIds,
                    change.notes,
                    waiting.get(story.Id),
                    true
                );
                if (statusField != null && story.get(statusField) != oldStatus) {
                    change.send.add(AsanaOutbox.LINK); // refresh "US-... · <status>" on the task
                }
                if (story.Asana_Project_Gid__c == null) {
                    story.Asana_Project_Gid__c = projectGid;
                }
            } else if (task.parentGid != null || task.resourceSubtype == 'section') {
                result.skipped++; // subtasks become user story tasks in a later phase
                continue;
            } else {
                String reference = reference(task, listedIn, fromIntake);
                if (reference != null) {
                    String problem = adopt(
                        change,
                        byReference.get(reference.toLowerCase()),
                        reference,
                        projectGid,
                        listedIn,
                        fromIntake
                    );
                    if (problem != null) {
                        result.skipped++;
                        AsanaSyncLogger.log(
                            logDirection,
                            AsanaSyncLogger.SKIPPED,
                            task.gid,
                            change.story?.Id,
                            taskLabel(task) + ': ' + problem
                        );
                        continue;
                    }
                } else if (listedIn == null) {
                    result.skipped++; // intake tasks that name no story are not ours
                    continue;
                } else {
                    Id copadoProjectId = listedIn.copadoProjectName == null
                        ? null
                        : projectIds.get(listedIn.copadoProjectName.toLowerCase());
                    if (copadoProjectId == null) {
                        result.skipped++;
                        AsanaSyncLogger.log(
                            logDirection,
                            AsanaSyncLogger.ERROR,
                            task.gid,
                            null,
                            taskLabel(task) +
                                ': Copado project "' +
                                listedIn.copadoProjectName +
                                '" (mapped from Asana ' +
                                listedIn.label() +
                                ') was not found.'
                        );
                        continue;
                    }
                    change.kind = CREATED;
                    change.story = new copado__User_Story__c(
                        Asana_Task_Gid__c = task.gid,
                        Asana_Project_Gid__c = projectGid
                    );
                    change.story.put('copado__Project__c', copadoProjectId);
                    change.changed = applyFields(task, change.story, projectGid, userIds, change.notes, null, true);
                    change.send.add(AsanaOutbox.ATTACH);
                }
            }
            copado__User_Story__c target = change.story;
            target.Asana_Task_Gid__c = task.gid;
            target.Asana_URL__c = task.url;
            target.Asana_Modified_At__c = task.modifiedAt;
            target.Asana_Last_Synced__c = Datetime.now();
            if (target.Asana_Intake__c != 'Linked') {
                target.Asana_Intake__c = 'Linked';
            }
            changes.add(change);
        }
        save(changes, result);
        return result;
    }

    /**
     * Links an unlinked task to the story its "Copado Story" field names. Returns why it could not,
     * or null.
     */
    private String adopt(
        Change change,
        copado__User_Story__c story,
        String reference,
        String projectGid,
        AsanaSyncConfig.ProjectMapping listedIn,
        Boolean fromIntake
    ) {
        if (story == null) {
            return 'the task names Copado story ' + reference + ', which does not exist. Not linked.';
        }
        change.story = story;
        if (story.Asana_Task_Gid__c != null) {
            return 'the task names ' +
                story.Name +
                ', which is already linked to Asana task ' +
                story.Asana_Task_Gid__c +
                '. Not linked, so the story never gets two tasks.';
        }
        change.kind = ADOPTED;
        change.send.addAll(cfg.outboundCopadoFields());
        change.send.add(AsanaOutbox.LINK);
        change.send.add(AsanaOutbox.ATTACH);
        story.Asana_Project_Gid__c = projectGid;
        if (fromIntake) {
            String copadoProject = story.copado__Project__r?.Name;
            AsanaSyncConfig.ProjectMapping home = cfg.projectForCopado(copadoProject);
            if (home != null) {
                story.Asana_Project_Gid__c = home.projectGid;
                change.send.add(AsanaOutbox.ROUTE);
                change.notes.add('Moving the task to Asana ' + home.label() + '.');
            } else {
                change.notes.add(
                    'No Asana project is mapped to Copado project "' +
                        copadoProject +
                        '", so the task stays in the intake project.'
                );
            }
        }
        return null;
    }

    private void save(List<Change> changes, Result result) {
        List<copado__User_Story__c> inserts = new List<copado__User_Story__c>();
        List<Change> inserted = new List<Change>();
        List<copado__User_Story__c> updates = new List<copado__User_Story__c>();
        List<Change> updated = new List<Change>();
        for (Change c : changes) {
            if (c.story.Id == null) {
                inserts.add(c.story);
                inserted.add(c);
            } else {
                updates.add(c.story);
                updated.add(c);
            }
        }
        List<Database.UpsertResult> insertResults = new List<Database.UpsertResult>();
        List<Database.SaveResult> updateResults = new List<Database.SaveResult>();
        AsanaSyncContext.inboundInProgress = true;
        try {
            if (planning != null) {
                planning.commitPending(); // new sprints and releases first: stories point at them
            }
            if (!inserts.isEmpty()) {
                // Upsert on the task gid: two runs racing to create the same story update one record.
                insertResults = Database.upsert(inserts, copado__User_Story__c.Asana_Task_Gid__c, false);
            }
            if (!updates.isEmpty()) {
                updateResults = Database.update(updates, false);
            }
        } finally {
            AsanaSyncContext.inboundInProgress = false;
        }
        for (Integer i = 0; i < insertResults.size(); i++) {
            report(
                inserted[i],
                insertResults[i].isSuccess(),
                insertResults[i].getId(),
                insertResults[i].getErrors(),
                result
            );
        }
        for (Integer i = 0; i < updateResults.size(); i++) {
            report(
                updated[i],
                updateResults[i].isSuccess(),
                updateResults[i].getId(),
                updateResults[i].getErrors(),
                result
            );
        }
        queueSubtasks(result);
    }

    /**
     * With subtask sync on, the Copado tasks of newly adopted stories that were never linked are
     * queued to be created as subtasks of the story's Asana task.
     */
    private void queueSubtasks(Result result) {
        if (!cfg.syncSubtasks || adoptedIds.isEmpty()) {
            return;
        }
        for (copado__User_Story_Task__c task : [
            SELECT Id
            FROM copado__User_Story_Task__c
            WHERE copado__User_Story__c IN :adoptedIds AND Asana_Task_Gid__c = NULL AND Asana_Last_Synced__c = NULL
        ]) {
            result.outbound.put(task.Id, new Set<String>{ AsanaSubtaskSync.CREATE });
        }
        adoptedIds.clear();
    }

    private void report(Change c, Boolean success, Id storyId, List<Database.Error> errors, Result result) {
        if (!success) {
            AsanaSyncLogger.log(
                logDirection,
                AsanaSyncLogger.ERROR,
                c.task.gid,
                c.story.Id,
                'Could not save the user story for ' + taskLabel(c.task) + ': ' + describeErrors(errors)
            );
            return;
        }
        if (!c.send.isEmpty()) {
            result.outbound.put(storyId, c.send);
        }
        String message;
        if (c.kind == CREATED) {
            result.created++;
            message = 'Created user story from ' + taskLabel(c.task) + '.';
        } else if (c.kind == ADOPTED) {
            result.adopted++;
            adoptedIds.add(storyId);
            message = 'Linked ' + taskLabel(c.task) + ' to this story; the story\'s values are sent to the task.';
        } else if (!c.changed.isEmpty()) {
            result.updated++;
            message = 'Updated user story from ' + taskLabel(c.task) + ' (' + String.join(c.changed, ', ') + ').';
        } else {
            result.unchanged++; // typically the echo of our own write
        }
        if (!c.notes.isEmpty()) {
            message =
                (message == null ? taskLabel(c.task) + ' checked; no changes.' : message) +
                ' ' +
                String.join(c.notes, ' ');
        }
        if (message != null) {
            AsanaSyncLogger.log(logDirection, AsanaSyncLogger.SUCCESS, c.task.gid, storyId, message);
        }
    }

    /**
     * Two-way fields where a linked story differs from Asana although the task has not changed
     * since the story was last synced (same modified_at): Copado's value is the newer one and
     * never reached Asana, for example after a send that failed for good. Each story found is
     * logged. Returns story id -> Copado field API names to send.
     */
    public Map<Id, Set<String>> copadoAhead(List<AsanaTask> tasks, String projectGid) {
        Map<Id, Set<String>> result = new Map<Id, Set<String>>();
        if (tasks == null || tasks.isEmpty()) {
            return result;
        }
        Map<String, copado__User_Story__c> byGid = loadByGid(tasks);
        Map<String, Id> userIds = loadUsers(tasks);
        planning = newResolver(tasks, byGid.values(), new List<Id>(), true);
        for (AsanaTask task : tasks) {
            copado__User_Story__c story = byGid.get(task.gid);
            if (story == null || story.Asana_Modified_At__c != task.modifiedAt) {
                continue; // no story, or Asana changed: apply() handles those
            }
            String statusProject = story.Asana_Project_Gid__c != null ? story.Asana_Project_Gid__c : projectGid;
            copado__User_Story__c asanaView = story.clone(true, true);
            // What Asana itself shows, even where Copado's status stands because Asana's did not change.
            applyFields(task, asanaView, statusProject, userIds, new List<String>(), null, false);
            Set<String> differing = new Set<String>();
            for (AsanaSyncConfig.FieldMapping m : cfg.inboundFields()) {
                if (!m.isOutbound() || sameValue(story.get(m.copadoField), asanaView.get(m.copadoField))) {
                    continue;
                }
                if (
                    m.asanaField == AsanaFieldCatalog.STATUS &&
                    cfg.outboundStatusFor(statusProject, (String) story.get(m.copadoField)) == null
                ) {
                    continue; // this Copado status is never sent to Asana
                }
                differing.add(m.copadoField);
            }
            if (!differing.isEmpty()) {
                result.put(story.Id, differing);
                AsanaSyncLogger.log(
                    logDirection,
                    AsanaSyncLogger.SUCCESS,
                    task.gid,
                    story.Id,
                    String.join(new List<String>(differing), ', ') +
                        ' on ' +
                        story.Name +
                        ' differed from ' +
                        taskLabel(task) +
                        ', and Asana had not changed since the last sync; queued to send to Asana.'
                );
            }
        }
        return result;
    }

    /**
     * Applies inbound field mappings and returns the labels of the fields whose Copado value changed.
     * With keepUnchangedStatus, a status Asana has not changed since the last sync leaves the story's
     * status alone, and the story remembers the status Asana shows now.
     */
    private List<String> applyFields(
        AsanaTask task,
        copado__User_Story__c story,
        String statusProjectGid,
        Map<String, Id> userIds,
        List<String> notes,
        Set<String> waitingFields,
        Boolean keepUnchangedStatus
    ) {
        List<String> changed = new List<String>();
        for (AsanaSyncConfig.FieldMapping m : cfg.inboundFields()) {
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(m.asanaField);
            Schema.DescribeFieldResult d = describe(m.copadoField);
            Object current = story.get(m.copadoField);
            Object value;
            Boolean skip = false;
            if (entry.kind == AsanaFieldCatalog.ValueKind.STATUS) {
                value = statusValue(task, story, statusProjectGid, notes, keepUnchangedStatus);
                skip = value == null;
            } else if (planning != null && planning.handles(m)) {
                AsanaPlanning.Resolution r = planning.resolve(story, m, task, notes);
                skip = r.skip;
                value = r.recordId;
                if (!skip && r.pending != null) {
                    // A record made from a new option: the story points at it once it is saved.
                    if (waitingFields != null && waitingFields.contains(m.copadoField)) {
                        notes.add(d.getLabel() + ' kept: its Copado change has not reached Asana yet.');
                    } else {
                        planning.assign(story, m.copadoField, r.pending);
                        changed.add(m.label());
                    }
                    continue;
                }
            } else if (AsanaFieldCatalog.needsUserMatch(m, d)) {
                Object raw = AsanaFieldCatalog.rawValue(task, m, statusProjectGid, false);
                String email = raw instanceof List<String> ? ((List<String>) raw)[0] : (String) raw;
                if (email != null) {
                    value = userIds.get(email.toLowerCase());
                    if (value == null) {
                        skip = true;
                        notes.add(
                            'No active Salesforce user has the email of the Asana ' +
                                m.label() +
                                '; ' +
                                m.label() +
                                ' not changed.'
                        );
                    }
                }
            } else if (entry.kind == AsanaFieldCatalog.ValueKind.RICH_TEXT && d.isHtmlFormatted()) {
                skip = current instanceof String && AsanaRichText.sameContent((String) current, task.htmlNotes);
                value = AsanaFieldCatalog.convert(entry, m, task.htmlNotes, d);
            } else {
                value = AsanaFieldCatalog.convert(
                    entry,
                    m,
                    AsanaFieldCatalog.rawValue(task, m, statusProjectGid, false),
                    d
                );
                if (value != null && !isAllowedPicklistValue(m.copadoField, d, value)) {
                    skip = true;
                    notes.add('"' + value + '" is not a value of ' + d.getLabel() + '; ' + m.label() + ' not changed.');
                }
            }
            if (skip || sameValue(current, value)) {
                continue;
            }
            if (waitingFields != null && waitingFields.contains(m.copadoField)) {
                notes.add(d.getLabel() + ' kept: its Copado change has not reached Asana yet.');
                continue;
            }
            story.put(m.copadoField, value);
            changed.add(m.label());
        }
        return changed;
    }

    /**
     * The Copado status a task implies. Copado has more statuses than a project has sections, so a
     * finer Copado status is kept:
     *  - while Asana's status has not changed since the story last agreed with it
     *    (Asana_Status_Key__c), whatever the Copado status is, mapped or not. Writing the "Copado
     *    Story" field changes the task's modified_at, so the poll reads the task again after every
     *    Copado change, but only a status change made in Asana may change Copado's status. A linked
     *    story that has not recorded Asana's status yet (adopted: Copado's values won) keeps its
     *    status and starts recording;
     *  - and when the current status already sends the task where it is (e.g. Ready For Testing ->
     *    In Review).
     */
    private String statusValue(
        AsanaTask task,
        copado__User_Story__c story,
        String projectGid,
        List<String> notes,
        Boolean keepUnchangedStatus
    ) {
        String current = (String) story.get(cfg.statusField());
        AsanaSyncConfig.ProjectMapping project = cfg.projectFor(projectGid);
        if (project == null) {
            return null; // e.g. still in the intake project: no status table there
        }
        String valueGid;
        String valueName;
        if (project.statusFromField()) {
            AsanaTask.CustomFieldValue field = task.customFields.get(project.statusFieldGid);
            valueGid = field?.enumGid;
            valueName = field?.enumName;
        } else {
            AsanaTask.Membership membership = task.membership(projectGid);
            valueGid = membership?.sectionGid;
            valueName = membership?.sectionName;
        }
        if (keepUnchangedStatus) {
            String key = AsanaSyncConfig.statusKey(valueGid, task.completed);
            String lastKey = story.Asana_Status_Key__c;
            story.Asana_Status_Key__c = key;
            if (current != null && (lastKey == null || key.equals(lastKey))) {
                return current;
            }
        }
        AsanaSyncConfig.StatusMapping target = cfg.outboundStatusFor(projectGid, current);
        Boolean consistent =
            target != null &&
            (target.valueGid == null ||
            target.valueGid == valueGid) &&
            target.completesTask == task.completed;
        if (consistent) {
            return current;
        }
        String status = cfg.copadoStatusFor(projectGid, valueGid, valueName, task.completed);
        if (status == null) {
            notes.add(
                'Asana status "' +
                    (valueName == null ? '(none)' : valueName) +
                    '"' +
                    (task.completed ? ' (completed)' : '') +
                    ' has no status mapping; status not changed.'
            );
        }
        return status;
    }

    private Boolean isAllowedPicklistValue(String fieldName, Schema.DescribeFieldResult d, Object value) {
        Schema.DisplayType type = d.getType();
        if (type != Schema.DisplayType.PICKLIST && type != Schema.DisplayType.MULTIPICKLIST) {
            return true;
        }
        if (!d.isRestrictedPicklist()) {
            return true;
        }
        if (!picklistValues.containsKey(fieldName)) {
            Set<String> values = new Set<String>();
            for (Schema.PicklistEntry e : d.getPicklistValues()) {
                if (e.isActive()) {
                    values.add(e.getValue());
                }
            }
            picklistValues.put(fieldName, values);
        }
        for (String part : String.valueOf(value).split(';')) {
            if (!picklistValues.get(fieldName).contains(part)) {
                return false;
            }
        }
        return true;
    }

    /** Strings compare exactly (Apex == ignores case, which would hide a title's case change). */
    @TestVisible
    private static Boolean sameValue(Object current, Object incoming) {
        if (current == null || incoming == null) {
            return current == incoming;
        }
        if (current instanceof String && incoming instanceof String) {
            return ((String) current).equals((String) incoming);
        }
        return current == incoming;
    }

    private AsanaPlanning.Resolver newResolver(
        List<AsanaTask> tasks,
        List<copado__User_Story__c> stories,
        List<Id> moreProjectIds,
        Boolean dryRun
    ) {
        AsanaPlanning.Resolver resolver = new AsanaPlanning.Resolver(cfg, logDirection);
        resolver.dryRun = dryRun;
        Set<Id> projectIds = new Set<Id>(moreProjectIds);
        for (copado__User_Story__c story : stories) {
            projectIds.add((Id) story.get('copado__Project__c'));
        }
        resolver.preload(tasks, projectIds);
        return resolver;
    }

    private Map<String, copado__User_Story__c> loadByGid(List<AsanaTask> tasks) {
        Set<String> fieldNames = new Set<String>{
            'id',
            'name',
            'asana_task_gid__c',
            'asana_modified_at__c',
            'asana_project_gid__c',
            'asana_url__c',
            'asana_intake__c',
            'asana_status_key__c',
            'copado__project__c'
        };
        for (AsanaSyncConfig.FieldMapping m : cfg.fields) {
            fieldNames.add(m.copadoField.toLowerCase());
        }
        List<String> gids = new List<String>();
        for (AsanaTask task : tasks) {
            gids.add(task.gid);
        }
        String soql =
            'SELECT ' +
            String.join(new List<String>(fieldNames), ', ') +
            ' FROM copado__User_Story__c WHERE Asana_Task_Gid__c IN :gids';
        Map<String, copado__User_Story__c> result = new Map<String, copado__User_Story__c>();
        for (copado__User_Story__c story : (List<copado__User_Story__c>) Database.query(soql)) {
            result.put(story.Asana_Task_Gid__c, story);
        }
        return result;
    }

    /** Stories named in the "Copado Story" field of tasks that are not linked yet, by lower-case name. */
    /**
     * The Copado story an unlinked task names: in its "Copado Story" field, or, for a task in the
     * intake project, at the start of its name.
     */
    private String reference(AsanaTask task, AsanaSyncConfig.ProjectMapping listedIn, Boolean fromIntake) {
        String reference = task.storyReference(
            listedIn == null ? null : listedIn.storyFieldGid,
            AsanaSyncConfig.STORY_FIELD_NAME
        );
        if (reference == null && fromIntake) {
            reference = AsanaTask.leadingStoryReference(task.name);
        }
        return reference;
    }

    private Map<String, copado__User_Story__c> loadByReference(
        List<AsanaTask> tasks,
        Map<String, copado__User_Story__c> byGid,
        AsanaSyncConfig.ProjectMapping listedIn,
        Boolean fromIntake
    ) {
        Set<String> names = new Set<String>();
        for (AsanaTask task : tasks) {
            if (!byGid.containsKey(task.gid)) {
                String reference = reference(task, listedIn, fromIntake);
                if (reference != null) {
                    names.add(reference);
                }
            }
        }
        Map<String, copado__User_Story__c> result = new Map<String, copado__User_Story__c>();
        if (names.isEmpty()) {
            return result;
        }
        for (copado__User_Story__c story : [
            SELECT Id, Name, Asana_Task_Gid__c, Asana_Project_Gid__c, Asana_Intake__c, copado__Project__r.Name
            FROM copado__User_Story__c
            WHERE Name IN :names
        ]) {
            result.put(story.Name.toLowerCase(), story);
        }
        return result;
    }

    private Map<String, Id> loadProjects() {
        Set<String> names = new Set<String>();
        for (AsanaSyncConfig.ProjectMapping p : cfg.projects) {
            if (String.isNotBlank(p.copadoProjectName)) {
                names.add(p.copadoProjectName);
            }
        }
        Map<String, Id> result = new Map<String, Id>();
        for (copado__Project__c p : [SELECT Id, Name FROM copado__Project__c WHERE Name IN :names]) {
            result.put(p.Name.toLowerCase(), p.Id);
        }
        return result;
    }

    private Map<String, Id> loadUsers(List<AsanaTask> tasks) {
        Set<String> emails = new Set<String>();
        for (AsanaTask task : tasks) {
            if (task.assigneeEmail != null) {
                emails.add(task.assigneeEmail.toLowerCase());
            }
            for (AsanaTask.CustomFieldValue value : task.customFields.values()) {
                for (String email : value.peopleEmails) {
                    emails.add(email.toLowerCase());
                }
            }
        }
        Map<String, Id> result = new Map<String, Id>();
        if (emails.isEmpty()) {
            return result;
        }
        for (User u : [SELECT Id, Email FROM User WHERE IsActive = TRUE AND Email IN :emails ORDER BY CreatedDate]) {
            String key = u.Email.toLowerCase();
            if (!result.containsKey(key)) {
                result.put(key, u.Id);
            }
        }
        return result;
    }

    private Schema.DescribeFieldResult describe(String fieldName) {
        return storyFields.get(fieldName.toLowerCase()).getDescribe();
    }

    private static String taskLabel(AsanaTask task) {
        return 'Asana task "' + (task.name == null ? task.gid : task.name.abbreviate(80)) + '"';
    }

    private static String describeErrors(List<Database.Error> errors) {
        List<String> messages = new List<String>();
        for (Database.Error e : errors) {
            messages.add(
                e.getMessage() + (e.getFields().isEmpty() ? '' : ' [' + String.join(e.getFields(), ', ') + ']')
            );
        }
        return String.join(messages, '; ');
    }
}
