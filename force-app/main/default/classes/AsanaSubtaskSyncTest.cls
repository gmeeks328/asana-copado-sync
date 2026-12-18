@IsTest
private class AsanaSubtaskSyncTest {
    private static final String PARENT = AsanaTestFactory.TASK_GID;
    private static final String SUB = AsanaTestFactory.SUBTASK_GID;

    @TestSetup
    static void setup() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        AsanaTestFactory.insertStory(project.Id, PARENT, AsanaTestFactory.statusValues(4)[0]);
    }

    private static Id storyId() {
        return [SELECT Id FROM copado__User_Story__c WHERE Asana_Task_Gid__c = :PARENT].Id;
    }

    private static AsanaSubtaskSync.Result reconcile(List<Map<String, Object>> nodes) {
        AsanaTestFactory.config().syncSubtasks = true;
        return new AsanaSubtaskSync(AsanaSyncLogger.POLL)
            .reconcile(
                new Map<String, List<AsanaSubtaskSync.Subtask>>{ PARENT => AsanaSubtaskSync.fromList(asObjects(nodes)) }
            );
    }

    private static List<Object> asObjects(List<Map<String, Object>> nodes) {
        List<Object> result = new List<Object>();
        result.addAll(nodes);
        return result;
    }

    private static copado__User_Story_Task__c reload(Id taskId) {
        return [
            SELECT
                Name,
                copado__Subject__c,
                copado__Comments__c,
                copado__Status__c,
                Asana_Task_Gid__c,
                Asana_URL__c,
                Asana_Modified_At__c,
                Asana_Last_Synced__c
            FROM copado__User_Story_Task__c
            WHERE Id = :taskId
        ];
    }

    @IsTest
    static void aNewSubtaskCreatesACopadoTask() {
        AsanaSubtaskSync.Result result = reconcile(
            new List<Map<String, Object>>{ AsanaTestFactory.subtaskNode(SUB, 'Write tests', true) }
        );

        Assert.areEqual(1, result.created);
        copado__User_Story_Task__c task = [
            SELECT
                Name,
                copado__User_Story__c,
                copado__Subject__c,
                copado__Comments__c,
                copado__Status__c,
                Asana_URL__c,
                Asana_Modified_At__c
            FROM copado__User_Story_Task__c
            WHERE Asana_Task_Gid__c = :SUB
        ];
        Assert.areEqual(storyId(), task.copado__User_Story__c);
        Assert.areEqual('Write tests', task.copado__Subject__c);
        Assert.areEqual('Check the totals', task.copado__Comments__c);
        Assert.areEqual(AsanaSubtaskSync.COMPLETED, task.copado__Status__c);
        Assert.areEqual(AsanaTestFactory.SUBTASK_MODIFIED_AT, task.Asana_Modified_At__c);
        Assert.isTrue(task.Asana_URL__c.endsWith(SUB));
        AsanaSyncLogger.flush();
        Asana_Sync_Log__c log = [SELECT User_Story_Task__c, User_Story__c, Message__c FROM Asana_Sync_Log__c];
        Assert.isNotNull(log.User_Story_Task__c, 'the log row points at the Copado task');
        Assert.isNull(log.User_Story__c);
        Assert.isTrue(log.Message__c.startsWith('Created Copado task'), log.Message__c);
    }

    @IsTest
    static void reopeningKeepsAFinerStatusButUndoesCompleted() {
        copado__User_Story_Task__c inProgress = AsanaTestFactory.insertTask(storyId(), 'A', 'In Progress', SUB);
        copado__User_Story_Task__c completed = AsanaTestFactory.insertTask(
            storyId(),
            'B',
            AsanaSubtaskSync.COMPLETED,
            '6000000000000002'
        );

        AsanaSubtaskSync.Result result = reconcile(
            new List<Map<String, Object>>{
                AsanaTestFactory.subtaskNode(SUB, 'A', false),
                AsanaTestFactory.subtaskNode('6000000000000002', 'B renamed', false)
            }
        );

        Assert.areEqual(2, result.updated);
        Assert.areEqual('In Progress', reload(inProgress.Id).copado__Status__c);
        copado__User_Story_Task__c reopened = reload(completed.Id);
        Assert.areEqual(AsanaSubtaskSync.NOT_STARTED, reopened.copado__Status__c);
        Assert.areEqual('B renamed', reopened.copado__Subject__c);
    }

    @IsTest
    static void anUnchangedSubtaskIsSkippedAndCopadoChangesWaitingToBeSentAreKept() {
        copado__User_Story_Task__c same = AsanaTestFactory.insertTask(storyId(), 'A', 'In Progress', SUB);
        same.Asana_Modified_At__c = AsanaTestFactory.SUBTASK_MODIFIED_AT;
        same.copado__Comments__c = 'Check the totals';
        copado__User_Story_Task__c waiting = AsanaTestFactory.insertTask(
            storyId(),
            'Copado subject',
            'In Progress',
            '6000000000000002'
        );
        AsanaSyncContext.inboundInProgress = true;
        update same;
        AsanaSyncContext.inboundInProgress = false;
        AsanaOutbox.record(new Map<Id, Set<String>>{ waiting.Id => new Set<String>{ AsanaSubtaskSync.SUBJECT } });

        AsanaSubtaskSync.Result result = reconcile(
            new List<Map<String, Object>>{
                AsanaTestFactory.subtaskNode(SUB, 'A', false),
                AsanaTestFactory.subtaskNode('6000000000000002', 'Asana subject', true)
            }
        );

        Assert.areEqual(1, result.skipped);
        Assert.isTrue(result.outbound.isEmpty(), String.valueOf(result.outbound));
        copado__User_Story_Task__c kept = reload(waiting.Id);
        Assert.areEqual('Copado subject', kept.copado__Subject__c, 'Copado\'s edit is on its way to Asana');
        Assert.areEqual(AsanaSubtaskSync.COMPLETED, kept.copado__Status__c);
    }

    @IsTest
    static void copadoValuesThatNeverReachedAsanaAreQueued() {
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(
            storyId(),
            'Newer',
            AsanaSubtaskSync.COMPLETED,
            SUB
        );
        task.Asana_Modified_At__c = AsanaTestFactory.SUBTASK_MODIFIED_AT;
        task.copado__Comments__c = 'Check the totals';
        AsanaSyncContext.inboundInProgress = true;
        update task;
        AsanaSyncContext.inboundInProgress = false;

        AsanaSubtaskSync.Result result = reconcile(
            new List<Map<String, Object>>{ AsanaTestFactory.subtaskNode(SUB, 'Older', false) }
        );

        Assert.areEqual(
            new Set<String>{ AsanaSubtaskSync.SUBJECT, AsanaSubtaskSync.STATUS },
            result.outbound.get(task.Id)
        );
        Assert.areEqual('Newer', reload(task.Id).copado__Subject__c);
    }

    @IsTest
    static void aSubtaskGoneFromAsanaUnlinksItsTaskAndKeepsIt() {
        copado__User_Story_Task__c task = AsanaTestFactory.insertTask(
            storyId(),
            'Deleted in Asana',
            'In Progress',
            SUB
        );

        AsanaSubtaskSync.Result result = reconcile(new List<Map<String, Object>>());

        Assert.areEqual(1, result.unlinked);
        Assert.isTrue(result.outbound.isEmpty(), 'an unlinked task is never re-created in Asana');
        copado__User_Story_Task__c kept = reload(task.Id);
        Assert.isNull(kept.Asana_Task_Gid__c);
        Assert.isNull(kept.Asana_URL__c);
        Assert.isNotNull(kept.Asana_Last_Synced__c);
        Assert.areEqual('Deleted in Asana', kept.copado__Subject__c);
        AsanaSyncLogger.flush();
        String message = [SELECT Message__c FROM Asana_Sync_Log__c].Message__c;
        Assert.isTrue(message.contains('kept and unlinked'), message);

        // The next read does not touch it again.
        Assert.areEqual(0, reconcile(new List<Map<String, Object>>()).unlinked);
    }

    @IsTest
    static void aNeverLinkedTaskIsMatchedBySubjectOrQueuedForCreation() {
        copado__User_Story_Task__c match = AsanaTestFactory.insertTask(storyId(), 'Write tests', 'In Progress', null);
        copado__User_Story_Task__c other = AsanaTestFactory.insertTask(storyId(), 'Only in Copado', null, null);

        AsanaSubtaskSync.Result result = reconcile(
            new List<Map<String, Object>>{ AsanaTestFactory.subtaskNode(SUB, 'Write tests', false) }
        );

        Assert.areEqual(0, result.created, 'no duplicate of a task that exists on both sides');
        Assert.areEqual(SUB, reload(match.Id).Asana_Task_Gid__c);
        Assert.areEqual('In Progress', reload(match.Id).copado__Status__c);
        Assert.areEqual(new Set<String>{ AsanaSubtaskSync.CREATE }, result.outbound.get(other.Id));
        Assert.isFalse(result.outbound.containsKey(match.Id));
    }

    @IsTest
    static void parentsThatAreNotLinkedStoriesAreIgnored() {
        AsanaTestFactory.config().syncSubtasks = true;
        AsanaSubtaskSync.Result result = new AsanaSubtaskSync(AsanaSyncLogger.POLL)
            .reconcile(
                new Map<String, List<AsanaSubtaskSync.Subtask>>{
                    '4000000000000999' => AsanaSubtaskSync.fromList(
                        new List<Object>{ AsanaTestFactory.subtaskNode(SUB, 'Stray', false) }
                    )
                }
            );
        Assert.areEqual(0, result.created);
        Assert.areEqual(0, [SELECT COUNT() FROM copado__User_Story_Task__c]);
        Assert.areEqual(0, new AsanaSubtaskSync(AsanaSyncLogger.POLL).reconcile(null).created);
    }

    @IsTest
    static void readsEveryPageOfSubtasks() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply(
                    'GET',
                    'offset=next',
                    200,
                    AsanaTestFactory.page(
                        new List<Object>{ AsanaTestFactory.subtaskNode('6000000000000002', 'Two', false) },
                        null
                    )
                )
                .reply(
                    'GET',
                    '^/tasks/' + PARENT + '/subtasks\\?',
                    200,
                    AsanaTestFactory.page(new List<Object>{ AsanaTestFactory.subtaskNode(SUB, 'One', false) }, 'next')
                )
        );
        Test.startTest();
        List<AsanaSubtaskSync.Subtask> subtasks = AsanaSubtaskSync.read(new AsanaClient(), PARENT);
        Test.stopTest();
        Assert.areEqual(2, subtasks.size());
        Assert.areEqual('Two', subtasks[1].name);
    }

    @IsTest
    static void statusRules() {
        Assert.areEqual(AsanaSubtaskSync.COMPLETED, AsanaSubtaskSync.statusFor(true, 'Deferred'));
        Assert.areEqual('Deferred', AsanaSubtaskSync.statusFor(false, 'Deferred'));
        Assert.areEqual(AsanaSubtaskSync.NOT_STARTED, AsanaSubtaskSync.statusFor(false, null));
        Assert.isTrue(AsanaSubtaskSync.completedFor(AsanaSubtaskSync.COMPLETED));
        Assert.isFalse(AsanaSubtaskSync.completedFor('Waiting on someone else'));
        Assert.areEqual(
            'Fallback',
            AsanaSubtaskSync.asanaName(new copado__User_Story_Task__c(copado__Subject__c = 'Fallback'))
        );
    }
}
