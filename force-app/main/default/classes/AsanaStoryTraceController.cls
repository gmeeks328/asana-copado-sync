/**
 * One user story's Asana trace, for the Asana panel on the user story record page: which Asana task
 * it is linked to, when it last synced, whether a change is waiting to be sent, and the sync's own
 * log for that story.
 *
 * Two actions: syncNow re-reads the linked task and sends anything waiting; sendToAsana asks the
 * Asana intake rule to create a task for a story that has none.
 */
public with sharing class AsanaStoryTraceController {
    @TestVisible
    private static final Integer EVENT_LIMIT = 20;

    public static final String NOT_LINKED = 'Not linked';
    public static final String REQUESTED = 'Requested in Asana';
    public static final String SYNCED = 'Synced';
    public static final String NEVER_SYNCED = 'Linked, never synced';
    public static final String WAITING = 'Waiting to send';
    public static final String FAILED = 'Send failed';

    public static final String INTAKE_REQUESTED = 'Send to Asana';

    /** Tests set whether the running user may send to Asana; null asks the Asana_Send permission. */
    @TestVisible
    private static Boolean canSendOverride;

    @AuraEnabled
    public static StoryTrace getTrace(Id recordId) {
        copado__User_Story__c story = loadStory(recordId);
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        StoryTrace trace = new StoryTrace();
        trace.storyName = story.Name;
        trace.taskGid = story.Asana_Task_Gid__c;
        trace.url = story.Asana_URL__c;
        trace.projectGid = story.Asana_Project_Gid__c;
        AsanaSyncConfig.ProjectMapping project = cfg.projectFor(story.Asana_Project_Gid__c);
        trace.projectName = project == null ? null : project.projectName;
        trace.lastSynced = format(story.Asana_Last_Synced__c);
        trace.asanaModifiedAt = formatIso(story.Asana_Modified_At__c);
        trace.syncEnabled = cfg.syncEnabled;
        trace.linked = String.isNotBlank(story.Asana_Task_Gid__c);
        trace.intakeRequested = story.Asana_Intake__c == INTAKE_REQUESTED;
        trace.canSendToAsana =
            !trace.linked &&
            String.isNotBlank(cfg.intakeProjectGid) &&
            Schema.SObjectType.copado__User_Story__c.fields.Asana_Intake__c.isUpdateable();
        trace.canSendNow = canSend();

        applyOutbox(trace, recordId);
        trace.events = events(recordId, story.Asana_Task_Gid__c);
        trace.state = state(trace, story);
        return trace;
    }

    /**
     * Re-reads the linked task from Asana and sends anything this story still has waiting, now if
     * the user may send to Asana, otherwise at the next poll. Returns a sentence for the panel.
     */
    @AuraEnabled
    public static String syncNow(Id recordId) {
        copado__User_Story__c story = loadStory(recordId);
        if (String.isBlank(story.Asana_Task_Gid__c)) {
            throw readable('This user story is not linked to an Asana task.');
        }
        if (!AsanaSyncConfig.get().syncEnabled) {
            throw readable('Sync is off. An admin can switch it on in the Asana Sync Setup tab.');
        }
        // Re-queue anything parked as Failed, so it is tried again straight away.
        Boolean hadWaiting = !AsanaOutbox.waitingFields(new Set<Id>{ recordId }).isEmpty() || failedRow(recordId);
        if (hadWaiting) {
            List<String> errors = AsanaOutbox.record(new Map<Id, Set<String>>{ recordId => new Set<String>() });
            if (!errors.isEmpty()) {
                throw readable('Could not queue the send: ' + String.join(errors, '; '));
            }
        }
        if (!canSend()) {
            return 'Queued. The next scheduled sync brings this story up to date.';
        }
        try {
            System.enqueueJob(new AsanaTaskRefreshJob(story.Asana_Task_Gid__c, story.Asana_Project_Gid__c));
        } catch (Exception e) {
            throw readable('Could not start the sync: ' + e.getMessage());
        }
        return 'Syncing with Asana. This panel refreshes in a few seconds.';
    }

    /** Asks the Asana intake rule to create a task for this story. */
    @AuraEnabled
    public static String sendToAsana(Id recordId) {
        copado__User_Story__c story = loadStory(recordId);
        if (String.isNotBlank(story.Asana_Task_Gid__c)) {
            throw readable('This user story already has an Asana task.');
        }
        if (String.isBlank(AsanaSyncConfig.get().intakeProjectGid)) {
            throw readable(
                'Sending stories to Asana is not set up yet. An admin can set the intake project in the Asana Sync Setup tab.'
            );
        }
        story.Asana_Intake__c = INTAKE_REQUESTED;
        try {
            Database.update(story, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw readable('Could not update the story: ' + e.getMessage());
        }
        return 'Requested. Asana creates the task in a moment, and the next sync links it here.';
    }

    // ------------------------------------------------------------------ pieces

    private static copado__User_Story__c loadStory(Id recordId) {
        List<copado__User_Story__c> stories = [
            SELECT
                Name,
                Asana_Task_Gid__c,
                Asana_URL__c,
                Asana_Project_Gid__c,
                Asana_Last_Synced__c,
                Asana_Modified_At__c,
                Asana_Intake__c
            FROM copado__User_Story__c
            WHERE Id = :recordId
            LIMIT 1
        ];
        if (stories.isEmpty()) {
            throw readable('That user story could not be read.');
        }
        return stories[0];
    }

    private static Boolean canSend() {
        return canSendOverride != null ? canSendOverride : FeatureManagement.checkPermission('Asana_Send');
    }

    private static Boolean failedRow(Id recordId) {
        return [
                SELECT COUNT()
                FROM Asana_Outbox__c
                WHERE Record_Key__c = :String.valueOf(recordId) AND Status__c = :AsanaOutbox.FAILED
            ] > 0;
    }

    private static void applyOutbox(StoryTrace trace, Id recordId) {
        for (Asana_Outbox__c row : [
            SELECT Status__c, Attempts__c, Next_Attempt_At__c, Last_Error__c, Changed_Fields__c
            FROM Asana_Outbox__c
            WHERE Record_Key__c = :String.valueOf(recordId)
            LIMIT 1
        ]) {
            trace.outboxStatus = row.Status__c;
            trace.outboxAttempts = row.Attempts__c == null ? 0 : row.Attempts__c.intValue();
            trace.outboxNextAttempt = format(row.Next_Attempt_At__c);
            trace.outboxLastError = row.Last_Error__c;
            trace.outboxFields = readableFields(row.Changed_Fields__c);
        }
    }

    /** Field labels instead of API names; markers such as #link read as words. */
    @TestVisible
    private static String readableFields(String stored) {
        if (String.isBlank(stored)) {
            return null;
        }
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        List<String> labels = new List<String>();
        for (String name : stored.split(',')) {
            name = name.trim();
            if (name == AsanaOutbox.LINK) {
                labels.add('Copado Story field');
            } else if (name == AsanaOutbox.ROUTE) {
                labels.add('Move to project');
            } else if (name == AsanaOutbox.ATTACH) {
                labels.add('Story link');
            } else if (fields.containsKey(name.toLowerCase())) {
                labels.add(fields.get(name.toLowerCase()).getDescribe().getLabel());
            } else if (String.isNotBlank(name)) {
                labels.add(name);
            }
        }
        return String.join(labels, ', ');
    }

    /**
     * This story's log entries, newest first, plus entries recorded against its task before the
     * story existed (a failed first import names the task, not a story).
     */
    private static List<TraceEvent> events(Id recordId, String taskGid) {
        List<TraceEvent> result = new List<TraceEvent>();
        List<Asana_Sync_Log__c> logs = String.isBlank(taskGid)
            ? [
                  SELECT CreatedDate, Direction__c, Status__c, Message__c, Job_Id__c, User_Story__c
                  FROM Asana_Sync_Log__c
                  WHERE User_Story__c = :recordId
                  ORDER BY CreatedDate DESC
                  LIMIT :EVENT_LIMIT
              ]
            : [
                  SELECT CreatedDate, Direction__c, Status__c, Message__c, Job_Id__c, User_Story__c
                  FROM Asana_Sync_Log__c
                  WHERE User_Story__c = :recordId OR (Asana_Task_Gid__c = :taskGid AND User_Story__c = NULL)
                  ORDER BY CreatedDate DESC
                  LIMIT :EVENT_LIMIT
              ];
        for (Asana_Sync_Log__c log : logs) {
            TraceEvent event = new TraceEvent();
            event.occurred = format(log.CreatedDate);
            event.direction = log.Direction__c;
            event.status = log.Status__c;
            event.message = log.Message__c;
            event.jobId = log.Job_Id__c;
            event.aboutThisStory = log.User_Story__c != null;
            result.add(event);
        }
        return result;
    }

    /** The badge. Says what this org knows, never that Asana agrees. */
    private static String state(StoryTrace trace, copado__User_Story__c story) {
        if (!trace.linked) {
            return trace.intakeRequested ? REQUESTED : NOT_LINKED;
        }
        if (trace.outboxStatus == AsanaOutbox.FAILED) {
            return FAILED;
        }
        if (trace.outboxStatus == AsanaOutbox.PENDING) {
            return WAITING;
        }
        return story.Asana_Last_Synced__c == null ? NEVER_SYNCED : SYNCED;
    }

    private static String format(Datetime value) {
        return value == null ? null : value.format();
    }

    /** Asana's modified_at is stored as sent, e.g. 2026-10-07T09:10:55.123Z. */
    @TestVisible
    private static String formatIso(String iso) {
        if (String.isBlank(iso)) {
            return null;
        }
        try {
            String gmt = iso.trim().replace('T', ' ').substringBefore('.').removeEnd('Z').trim();
            return Datetime.valueOfGmt(gmt).format();
        } catch (Exception e) {
            return iso;
        }
    }

    private static AuraHandledException readable(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    // ------------------------------------------------------------------ views

    public class StoryTrace {
        @AuraEnabled
        public String storyName;
        @AuraEnabled
        public Boolean linked = false;
        @AuraEnabled
        public String state;
        @AuraEnabled
        public String taskGid;
        @AuraEnabled
        public String url;
        @AuraEnabled
        public String projectGid;
        @AuraEnabled
        public String projectName;
        @AuraEnabled
        public String lastSynced;
        @AuraEnabled
        public String asanaModifiedAt;
        @AuraEnabled
        public Boolean syncEnabled = false;
        @AuraEnabled
        public Boolean intakeRequested = false;
        @AuraEnabled
        public Boolean canSendToAsana = false;
        @AuraEnabled
        public Boolean canSendNow = false;
        @AuraEnabled
        public String outboxStatus;
        @AuraEnabled
        public Integer outboxAttempts = 0;
        @AuraEnabled
        public String outboxNextAttempt;
        @AuraEnabled
        public String outboxLastError;
        @AuraEnabled
        public String outboxFields;
        @AuraEnabled
        public List<TraceEvent> events = new List<TraceEvent>();
    }

    public class TraceEvent {
        @AuraEnabled
        public String occurred;
        @AuraEnabled
        public String direction;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public String message;
        @AuraEnabled
        public String jobId;
        @AuraEnabled
        public Boolean aboutThisStory;
    }
}
