trigger AsanaUserStoryTrigger on copado__User_Story__c(after update) {
    AsanaUserStoryTriggerHandler.afterUpdate(Trigger.new, Trigger.oldMap);
}
