/**
 * Re-reads one Asana task and applies it to its user story, the way a poll would, then sends
 * anything the story still has waiting in the outbox. Started by the Sync now button on the
 * user story's Asana panel (AsanaStoryTraceController.syncNow).
 */
public without sharing class AsanaTaskRefreshJob implements Queueable, Database.AllowsCallouts {
    private final String taskGid;
    private final String projectGid;

    public AsanaTaskRefreshJob(String taskGid, String projectGid) {
        this.taskGid = taskGid;
        this.projectGid = projectGid;
    }

    public void execute(QueueableContext context) {
        if (!AsanaSyncConfig.get().syncEnabled) {
            return;
        }
        try {
            Map<String, Object> node = new AsanaClient()
                .getObject(
                    '/tasks/' +
                        AsanaClient.encode(taskGid) +
                        AsanaClient.query(new Map<String, String>{ 'opt_fields' => AsanaClient.TASK_FIELDS })
                );
            AsanaTask task = AsanaTask.fromNode(node);
            AsanaTaskSync.Result result = new AsanaTaskSync(AsanaSyncLogger.INBOUND)
                .apply(new List<AsanaTask>{ task }, homeProject(task));
            AsanaOutbox.record(result.outbound);
            if (result.skipped > 0) {
                AsanaSyncLogger.log(
                    AsanaSyncLogger.INBOUND,
                    AsanaSyncLogger.SKIPPED,
                    taskGid,
                    null,
                    'Sync now: the story already has the latest version of this task.'
                );
            }
        } catch (Exception e) {
            AsanaSyncLogger.log(
                AsanaSyncLogger.INBOUND,
                AsanaSyncLogger.ERROR,
                taskGid,
                null,
                'Sync now could not read the task: ' + e.getMessage()
            );
        }
        AsanaSyncLogger.flush();
        AsanaOutbox.drainSoon();
    }

    /** The project the story is filed under, else the first mapped project the task is in. */
    private String homeProject(AsanaTask task) {
        if (projectGid != null && task.memberships.containsKey(projectGid)) {
            return projectGid;
        }
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        for (String gid : task.memberships.keySet()) {
            if (cfg.projectFor(gid) != null) {
                return gid;
            }
        }
        return projectGid;
    }
}
