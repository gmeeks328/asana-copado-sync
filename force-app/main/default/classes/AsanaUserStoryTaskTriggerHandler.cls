/**
 * After-insert and after-update handler on copado__User_Story_Task__c, for subtask sync
 * (Sync_Subtasks__c). A new task on a story linked to Asana is queued to be created as a subtask
 * of the story's Asana task; a person's change to the subject, comments or status of a linked task
 * is queued to be sent to its subtask. Like the user story trigger, the change is recorded in the
 * Asana outbox in the same transaction and sent right away when the user may send to Asana
 * (AsanaSyncContext.canSendNow), or else by the next poll. Never blocks a save.
 */
public without sharing class AsanaUserStoryTaskTriggerHandler {
    public static void afterSave(List<copado__User_Story_Task__c> tasks, Map<Id, copado__User_Story_Task__c> oldMap) {
        // The integration must never block someone saving a user story task.
        try {
            recordChanges(tasks, oldMap);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Asana subtask sync could not queue changes: ' + e.getMessage());
        }
    }

    private static void recordChanges(
        List<copado__User_Story_Task__c> tasks,
        Map<Id, copado__User_Story_Task__c> oldMap
    ) {
        if (AsanaSyncContext.suppressOutbound() || !AsanaSyncConfig.get().syncSubtasks) {
            return;
        }
        Map<Id, Set<String>> changes = new Map<Id, Set<String>>();
        Set<Id> newTaskStoryIds = new Set<Id>();
        for (copado__User_Story_Task__c task : tasks) {
            copado__User_Story_Task__c old = oldMap == null ? null : oldMap.get(task.Id);
            if (old == null) {
                if (task.Asana_Task_Gid__c == null && task.copado__User_Story__c != null) {
                    newTaskStoryIds.add(task.copado__User_Story__c);
                }
                continue;
            }
            if (String.isBlank(task.Asana_Task_Gid__c)) {
                continue;
            }
            Set<String> changed = new Set<String>();
            for (String field : AsanaSubtaskSync.SYNCED_FIELDS) {
                if (!sameValue(task.get(field), old.get(field))) {
                    changed.add(field);
                }
            }
            if (!changed.isEmpty()) {
                changes.put(task.Id, changed);
            }
        }
        if (!newTaskStoryIds.isEmpty()) {
            Map<Id, copado__User_Story__c> linked = new Map<Id, copado__User_Story__c>(
                [SELECT Id FROM copado__User_Story__c WHERE Id IN :newTaskStoryIds AND Asana_Task_Gid__c != NULL]
            );
            for (copado__User_Story_Task__c task : tasks) {
                if (
                    oldMap == null &&
                    task.Asana_Task_Gid__c == null &&
                    linked.containsKey(task.copado__User_Story__c)
                ) {
                    changes.put(task.Id, new Set<String>{ AsanaSubtaskSync.CREATE });
                }
            }
        }
        if (changes.isEmpty()) {
            return;
        }
        for (String error : AsanaOutbox.record(changes)) {
            System.debug(LoggingLevel.ERROR, 'Asana subtask sync could not record a change: ' + error);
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
