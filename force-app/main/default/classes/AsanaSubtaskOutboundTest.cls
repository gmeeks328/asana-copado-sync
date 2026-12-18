@IsTest
private class AsanaSubtaskOutboundTest {
    private static final String PARENT = AsanaTestFactory.TASK_GID;
    private static final String SUB = AsanaTestFactory.SUBTASK_GID;

    @TestSetup
    static void setup() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        AsanaTestFactory.insertStory(project.Id, PARENT, AsanaTestFactory.statusValues(4)[0]);
    }

    private static AsanaSyncConfig subtasksOn() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.syncSubtasks = true;
        AsanaSyncContext.canSendOverride = false;
        return cfg;
    }

    private static Id storyId() {
        return [SELECT Id FROM copado__User_Story__c WHERE Asana_Task_Gid__c = :PARENT].Id;
    }

    private static List<Asana_Outbox__c> outbox() {
        return [
            SELECT Record_Key__c, User_Story__c, User_Story_Task__c, Changed_Fields__c, Status__c
            FROM Asana_Outbox__c
        ];
    }

    private static void drain(AsanaTestFactory.AsanaMock mock) {
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        new AsanaOutboundQueueable().execute(null);
        Test.stopTest();
    }

    // ---- trigger -> outbox ----

    @IsTest
    static void aNewTaskOnALinkedStoryIsQueuedForCreation() {
        subtasksOn();
        copado__User_Story_Task__c task = new copado__User_Story_Task__c(
            copado__User_Story__c = storyId(),
            copado__Subject__c = 'Write tests'
        );
        insert task;

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(task.Id, row.User_Story_Task__c);
        Assert.isNull(row.User_Story__c);
        Assert.areEqual(AsanaSubtaskSync.CREATE, row.Changed_Fields__c);
        Assert.isFalse(AsanaOutbox.drainRequested, 'without Asana_Send the next poll sends it');
    }

    @IsTest
    static void tasksOfUnlinkedStoriesAndWhileSubtaskSyncIsOffAreNotQueued() {
        AsanaTestFactory.config(); // subtasks off
        insert new copado__User_Story_Task__c(copado__Subject__c = 'Off', copado__User_Story__c = storyId());
        subtasksOn();
        copado__User_Story__c unlinked = AsanaTestFactory.insertStory(
            [SELECT Id FROM copado__Project__c].Id,
            null,
            AsanaTestFactory.statusValues(1)[0]
        );
        insert new copado__User_Story_Task__c(
            copado__Subject__c = 'Unlinked story',
            copado__User_Story__c = unlinked.Id
        );

        Assert.areEqual(0, outbox().size());
    }

    @IsTest
    static void editsToALinkedTaskAreQueuedAndSentRightAwayWhenTheUserMay() {
        subtasksOn();
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(storyId(), 'Write tests', 'In Progress', SUB);
        AsanaSyncContext.canSendOverride = true;

        task.copado__Status__c = AsanaSubtaskSync.COMPLETED;
        task.copado__Hours_Remaining__c = 2; // not synced
        update task;

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(new Set<String>{ AsanaSubtaskSync.STATUS }, AsanaOutbox.fields(row));
        Assert.isTrue(AsanaOutbox.drainRequested);
    }

    @IsTest
    static void adoptingAStoryQueuesItsNeverLinkedTasks() {
        AsanaSyncConfig cfg = subtasksOn();
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            [SELECT Id FROM copado__Project__c].Id,
            null,
            AsanaTestFactory.statusValues(1)[0]
        );
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(story.Id, 'Before the link', null, null);
        Map<String, Object> node = AsanaTestFactory.taskNode('4000000000000077', AsanaTestFactory.SECTION_TODO, false);
        node.put('custom_fields', new List<Object>{ AsanaTestFactory.storyField(story.Name) });

        AsanaTaskSync.Result result = new AsanaTaskSync(AsanaSyncLogger.POLL)
            .apply(new List<AsanaTask>{ AsanaTask.fromNode(node) }, AsanaTestFactory.PROJECT_GID);

        Assert.areEqual(1, result.adopted);
        Assert.areEqual(new Set<String>{ AsanaSubtaskSync.CREATE }, result.outbound.get(task.Id));
    }

    // ---- outbox -> Asana ----

    @IsTest
    static void createsTheSubtaskUnderTheStorysTaskAndLinksIt() {
        subtasksOn();
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(
            storyId(),
            'Write tests',
            AsanaSubtaskSync.COMPLETED,
            null
        );
        task.copado__Comments__c = 'Unit and E2E';
        AsanaSyncContext.inboundInProgress = true;
        update task;
        AsanaSyncContext.inboundInProgress = false;
        AsanaOutbox.record(new Map<Id, Set<String>>{ task.Id => new Set<String>{ AsanaSubtaskSync.CREATE } });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'POST',
                '^/tasks/' + PARENT + '/subtasks',
                201,
                AsanaTestFactory.data(
                    new Map<String, Object>{
                        'gid' => SUB,
                        'modified_at' => AsanaTestFactory.SUBTASK_MODIFIED_AT,
                        'permalink_url' => 'https://app.asana.com/0/0/' + SUB
                    }
                )
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('POST', '/subtasks')[0]);
        Assert.areEqual('Write tests', body.get('name'));
        Assert.areEqual('Unit and E2E', body.get('notes'));
        Assert.areEqual(true, body.get('completed'));
        copado__User_Story_Task__c linked = [
            SELECT Asana_Task_Gid__c, Asana_URL__c, Asana_Modified_At__c, Asana_Last_Synced__c
            FROM copado__User_Story_Task__c
            WHERE Id = :task.Id
        ];
        Assert.areEqual(SUB, linked.Asana_Task_Gid__c);
        Assert.areEqual(AsanaTestFactory.SUBTASK_MODIFIED_AT, linked.Asana_Modified_At__c);
        Assert.isNotNull(linked.Asana_Last_Synced__c);
        Assert.areEqual(0, outbox().size(), 'nothing echoes back from the sync\'s own write');
        Asana_Sync_Log__c log = [SELECT User_Story_Task__c, Message__c FROM Asana_Sync_Log__c];
        Assert.areEqual(task.Id, log.User_Story_Task__c);
        Assert.isTrue(log.Message__c.startsWith('Created Asana subtask'), log.Message__c);
    }

    @IsTest
    static void sendsOnlyTheChangedFieldsToALinkedSubtask() {
        subtasksOn();
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(storyId(), 'Renamed', 'Deferred', SUB);
        AsanaOutbox.record(
            new Map<Id, Set<String>>{ task.Id => new Set<String>{ AsanaSubtaskSync.SUBJECT, AsanaSubtaskSync.STATUS } }
        );
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + SUB)[0]);
        Assert.areEqual('Renamed', body.get('name'));
        Assert.areEqual(false, body.get('completed'), 'only Completed completes the subtask');
        Assert.isFalse(body.containsKey('notes'));
        Assert.areEqual(0, outbox().size());
    }

    @IsTest
    static void aDeletedSubtaskIsParkedAsFailed() {
        subtasksOn();
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(storyId(), 'Gone', 'In Progress', SUB);
        AsanaOutbox.record(new Map<Id, Set<String>>{ task.Id => new Set<String>{ AsanaSubtaskSync.SUBJECT } });

        drain(new AsanaTestFactory.AsanaMock().reply('PUT', '^/tasks/', 404, AsanaTestFactory.error('Unknown object')));

        Assert.areEqual(AsanaOutbox.FAILED, outbox()[0].Status__c);
        String message = [SELECT Message__c FROM Asana_Sync_Log__c].Message__c;
        Assert.isTrue(message.startsWith('Could not update the Asana subtask: it was deleted'), message);
    }

    @IsTest
    static void rowsAreClearedWhenSubtaskSyncIsOff() {
        subtasksOn();
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(storyId(), 'Off', 'In Progress', SUB);
        AsanaOutbox.record(new Map<Id, Set<String>>{ task.Id => new Set<String>{ AsanaSubtaskSync.SUBJECT } });
        AsanaTestFactory.config(); // subtasks off
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Assert.isTrue(mock.requests.isEmpty());
        Assert.areEqual(0, outbox().size());
    }
}
