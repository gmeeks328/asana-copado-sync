@IsTest
private class AsanaLinksControllerTest {
    private static final String PERMALINK = 'https://app.asana.com/1/9000000000000001/task/';

    @IsTest
    static void linksTheTaskAndItsSubtasksInAsanaOrder() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            project.Id,
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.statusValues(1)[0]
        );
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = story.Id, Asana_URL__c = PERMALINK + AsanaTestFactory.TASK_GID);
        AsanaSyncContext.inboundInProgress = false;
        copado__User_Story_Task__c first = AsanaTestFactory.insertTask(
            story.Id,
            'Write unit tests',
            AsanaSubtaskSync.COMPLETED,
            '6000000000000011'
        );
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story_Task__c(Id = first.Id, Asana_URL__c = PERMALINK + '6000000000000011');
        AsanaSyncContext.inboundInProgress = false;
        AsanaTestFactory.insertTask(story.Id, 'Update docs', AsanaSubtaskSync.NOT_STARTED, '6000000000000012');
        AsanaTestFactory.insertTask(story.Id, 'Copado only', AsanaSubtaskSync.NOT_STARTED, null);
        // Synced first, created in Asana first: listed first despite being the newest Copado task.
        AsanaTestFactory.insertTask(story.Id, 'Plan the work', AsanaSubtaskSync.NOT_STARTED, '600000000000001');

        AsanaLinksController.Links links = AsanaLinksController.getLinks(story.Id);

        Assert.isTrue(links.linked);
        Assert.areEqual(PERMALINK + AsanaTestFactory.TASK_GID, links.taskUrl);
        Assert.areEqual('Checkout flow', links.taskLabel);
        Assert.isFalse(links.intakeRequested);
        Assert.areEqual(3, links.subtasks.size());
        Assert.areEqual('Plan the work', links.subtasks[0].name, 'Shorter gid: older in Asana.');
        Assert.areEqual('Write unit tests', links.subtasks[1].name);
        Assert.areEqual(PERMALINK + '6000000000000011', links.subtasks[1].url);
        Assert.isTrue(links.subtasks[1].completed);
        Assert.areEqual(first.Id, links.subtasks[1].id);
        Assert.areEqual('Update docs', links.subtasks[2].name);
        Assert.areEqual(
            AsanaLinksController.TASK_URL_PREFIX + '6000000000000012',
            links.subtasks[2].url,
            'No permalink stored: built from the gid.'
        );
        Assert.isFalse(links.subtasks[2].completed);
        Assert.areEqual(1, links.unlinkedCount);
    }

    @IsTest
    static void saysWhenTheStoryIsNotLinkedOrRequested() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            project.Id,
            null,
            AsanaTestFactory.statusValues(1)[0]
        );

        AsanaLinksController.Links links = AsanaLinksController.getLinks(story.Id);
        Assert.isFalse(links.linked);
        Assert.isNull(links.taskUrl);
        Assert.isFalse(links.intakeRequested);
        Assert.isTrue(links.subtasks.isEmpty());

        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = story.Id, Asana_Intake__c = AsanaStoryTraceController.INTAKE_REQUESTED);
        AsanaSyncContext.inboundInProgress = false;
        Assert.isTrue(AsanaLinksController.getLinks(story.Id).intakeRequested);
    }

    @IsTest
    static void refusesAStoryItCannotRead() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            project.Id,
            null,
            AsanaTestFactory.statusValues(1)[0]
        );
        delete story;
        try {
            AsanaLinksController.getLinks(story.Id);
            Assert.fail('read a deleted story');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('could not be read'), e.getMessage());
        }
    }
}
