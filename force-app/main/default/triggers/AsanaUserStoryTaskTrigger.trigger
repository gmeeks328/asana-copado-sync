trigger AsanaUserStoryTaskTrigger on copado__User_Story_Task__c(after insert, after update) {
    AsanaUserStoryTaskTriggerHandler.afterSave(Trigger.new, Trigger.oldMap);
}
