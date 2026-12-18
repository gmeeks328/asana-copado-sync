/**
 * Buffers Asana_Sync_Log__c rows and inserts them in one DML at the end of a transaction.
 * Buffering keeps DML out of the way of callouts (Salesforce forbids callouts after DML).
 */
public without sharing class AsanaSyncLogger {
    public static final String INBOUND = 'Inbound';
    public static final String OUTBOUND = 'Outbound';
    public static final String POLL = 'Poll';
    public static final String NIGHTLY = 'Nightly';
    public static final String CONFIG = 'Config';

    public static final String SUCCESS = 'Success';
    public static final String SKIPPED = 'Skipped';
    public static final String ERROR = 'Error';

    private static List<Asana_Sync_Log__c> pending = new List<Asana_Sync_Log__c>();

    /**
     * Buffers one log row. recordId is the user story, or a user story task (subtask sync): each
     * fills its own lookup. Any other record (a sprint or release) fills neither: its message names it.
     */
    public static void log(String direction, String status, String taskGid, Id recordId, String message) {
        Schema.SObjectType recordType = recordId == null ? null : recordId.getSObjectType();
        Boolean isTask = recordType == copado__User_Story_Task__c.SObjectType;
        Boolean isStory = recordType == copado__User_Story__c.SObjectType;
        System.debug(
            status == ERROR ? LoggingLevel.ERROR : LoggingLevel.INFO,
            'Asana sync ' + direction + ' ' + status + ' ' + taskGid + ': ' + message
        );
        pending.add(
            new Asana_Sync_Log__c(
                Direction__c = direction,
                Status__c = status,
                Asana_Task_Gid__c = taskGid == null ? null : taskGid.abbreviate(32),
                User_Story__c = isStory ? recordId : null,
                User_Story_Task__c = isTask ? recordId : null,
                Message__c = message == null ? null : message.abbreviate(32000)
            )
        );
    }

    /** Logs immediately (not buffered), tagged with the async job or deployment it reports on. */
    public static void logNow(String direction, String status, String jobId, String message) {
        Database.insert(
            new Asana_Sync_Log__c(
                Direction__c = direction,
                Status__c = status,
                Job_Id__c = jobId,
                Message__c = message == null ? null : message.abbreviate(32000)
            ),
            false
        );
    }

    public static void flush() {
        if (pending.isEmpty()) {
            return;
        }
        List<Asana_Sync_Log__c> rows = pending;
        pending = new List<Asana_Sync_Log__c>();
        // Never let logging failures break the sync itself.
        Database.insert(rows, false);
    }

    @TestVisible
    private static Integer pendingCount() {
        return pending.size();
    }
}
