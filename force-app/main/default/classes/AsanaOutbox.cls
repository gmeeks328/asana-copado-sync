/**
 * Transactional outbox for Copado -> Asana changes.
 *
 * record() writes one Asana_Outbox__c row per user story in the same transaction as the change,
 * so a change is not lost when Asana is slow, rate-limited or down. New changes merge into the
 * story's existing row. AsanaOutboundQueueable sends due rows with the story's current values and
 * calls complete(): a sent row is deleted, a failed one is retried with exponential backoff, and
 * after MAX_ATTEMPTS it stays as Failed until the story changes again. Changes Asana refuses
 * outright (e.g. a deleted task) become Failed at once instead of retrying.
 *
 * Besides Copado field names a row can carry markers: LINK (send the task update even with no
 * field change, so the "Copado Story" field is written), ATTACH (add the link to the story as a
 * task attachment, once) and ROUTE (move the task from the intake project to the project mapped
 * to the story's Copado project).
 *
 * Sending a row twice is harmless: Asana updates set values, and the link attachment is only
 * added when the task has none. Version__c makes sure a change that arrives while a row is being
 * sent is never cleared by that send.
 */
public without sharing class AsanaOutbox {
    public static final String PENDING = 'Pending';
    public static final String FAILED = 'Failed';
    /** Failed sends before a row is parked as Failed (about 28 hours of retries). */
    @TestVisible
    private static final Integer MAX_ATTEMPTS = 8;
    /** Retries follow the 15-minute poll tick: 15, 30, 60 ... minutes, at most 12 hours apart. */
    @TestVisible
    private static final Integer BASE_DELAY_MINUTES = 15;
    @TestVisible
    private static final Integer MAX_DELAY_MINUTES = 720;

    public static final String LINK = '#link';
    public static final String ROUTE = '#route';
    /** Ask for the story link attachment to be added if the task does not have it yet. */
    public static final String ATTACH = '#attach';

    /** Set when a drain was requested; tests check it because they cannot chain queueables. */
    @TestVisible
    private static Boolean drainRequested = false;

    /**
     * Records changes to send (story id -> changed Copado field API names and markers; an empty
     * set means only the Copado link needs writing). Returns save errors instead of throwing, so callers
     * such as the user story trigger never block a save.
     */
    public static List<String> record(Map<Id, Set<String>> changes) {
        List<String> errors = new List<String>();
        if (changes == null || changes.isEmpty()) {
            return errors;
        }
        Set<String> keys = new Set<String>();
        for (Id storyId : changes.keySet()) {
            keys.add(String.valueOf(storyId));
        }
        Map<String, Asana_Outbox__c> existing = new Map<String, Asana_Outbox__c>();
        for (Asana_Outbox__c row : [
            SELECT Id, Record_Key__c, Changed_Fields__c, Version__c
            FROM Asana_Outbox__c
            WHERE Record_Key__c IN :keys
            FOR UPDATE
        ]) {
            existing.put(row.Record_Key__c, row);
        }
        List<Asana_Outbox__c> rows = new List<Asana_Outbox__c>();
        for (Id storyId : changes.keySet()) {
            String key = String.valueOf(storyId);
            Asana_Outbox__c current = existing.get(key);
            Set<String> fields = new Set<String>(changes.get(storyId));
            if (fields.isEmpty()) {
                fields.add(LINK);
            }
            if (current != null) {
                fields.addAll(fields(current));
            }
            // A sprint or release (AsanaPlanning) fills neither lookup: Record_Key__c names it.
            Schema.SObjectType recordType = storyId.getSObjectType();
            Boolean isTask = recordType == copado__User_Story_Task__c.SObjectType;
            Boolean isStory = recordType == copado__User_Story__c.SObjectType;
            rows.add(
                new Asana_Outbox__c(
                    Record_Key__c = key,
                    User_Story__c = isStory ? storyId : null,
                    User_Story_Task__c = isTask ? storyId : null,
                    Changed_Fields__c = String.join(new List<String>(fields), ','),
                    Status__c = PENDING,
                    Attempts__c = 0,
                    Next_Attempt_At__c = Datetime.now(),
                    Version__c = current == null || current.Version__c == null ? 1 : current.Version__c + 1
                )
            );
        }
        for (Database.UpsertResult result : Database.upsert(rows, Asana_Outbox__c.Record_Key__c, false)) {
            for (Database.Error e : result.getErrors()) {
                errors.add(e.getMessage());
            }
        }
        return errors;
    }

    /** Starts a drain (as the running user) unless one is already waiting to start. */
    public static void drainSoon() {
        drainRequested = true;
        if (Test.isRunningTest() || drainWaiting() || !hasDue()) {
            return;
        }
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            return; // an enqueue over the limit cannot be caught; the next poll drains instead
        }
        System.enqueueJob(new AsanaOutboundQueueable());
    }

    /** Rows that are due, oldest first. */
    public static List<Asana_Outbox__c> due(Integer max) {
        Datetime now = Datetime.now();
        return [
            SELECT Id, Record_Key__c, User_Story__c, Changed_Fields__c, Version__c, Attempts__c
            FROM Asana_Outbox__c
            WHERE Status__c = :PENDING AND Next_Attempt_At__c <= :now
            ORDER BY Next_Attempt_At__c
            LIMIT :max
        ];
    }

    public static Boolean hasDue() {
        Datetime now = Datetime.now();
        return [SELECT COUNT() FROM Asana_Outbox__c WHERE Status__c = :PENDING AND Next_Attempt_At__c <= :now] > 0;
    }

    /**
     * Copado fields still waiting to be sent, per story (Pending rows only: a Failed row gave up,
     * and Asana's value applies again). Inbound sync
     * leaves these alone, so a Copado edit is never overwritten before it reached Asana.
     */
    public static Map<Id, Set<String>> waitingFields(Set<Id> storyIds) {
        Map<Id, Set<String>> result = new Map<Id, Set<String>>();
        if (storyIds == null || storyIds.isEmpty()) {
            return result;
        }
        Set<String> keys = new Set<String>();
        for (Id storyId : storyIds) {
            keys.add(String.valueOf(storyId));
        }
        for (Asana_Outbox__c row : [
            SELECT Record_Key__c, User_Story__c, Changed_Fields__c
            FROM Asana_Outbox__c
            WHERE Record_Key__c IN :keys AND Status__c = :PENDING
        ]) {
            result.put(storyId(row), fields(row));
        }
        return result;
    }

    public static Id storyId(Asana_Outbox__c row) {
        return row.User_Story__c != null ? row.User_Story__c : Id.valueOf(row.Record_Key__c);
    }

    public static Set<String> fields(Asana_Outbox__c row) {
        Set<String> result = new Set<String>();
        for (
            String field : String.isBlank(row.Changed_Fields__c) ? new List<String>() : row.Changed_Fields__c.split(',')
        ) {
            if (String.isNotBlank(field)) {
                result.add(field.trim());
            }
        }
        return result;
    }

    public static void complete(List<Asana_Outbox__c> sent, Map<Id, String> errors) {
        complete(sent, errors, new Set<Id>());
    }

    /**
     * Settles rows after a send (story id -> error message for the ones that failed). Stories in
     * `rejected` failed in a way retrying can't fix and are parked as Failed straight away. Rows
     * that received a new change during the send are left due, so the next drain sends them again.
     */
    public static void complete(List<Asana_Outbox__c> sent, Map<Id, String> errors, Set<Id> rejected) {
        Map<Id, Asana_Outbox__c> current = new Map<Id, Asana_Outbox__c>(
            [SELECT Id, Version__c, Attempts__c FROM Asana_Outbox__c WHERE Id IN :sent FOR UPDATE]
        );
        List<Asana_Outbox__c> done = new List<Asana_Outbox__c>();
        List<Asana_Outbox__c> retries = new List<Asana_Outbox__c>();
        for (Asana_Outbox__c row : sent) {
            Asana_Outbox__c now = current.get(row.Id);
            if (now == null || now.Version__c != row.Version__c) {
                continue; // removed, or changed again while in flight: still due
            }
            String error = errors.get(storyId(row));
            if (error == null) {
                done.add(now);
                continue;
            }
            Integer attempts = (now.Attempts__c == null ? 0 : now.Attempts__c.intValue()) + 1;
            Boolean permanent = rejected.contains(storyId(row));
            Boolean giveUp = permanent || attempts >= MAX_ATTEMPTS;
            retries.add(
                new Asana_Outbox__c(
                    Id = row.Id,
                    Attempts__c = attempts,
                    Last_Error__c = error.abbreviate(5000),
                    Status__c = giveUp ? FAILED : PENDING,
                    Next_Attempt_At__c = giveUp ? null : Datetime.now().addMinutes(delayMinutes(attempts))
                )
            );
            if (giveUp && !permanent) {
                // a rejection was already logged by the sender
                AsanaSyncLogger.log(
                    AsanaSyncLogger.OUTBOUND,
                    AsanaSyncLogger.ERROR,
                    null,
                    storyId(row),
                    'Gave up after ' +
                        attempts +
                        ' failed attempts; the next change to this record sends it again. Last error: ' +
                        error
                );
            }
        }
        Database.update(retries, false);
        Database.delete(done, false);
    }

    /** Minutes to wait after the given number of consecutive failures. */
    @TestVisible
    private static Integer delayMinutes(Integer attempts) {
        Integer exponent = Math.min(Math.max(attempts - 1, 0), 10);
        return Math.min(BASE_DELAY_MINUTES * Math.pow(2, exponent).intValue(), MAX_DELAY_MINUTES);
    }

    private static Boolean drainWaiting() {
        return [
                SELECT COUNT()
                FROM AsyncApexJob
                WHERE
                    ApexClass.Name = 'AsanaOutboundQueueable'
                    AND JobType = 'Queueable'
                    AND Status IN ('Queued', 'Preparing', 'Holding')
            ] > 0;
    }
}
