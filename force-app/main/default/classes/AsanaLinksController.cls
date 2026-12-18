/**
 * Quick links for the "Asana Links" card on the user story record page: the story's Asana task
 * and each of its Asana subtasks (the story's Copado tasks that are linked). Read from the links
 * the sync stores on the records, so it makes no call to Asana. Runs as the user: a user sees
 * only stories and tasks they may read.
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

        // In Asana's order of creation: gids grow over time. (Copado creates the tasks in whatever
        // order a sync meets them.)
        Map<String, Subtask> byKey = new Map<String, Subtask>();
        for (copado__User_Story_Task__c task : [
            SELECT Id, Name, copado__Subject__c, copado__Status__c, Asana_Task_Gid__c, Asana_URL__c
            FROM copado__User_Story_Task__c
            WHERE copado__User_Story__c = :recordId
            WITH USER_MODE
            ORDER BY CreatedDate, Name
        ]) {
            if (String.isBlank(task.Asana_Task_Gid__c)) {
                links.unlinkedCount++;
                continue;
            }
            Subtask subtask = new Subtask();
            subtask.id = task.Id;
            subtask.name = String.isNotBlank(task.copado__Subject__c) ? task.copado__Subject__c : task.Name;
            subtask.url = urlFor(task.Asana_URL__c, task.Asana_Task_Gid__c);
            subtask.completed = task.copado__Status__c == AsanaSubtaskSync.COMPLETED;
            byKey.put(task.Asana_Task_Gid__c.leftPad(24, '0') + '|' + task.Id, subtask);
        }
        List<String> keys = new List<String>(byKey.keySet());
        keys.sort();
        for (String key : keys) {
            links.subtasks.add(byKey.get(key));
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
        public List<Subtask> subtasks = new List<Subtask>();
        @AuraEnabled
        public Integer unlinkedCount = 0;
    }

    public class Subtask {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String url;
        @AuraEnabled
        public Boolean completed = false;
    }
}
