/**
 * Brings Asana changes into Copado. For each mapped project, then the intake project, it pages
 * through the tasks modified since the last run and applies them with AsanaTaskSync, one page per
 * job. The first run reads every task (the initial backfill). The watermark (Last_Polled_At__c)
 * only moves when every project finished cleanly. Each finished run also drains the Asana outbox,
 * which is how Copado changes from users without the Asana_Send permission, and failed sends,
 * reach Asana.
 *
 * With subtask sync on (Sync_Subtasks__c), each project's tasks are followed by its events feed:
 * editing a subtask does not change its parent's modified_at, but the project's events name it.
 * The stories whose subtasks changed have their subtask list read once and reconciled with
 * AsanaSubtaskSync. The feed's sync token is kept per project (Asana_Project_State__c) and saved
 * only after its events were applied.
 *
 * Runs one at a time: every start goes through AsanaPollGate. Runs as the admin who scheduled it
 * (or, started by an instant sync ring, as the Automated Process user). Schedule with AsanaSetup.schedulePolling(); run once with
 * AsanaSetup.runPollNow().
 */
public without sharing class AsanaPollJob implements Queueable, Database.AllowsCallouts {
    /** Overlap with the previous run so edits in flight during that run are not missed. */
    private static final Integer OVERLAP_MINUTES = 5;
    @TestVisible
    private static final Integer PAGE_SIZE = 50;

    /** Event reads per job; the rest of a busy feed is read by the next job in the chain. */
    @TestVisible
    private static final Integer EVENT_READS_PER_JOB = 5;
    /** Subtask lists read per job (each is one callout, or more for very long lists). */
    @TestVisible
    private static final Integer PARENTS_PER_JOB = 40;

    @TestVisible
    private Integer projectIndex = 0;
    /** The current project's tasks are done; its subtask events are being read. */
    @TestVisible
    private Boolean readingSubtasks = false;
    /** Story task gids whose subtasks still need reading, or null before the events are read. */
    private List<String> parentQueue;
    /** Sync token after the events read so far (saved once they are applied). */
    private String eventToken;
    private Boolean moreEvents = false;
    @TestVisible
    private String offset;
    private String since;
    private Datetime runStartedAt;
    private Boolean failed = false;

    public AsanaPollJob() {
    }

    public void execute(QueueableContext context) {
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        if (!cfg.syncEnabled) {
            return;
        }
        if (runStartedAt == null && !AsanaPollGate.admit(this, context == null ? null : context.getJobId())) {
            return; // another poll is running, or this run continues in a job that holds the gate
        }
        if (runStartedAt == null) {
            runStartedAt = Datetime.now();
            since = cfg.lastPolledAt == null
                ? null
                : cfg.lastPolledAt.addMinutes(-OVERLAP_MINUTES).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
        }
        List<String> projectGids = cfg.pollProjectGids();
        if (projectIndex < projectGids.size()) {
            if (readingSubtasks) {
                pollSubtasks(projectGids[projectIndex]);
            } else {
                pollPage(projectGids[projectIndex], cfg.syncSubtasks);
            }
        }
        Boolean finished = projectIndex >= projectGids.size();
        if (finished && !failed) {
            saveWatermark(runStartedAt);
        }
        AsanaSyncLogger.flush();
        if (finished) {
            // One job slot: a poll again (after a ring) drains the outbox itself when it finishes.
            if (AsanaPollGate.finish(context == null ? null : context.getJobId(), runStartedAt) == null) {
                AsanaOutbox.drainSoon();
            }
        } else if (!Test.isRunningTest()) {
            AsanaPollGate.handOff(this); // tests cannot chain queueables
        }
    }

    private void pollPage(String projectGid, Boolean followSubtasks) {
        Boolean pageFailed = false;
        try {
            AsanaClient.ListPage page = new AsanaClient()
                .getPage(
                    '/tasks' +
                    AsanaClient.query(
                        new Map<String, String>{
                            'project' => projectGid,
                            'modified_since' => since,
                            'opt_fields' => AsanaClient.TASK_FIELDS,
                            'limit' => String.valueOf(PAGE_SIZE)
                        }
                    ),
                    offset
                );
            AsanaTaskSync.Result result = new AsanaTaskSync(AsanaSyncLogger.POLL)
                .apply(AsanaTask.fromList(page.data), projectGid);
            AsanaOutbox.record(result.outbound);
            offset = page.nextOffset;
        } catch (Exception e) {
            failed = true;
            pageFailed = true;
            offset = null;
            AsanaSyncLogger.log(
                AsanaSyncLogger.POLL,
                AsanaSyncLogger.ERROR,
                null,
                null,
                'Polling Asana project ' +
                    projectGid +
                    ' failed; the next poll covers the same window again: ' +
                    e.getMessage()
            );
        }
        if (offset == null) {
            if (followSubtasks && !pageFailed) {
                readingSubtasks = true;
            } else {
                projectIndex++;
            }
        }
    }

    /**
     * One step of a project's subtask pass: read its events (first), then reconcile a batch of
     * the stories they name. When none are left, saves the token and moves to the next project.
     */
    private void pollSubtasks(String projectGid) {
        try {
            AsanaClient client = new AsanaClient();
            if (parentQueue == null) {
                readEvents(client, projectGid);
            }
            Map<String, List<AsanaSubtaskSync.Subtask>> batch = new Map<String, List<AsanaSubtaskSync.Subtask>>();
            while (!parentQueue.isEmpty() && batch.size() < PARENTS_PER_JOB) {
                String parentGid = parentQueue.remove(0);
                batch.put(parentGid, AsanaSubtaskSync.read(client, parentGid));
            }
            AsanaSubtaskSync.Result result = new AsanaSubtaskSync(AsanaSyncLogger.POLL).reconcile(batch);
            AsanaOutbox.record(result.outbound);
            if (!parentQueue.isEmpty()) {
                return;
            }
            if (moreEvents) {
                parentQueue = null; // read on from eventToken next job
                return;
            }
            saveEventToken(projectGid, eventToken);
        } catch (Exception e) {
            AsanaSyncLogger.log(
                AsanaSyncLogger.POLL,
                AsanaSyncLogger.ERROR,
                null,
                null,
                'Reading subtask changes of Asana project ' +
                    projectGid +
                    ' failed; the next poll reads the same changes again: ' +
                    e.getMessage()
            );
        }
        readingSubtasks = false;
        parentQueue = null;
        eventToken = null;
        moreEvents = false;
        projectIndex++;
    }

    /** Reads the project's events since the stored (or in-flight) token into parentQueue. */
    private void readEvents(AsanaClient client, String projectGid) {
        String token = eventToken;
        if (token == null) {
            for (Asana_Project_State__c state : [
                SELECT Events_Sync_Token__c
                FROM Asana_Project_State__c
                WHERE Project_Gid__c = :projectGid
                LIMIT 1
            ]) {
                token = state.Events_Sync_Token__c;
            }
        }
        Set<String> parents = new Set<String>();
        Set<String> taskGids = new Set<String>();
        moreEvents = false;
        for (Integer read = 0; read < EVENT_READS_PER_JOB; read++) {
            AsanaClient.EventPage page = client.getEvents(projectGid, token);
            if (page.restarted) {
                AsanaSyncLogger.log(
                    AsanaSyncLogger.POLL,
                    AsanaSyncLogger.SUCCESS,
                    null,
                    null,
                    (token == null
                        ? 'Started following subtask changes in Asana project ' + projectGid + '.'
                        : 'The subtask change feed of Asana project ' +
                          projectGid +
                          ' had expired and was restarted.') +
                    ' Subtask edits made before now are picked up by the nightly check.'
                );
                token = page.syncToken;
                break;
            }
            collect(page.data, parents, taskGids);
            token = page.syncToken;
            moreEvents = page.hasMore;
            if (!moreEvents) {
                break;
            }
        }
        eventToken = token;
        // Events on linked subtasks: re-read their story's task.
        if (!taskGids.isEmpty()) {
            for (copado__User_Story_Task__c task : [
                SELECT copado__User_Story__r.Asana_Task_Gid__c
                FROM copado__User_Story_Task__c
                WHERE Asana_Task_Gid__c IN :taskGids
            ]) {
                if (task.copado__User_Story__r.Asana_Task_Gid__c != null) {
                    parents.add(task.copado__User_Story__r.Asana_Task_Gid__c);
                }
            }
        }
        parentQueue = new List<String>();
        if (!parents.isEmpty()) {
            for (copado__User_Story__c story : [
                SELECT Asana_Task_Gid__c
                FROM copado__User_Story__c
                WHERE Asana_Task_Gid__c IN :parents
            ]) {
                parentQueue.add(story.Asana_Task_Gid__c);
            }
        }
    }

    /**
     * Picks the subtask-related task events: a task added under a parent task names that parent;
     * any other task event names the task, which matters if it is a linked subtask.
     */
    @TestVisible
    private static void collect(List<Object> events, Set<String> parents, Set<String> taskGids) {
        for (Object item : events) {
            if (!(item instanceof Map<String, Object>)) {
                continue;
            }
            Map<String, Object> event = (Map<String, Object>) item;
            Map<String, Object> resource = event.get('resource') instanceof Map<String, Object>
                ? (Map<String, Object>) event.get('resource')
                : null;
            if (resource == null || resource.get('resource_type') != 'task') {
                continue;
            }
            Map<String, Object> parent = event.get('parent') instanceof Map<String, Object>
                ? (Map<String, Object>) event.get('parent')
                : null;
            if (parent != null && parent.get('resource_type') == 'task') {
                parents.add((String) parent.get('gid'));
            }
            if (resource.get('gid') != null) {
                taskGids.add((String) resource.get('gid'));
            }
        }
    }

    private static void saveEventToken(String projectGid, String token) {
        upsert new Asana_Project_State__c(
            Project_Gid__c = projectGid,
            Events_Sync_Token__c = token,
            Events_Read_At__c = Datetime.now()
        )
            Asana_Project_State__c.Project_Gid__c;
    }

    private static void saveWatermark(Datetime value) {
        // Only this field: the cached settings could carry a stale Poll_Job_Id__c back.
        Asana_Integration_Settings__c settings = new Asana_Integration_Settings__c(
            Id = Asana_Integration_Settings__c.getOrgDefaults().Id,
            Last_Polled_At__c = value
        );
        if (settings.Id == null) {
            settings.SetupOwnerId = UserInfo.getOrganizationId();
        }
        upsert settings;
    }
}
