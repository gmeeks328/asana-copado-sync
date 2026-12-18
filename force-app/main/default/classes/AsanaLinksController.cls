/**
 * The "Asana Links" card on the user story record page: the story's Asana task, and every one of
 * its Copado User Story Tasks, each with a link to its Copado record and, when it is linked, to its
 * Asana subtask. Read from the links the sync stores on the records, so it makes no call to Asana.
 * Runs as the user: a user sees only stories and tasks they may read.
 */
public with sharing class AsanaLinksController {
    /** Used when a link was stored without Asana's permalink: Asana redirects it to the task. */
    @TestVisible
    private static final String TASK_URL_PREFIX = 'https://app.asana.com/0/0/';

    @AuraEnabled
    public static Links getLinks(Id recordId) {
        List<copado__User_Story__c> stories = [
            SELECT Name, copado__User_Story_Title__c, Asana_Task_Gid__c, Asana_URL__c, Asana_Intake__c
            FROM copado__User_Story__c
            WHERE Id = :recordId
            WITH USER_MODE
            LIMIT 1
        ];
        if (stories.isEmpty()) {
            AuraHandledException e = new AuraHandledException('That user story could not be read.');
            e.setMessage('That user story could not be read.');
            throw e;
        }
        copado__User_Story__c story = stories[0];
        Links links = new Links();
        links.linked = String.isNotBlank(story.Asana_Task_Gid__c);
        links.taskUrl = urlFor(story.Asana_URL__c, story.Asana_Task_Gid__c);
        links.taskLabel = String.isNotBlank(story.copado__User_Story_Title__c)
            ? story.copado__User_Story_Title__c
            : story.Name;
        links.intakeRequested = story.Asana_Intake__c == AsanaStoryTraceController.INTAKE_REQUESTED;
        links.canCreateTasks =
            Schema.SObjectType.copado__User_Story_Task__c.isCreateable() &&
            Schema.SObjectType.copado__User_Story_Task__c.fields.copado__User_Story__c.isCreateable();

        // Oldest first, as the related list shows them. (Asana gids don't follow creation order,
        // and the subtasks' order in Asana isn't stored, so neither can order the list.)
        for (copado__User_Story_Task__c record : [
            SELECT Id, Name, copado__Subject__c, copado__Status__c, Asana_Task_Gid__c, Asana_URL__c
            FROM copado__User_Story_Task__c
            WHERE copado__User_Story__c = :recordId
            WITH USER_MODE
            ORDER BY CreatedDate, Name, Id
        ]) {
            CopadoTask task = new CopadoTask();
            task.id = record.Id;
            task.name = String.isNotBlank(record.copado__Subject__c) ? record.copado__Subject__c : record.Name;
            task.status = record.copado__Status__c;
            task.completed = record.copado__Status__c == AsanaSubtaskSync.COMPLETED;
            task.linked = String.isNotBlank(record.Asana_Task_Gid__c);
            task.asanaUrl = urlFor(record.Asana_URL__c, record.Asana_Task_Gid__c);
            links.tasks.add(task);
        }
        return links;
    }

    private static String urlFor(String permalink, String gid) {
        if (String.isNotBlank(permalink)) {
            return permalink;
        }
        return String.isBlank(gid) ? null : TASK_URL_PREFIX + gid;
    }

    public class Links {
        @AuraEnabled
        public Boolean linked = false;
        @AuraEnabled
        public String taskUrl;
        @AuraEnabled
        public String taskLabel;
        @AuraEnabled
        public Boolean intakeRequested = false;
        @AuraEnabled
        public Boolean canCreateTasks = false;
        /** Every User Story Task of the story, oldest first. */
        @AuraEnabled
        public List<CopadoTask> tasks = new List<CopadoTask>();
    }

    public class CopadoTask {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Boolean completed = false;
        @AuraEnabled
        public Boolean linked = false;
        /** The Asana subtask, or null for a task that is not in Asana. */
        @AuraEnabled
        public String asanaUrl;
    }
}
