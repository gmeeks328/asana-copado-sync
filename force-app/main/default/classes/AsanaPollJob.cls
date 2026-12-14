/**
 * Brings Asana changes into Copado. For each mapped project, then the intake project, it pages
 * through the tasks modified since the last run and applies them with AsanaTaskSync, one page per
 * job. The first run reads every task (the initial backfill). The watermark (Last_Polled_At__c)
 * only moves when every project finished cleanly. Each finished run also drains the Asana outbox,
 * which is how Copado changes from users without the Asana_Send permission, and failed sends,
 * reach Asana.
 *
 * Runs as the admin who scheduled it. Schedule with AsanaSetup.schedulePolling(); run once with
 * AsanaSetup.runPollNow().
 */
public without sharing class AsanaPollJob implements Queueable, Database.AllowsCallouts {
    /** Overlap with the previous run so edits in flight during that run are not missed. */
    private static final Integer OVERLAP_MINUTES = 5;
    @TestVisible
    private static final Integer PAGE_SIZE = 50;

    @TestVisible
    private Integer projectIndex = 0;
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
        if (runStartedAt == null) {
            runStartedAt = Datetime.now();
            since = cfg.lastPolledAt == null
                ? null
                : cfg.lastPolledAt.addMinutes(-OVERLAP_MINUTES).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
        }
        List<String> projectGids = cfg.pollProjectGids();
        if (projectIndex < projectGids.size()) {
            pollPage(projectGids[projectIndex]);
        }
        Boolean finished = projectIndex >= projectGids.size();
        if (finished && !failed) {
            saveWatermark(runStartedAt);
        }
        AsanaSyncLogger.flush();
        if (finished) {
            AsanaOutbox.drainSoon();
        } else if (!Test.isRunningTest()) {
            System.enqueueJob(this); // tests cannot chain queueables
        }
    }

    private void pollPage(String projectGid) {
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
            projectIndex++;
        }
    }

    private static void saveWatermark(Datetime value) {
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        if (settings.Id == null) {
            settings.SetupOwnerId = UserInfo.getOrganizationId();
        }
        settings.Last_Polled_At__c = value;
        upsert settings;
    }
}
