@IsTest
private class AsanaLinksControllerTest {
    private static final String PERMALINK = 'https://app.asana.com/1/9000000000000001/task/';

    /**
     * The card reads in user mode, so the running user needs field access to the package's fields,
     * as a real user would through a permission set. Asana Viewer is the read-only one. (A clean
     * org, such as the package build org, grants no access to them otherwise.)
     */
    private static User viewer() {
        User me = new User(Id = UserInfo.getUserId());
        System.runAs(me) {
            AsanaSetup.assignPermissionSet('Asana_Viewer', new List<Id>{ me.Id });
        }
        return me;
    }

    @IsTest
    static void linksTheTaskAndEveryUserStoryTaskOldestFirst() {
        System.runAs(viewer()) {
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
            // A smaller gid than the others: the list still follows the order the tasks were created.
            AsanaTestFactory.insertTask(story.Id, 'Plan the work', AsanaSubtaskSync.NOT_STARTED, '600000000000001');

            AsanaLinksController.Links links = AsanaLinksController.getLinks(story.Id);

            Assert.isTrue(links.linked);
            Assert.areEqual(PERMALINK + AsanaTestFactory.TASK_GID, links.taskUrl);
            Assert.areEqual('Checkout flow', links.taskLabel);
            Assert.isFalse(links.intakeRequested);
            Assert.areEqual(
                Schema.SObjectType.copado__User_Story_Task__c.isCreateable() &&
                Schema.SObjectType.copado__User_Story_Task__c.fields.copado__User_Story__c.isCreateable(),
                links.canCreateTasks,
                'New task shows only for users who may create User Story Tasks.'
            );
            Assert.areEqual(4, links.tasks.size());

            Assert.areEqual('Write unit tests', links.tasks[0].name);
            Assert.areEqual(first.Id, links.tasks[0].id);
            Assert.areEqual(PERMALINK + '6000000000000011', links.tasks[0].asanaUrl);
            Assert.isTrue(links.tasks[0].completed);
            Assert.isTrue(links.tasks[0].linked);
            Assert.areEqual(AsanaSubtaskSync.COMPLETED, links.tasks[0].status);

            Assert.areEqual('Update docs', links.tasks[1].name);
            Assert.areEqual(
                AsanaLinksController.TASK_URL_PREFIX + '6000000000000012',
                links.tasks[1].asanaUrl,
                'No permalink stored: built from the gid.'
            );
            Assert.isFalse(links.tasks[1].completed);
            Assert.areEqual(AsanaSubtaskSync.NOT_STARTED, links.tasks[1].status);

            Assert.areEqual('Copado only', links.tasks[2].name);
            Assert.isFalse(links.tasks[2].linked);
            Assert.isNull(links.tasks[2].asanaUrl);

            Assert.areEqual('Plan the work', links.tasks[3].name, 'Created last: listed last, whatever its gid.');
            Assert.isTrue(links.tasks[3].linked);
        }
    }

    @IsTest
    static void saysWhenTheStoryIsNotLinkedOrRequested() {
        System.runAs(viewer()) {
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
            Assert.isTrue(links.tasks.isEmpty());

            AsanaTestFactory.insertTask(story.Id, 'Checklist', AsanaSubtaskSync.NOT_STARTED, null);
            links = AsanaLinksController.getLinks(story.Id);
            Assert.areEqual(1, links.tasks.size(), 'Copado tasks are listed without an Asana task too.');
            Assert.isFalse(links.tasks[0].linked);

            AsanaSyncContext.inboundInProgress = true;
            update new copado__User_Story__c(
                Id = story.Id,
                Asana_Intake__c = AsanaStoryTraceController.INTAKE_REQUESTED
            );
            AsanaSyncContext.inboundInProgress = false;
            Assert.isTrue(AsanaLinksController.getLinks(story.Id).intakeRequested);
        }
    }

    @IsTest
    static void refusesAStoryItCannotRead() {
        System.runAs(viewer()) {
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
}
