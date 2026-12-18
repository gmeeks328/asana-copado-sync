/**
 * After-insert and after-update handler on Copado sprints and releases (AsanaPlanning). When a
 * single-select field mapping stands for the object, a new record is queued to get its Asana option
 * and a renamed record to rename it, provided the record's Copado project is mapped to an Asana
 * project. Like the user story trigger, the change is recorded in the Asana outbox in the same
 * transaction and sent right away when the user may send to Asana (AsanaSyncContext.canSendNow), or
 * else by the next poll. Never blocks a save; changes the sync itself makes are not queued.
 */
public without sharing class AsanaPlanningTriggerHandler {
    public static void afterSave(List<SObject> records, Map<Id, SObject> oldMap) {
        // The integration must never block someone saving a sprint or release.
        try {
            recordChanges(records, oldMap);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Asana sync could not queue sprint or release changes: ' + e.getMessage());
        }
    }

    private static void recordChanges(List<SObject> records, Map<Id, SObject> oldMap) {
        if (records == null || records.isEmpty() || AsanaSyncContext.suppressOutbound()) {
            return;
        }
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        String target = String.valueOf(records[0].getSObjectType()).toLowerCase();
        if (!cfg.syncEnabled || AsanaPlanning.mappingFor(cfg, target) == null) {
            return;
        }
        Map<Id, Set<String>> candidates = new Map<Id, Set<String>>();
        for (SObject record : records) {
            SObject old = oldMap == null ? null : oldMap.get(record.Id);
            if (old == null) {
                if (record.get('Asana_Option_Gid__c') == null) {
                    candidates.put(record.Id, new Set<String>{ AsanaPlanning.CREATE });
                }
            } else if (!String.valueOf(record.get('Name')).equals(String.valueOf(old.get('Name')))) {
                candidates.put(record.Id, new Set<String>{ 'Name' });
            }
        }
        if (candidates.isEmpty()) {
            return;
        }
        Map<Id, Set<String>> changes = new Map<Id, Set<String>>();
        for (SObject record : AsanaPlanning.load(target, candidates.keySet()).values()) {
            SObject project = record.getSObject('copado__Project__r');
            String projectName = project == null ? null : (String) project.get('Name');
            if (projectName != null && cfg.projectForCopado(projectName) != null) {
                changes.put(record.Id, candidates.get(record.Id));
            }
        }
        if (changes.isEmpty()) {
            return;
        }
        for (String error : AsanaOutbox.record(changes)) {
            System.debug(LoggingLevel.ERROR, 'Asana sync could not record a sprint or release change: ' + error);
        }
        if (AsanaSyncContext.canSendNow()) {
            AsanaOutbox.drainSoon();
        }
    }
}
