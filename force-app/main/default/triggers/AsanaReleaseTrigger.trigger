trigger AsanaReleaseTrigger on copado__Release__c(after insert, after update) {
    AsanaPlanningTriggerHandler.afterSave(Trigger.new, Trigger.oldMap);
}
