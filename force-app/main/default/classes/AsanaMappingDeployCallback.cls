/**
 * Runs when a mapping save from the Asana Sync Setup tab finishes deploying. Writes an
 * Asana_Sync_Log__c row (Direction "Config") tagged with the deployment Id, which the tab polls
 * through AsanaMappingController.getSaveStatus().
 */
public with sharing class AsanaMappingDeployCallback implements Metadata.DeployCallback {
    private final String summary;

    public AsanaMappingDeployCallback(String summary) {
        this.summary = summary;
    }

    public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
        String jobId = normalized(result.id);
        if (result.status == Metadata.DeployStatus.Succeeded) {
            AsanaSyncLogger.logNow(AsanaSyncLogger.CONFIG, AsanaSyncLogger.SUCCESS, jobId, summary);
            return;
        }
        List<String> problems = new List<String>();
        if (result.details != null && result.details.componentFailures != null) {
            for (Metadata.DeployMessage failure : result.details.componentFailures) {
                problems.add(failure.fullName + ': ' + failure.problem);
            }
        }
        if (problems.isEmpty() && result.errorMessage != null) {
            problems.add(result.errorMessage);
        }
        AsanaSyncLogger.logNow(
            AsanaSyncLogger.CONFIG,
            AsanaSyncLogger.ERROR,
            jobId,
            'Saving mappings failed (' + result.status + '): ' + String.join(problems, '; ')
        );
    }

    /** The 18-character form, which is what AsanaMappingController.getSaveStatus looks for. */
    private static String normalized(String deploymentId) {
        try {
            return String.valueOf(Id.valueOf(deploymentId));
        } catch (Exception e) {
            return deploymentId;
        }
    }
}
