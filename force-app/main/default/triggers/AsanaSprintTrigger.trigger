trigger AsanaSprintTrigger on copado__Sprint__c(after insert, after update) {
    AsanaPlanningTriggerHandler.afterSave(Trigger.new, Trigger.oldMap);
}
