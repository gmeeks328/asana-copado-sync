/**
 * Transaction-scoped flags that stop the sync from echoing its own writes back, and the rule for
 * when a Copado change is sent right away instead of at the next poll.
 */
public without sharing class AsanaSyncContext {
    /** Custom permission that lets a user's own session send their changes to Asana. */
    public static final String SEND_PERMISSION = 'Asana_Send';

    /** True while inbound sync is writing user stories (changes came from Asana). */
    public static Boolean inboundInProgress = false;
    /** True while outbound sync is stamping user stories after sending them to Asana. */
    public static Boolean outboundInProgress = false;

    @TestVisible
    private static Boolean canSendOverride;

    /** Whether a user story change in this transaction should NOT be sent to Asana at all. */
    public static Boolean suppressOutbound() {
        return inboundInProgress || outboundInProgress || !AsanaSyncConfig.get().syncEnabled;
    }

    /**
     * Whether this transaction may start the outbound queueable now. It needs the running user to
     * hold the Asana_Send permission (which comes with the credential access callouts need) and a
     * free queueable slot: Copado's own async jobs change story statuses, and an enqueue over the
     * limit cannot be caught. Otherwise the change waits in the outbox for the next poll.
     */
    public static Boolean canSendNow() {
        if (canSendOverride != null) {
            return canSendOverride;
        }
        return FeatureManagement.checkPermission(SEND_PERMISSION) &&
            Limits.getQueueableJobs() < Limits.getLimitQueueableJobs();
    }
}
