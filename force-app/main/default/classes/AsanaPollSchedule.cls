/**
 * Scheduled entry point for AsanaPollJob. Kept separate so the job class can be changed and
 * redeployed while this one stays scheduled.
 */
public without sharing class AsanaPollSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        // Resolved by name, not referenced directly: a scheduled class locks the classes it
        // depends on, and this keeps AsanaPollJob deployable while polling is scheduled. The
        // namespace comes from this class's own name, so it works in a namespaced package too.
        String self = AsanaPollSchedule.class.getName();
        String namespace = self.contains('.') ? self.substringBefore('.') : '';
        System.enqueueJob((Queueable) Type.forName(namespace, 'AsanaPollJob').newInstance());
    }
}
