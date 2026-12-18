/**
 * Lets one Asana poll run at a time: two at once could both import a new Asana task and make two
 * stories. Every way a poll starts goes through here: the schedule, Run now, an instant sync
 * ring, a run continuing in its next job, and a run polling once more after a ring. The schedule
 * queues AsanaPollJob directly (a scheduled class cannot change while scheduled), so a job checks
 * in with admit() before its first page.
 *
 * Under a row lock on the org's settings, a poll is started only when the one on record
 * (Poll_Job_Id__c) is no longer queued or running, and the new job is recorded in the same
 * commit, so the next caller (waiting on the lock) sees it. Checking the job list alone is not
 * enough: a job queued by a transaction that has not committed yet is not in it.
 *
 * Lock order is project state, then settings, everywhere (a poll saves feed tokens before its
 * watermark; a ring records itself before starting a poll), so the two cannot deadlock.
 */
public without sharing class AsanaPollGate implements Callable {
    private static final Set<String> ACTIVE_JOB_STATUSES = new Set<String>{
        'Queued',
        'Preparing',
        'Holding',
        'Processing'
    };

    /** Polls started in this transaction (tests read it; jobs cannot be chained in tests). */
    @TestVisible
    private static Integer started = 0;

    /** For callers that resolve the gate by name (a scheduled class locks what it references). */
    public Object call(String action, Map<String, Object> args) {
        if (action == 'start') {
            return start();
        }
        throw new IllegalArgumentException('Unknown action: ' + action);
    }

    /**
     * AsanaPollJob, before its first page: true when this job holds the gate. A job queued
     * without the gate (the schedule) yields to a poll that is queued or running, or else claims
     * the gate by passing its run to a recorded next job (it cannot record itself: that would be
     * DML before its callouts).
     */
    public static Boolean admit(AsanaPollJob job, Id jobId) {
        if (jobId == null) {
            return true; // run directly, not as a queued job (tests)
        }
        // No lock needed to recognise the holder: only the holder moves the gate while it runs,
        // and holding the lock through a whole page of callouts would hold up every ring.
        if (holds(Asana_Integration_Settings__c.getOrgDefaults().Poll_Job_Id__c, jobId)) {
            return true;
        }
        Asana_Integration_Settings__c gate = lock();
        if (holds(gate.Poll_Job_Id__c, jobId)) {
            return true;
        }
        if (!isActive(gate.Poll_Job_Id__c)) {
            record(gate, enqueue(job));
        }
        return false;
    }

    /** Starts a poll unless one is queued or running. Returns the new job's Id, or null. */
    public static Id start() {
        Asana_Integration_Settings__c gate = lock();
        if (isActive(gate.Poll_Job_Id__c)) {
            return null;
        }
        return record(gate, enqueue(new AsanaPollJob()));
    }

    /** AsanaPollJob, continuing its run in the next job: the gate passes to that job. */
    public static Id handOff(AsanaPollJob next) {
        return record(lock(), enqueue(next));
    }

    /**
     * AsanaPollJob, as its run finishes: polls once more when an instant sync ring arrived during
     * the run (that ring found this poll running and did not start one), otherwise frees the gate.
     * Read under the lock, so a ring is either seen here or finds the gate free.
     */
    public static Id finish(Id currentJobId, Datetime runStartedAt) {
        Asana_Integration_Settings__c gate = lock();
        if (!holds(gate.Poll_Job_Id__c, currentJobId) && isActive(gate.Poll_Job_Id__c)) {
            return null; // another poll holds the gate; it will see the ring
        }
        Id next = null;
        if (AsanaWebhooks.rungSince(runStartedAt)) {
            if (slotFree()) {
                next = enqueue(new AsanaPollJob());
            } else {
                AsanaWebhooks.ringAgain(); // no job slot left: the ring starts the poll instead
            }
        }
        return record(gate, next);
    }

    private static Asana_Integration_Settings__c lock() {
        List<Asana_Integration_Settings__c> rows = [
            SELECT Id, Poll_Job_Id__c
            FROM Asana_Integration_Settings__c
            WHERE SetupOwnerId = :UserInfo.getOrganizationId()
            LIMIT 1
            FOR UPDATE
        ];
        return rows.isEmpty()
            ? new Asana_Integration_Settings__c(SetupOwnerId = UserInfo.getOrganizationId())
            : rows[0];
    }

    /** Compared as Ids: an Id from enqueueJob prints as 15 characters, the stored one as 18. */
    private static Boolean holds(String holder, Id jobId) {
        if (String.isBlank(holder) || jobId == null) {
            return false;
        }
        try {
            return Id.valueOf(holder) == jobId;
        } catch (StringException e) {
            return false;
        }
    }

    @TestVisible
    private static Boolean isActive(String jobId) {
        if (String.isBlank(jobId)) {
            return false;
        }
        Id recordId;
        try {
            recordId = Id.valueOf(jobId);
        } catch (StringException e) {
            return false;
        }
        return [SELECT COUNT() FROM AsyncApexJob WHERE Id = :recordId AND Status IN :ACTIVE_JOB_STATUSES] > 0;
    }

    /**
     * A queueable may queue only one job, and Copado's own jobs can take that slot; an enqueue
     * over the limit cannot be caught and would roll the whole run back.
     */
    @TestVisible
    private static Boolean slotFree() {
        if (slotFreeOverride != null) {
            return slotFreeOverride;
        }
        return Limits.getQueueableJobs() < Limits.getLimitQueueableJobs();
    }

    @TestVisible
    private static Boolean slotFreeOverride;

    /** Queues the job, or returns null when no job slot is left (the run then stops cleanly). */
    private static Id enqueue(AsanaPollJob job) {
        if (!slotFree()) {
            return null;
        }
        started++;
        if (Test.isRunningTest() && System.isQueueable()) {
            return null; // tests cannot chain queueables
        }
        return System.enqueueJob(job);
    }

    private static Id record(Asana_Integration_Settings__c gate, Id jobId) {
        if (gate.Id == null && jobId == null) {
            return null;
        }
        gate.Poll_Job_Id__c = jobId;
        upsert gate;
        return jobId;
    }
}
