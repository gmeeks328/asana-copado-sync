/**
 * Scheduled entry point for AsanaNightlyCheck, resolved by name for the same reason as
 * AsanaPollSchedule.
 */
public without sharing class AsanaNightlyCheckSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        String self = AsanaNightlyCheckSchedule.class.getName();
        String namespace = self.contains('.') ? self.substringBefore('.') : '';
        System.enqueueJob((Queueable) Type.forName(namespace, 'AsanaNightlyCheck').newInstance());
    }
}
