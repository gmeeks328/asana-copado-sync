/**
 * After-update handler on copado__User_Story__c. When a person (not the sync) changes a field that
 * maps to Asana on a linked story, records the change in the Asana outbox in the same transaction,
 * so it is sent even if Asana is unavailable right now. If the user may send to Asana themselves
 * (AsanaSyncContext.canSendNow), the outbox drain starts right away; otherwise the next poll sends
 * it. Nothing per-org is needed: no integration user, no platform event subscriber.
 */
public without sharing class AsanaUserStoryTriggerHandler {
    public static void afterUpdate(List<copado__User_Story__c> stories, Map<Id, copado__User_Story__c> oldMap) {
        // The integration must never block someone saving a user story.
        try {
            recordChanges(stories, oldMap);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Asana outbound sync could not queue changes: ' + e.getMessage());
        }
    }

    private static void recordChanges(List<copado__User_Story__c> stories, Map<Id, copado__User_Story__c> oldMap) {
        if (AsanaSyncContext.suppressOutbound()) {
            return;
        }
        List<String> outboundFields = AsanaSyncConfig.get().outboundCopadoFields();
        if (outboundFields.isEmpty()) {
            return;
        }
        Map<Id, Set<String>> changes = new Map<Id, Set<String>>();
        for (copado__User_Story__c story : stories) {
            if (String.isBlank(story.Asana_Task_Gid__c)) {
                continue;
            }
            copado__User_Story__c old = oldMap.get(story.Id);
            Set<String> changed = new Set<String>();
            for (String field : outboundFields) {
                if (!sameValue(story.get(field), old.get(field))) {
                    changed.add(field);
                }
            }
            if (!changed.isEmpty()) {
                changes.put(story.Id, changed);
            }
        }
        if (changes.isEmpty()) {
            return;
        }
        for (String error : AsanaOutbox.record(changes)) {
            System.debug(LoggingLevel.ERROR, 'Asana outbound sync could not record a change: ' + error);
        }
        if (AsanaSyncContext.canSendNow()) {
            AsanaOutbox.drainSoon();
        }
    }

    /** Strings compare exactly, so a change of case is sent too. */
    private static Boolean sameValue(Object a, Object b) {
        if (a instanceof String && b instanceof String) {
            return ((String) a).equals((String) b);
        }
        return a == b;
    }
}
