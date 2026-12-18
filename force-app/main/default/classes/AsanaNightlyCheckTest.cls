@IsTest
private class AsanaNightlyCheckTest {
    private static final String TODO = AsanaTestFactory.SECTION_TODO;
    private static final String TASKS_OF_PROJECT = '^/tasks\\?project=' + AsanaTestFactory.PROJECT_GID + '&';

    @TestSetup
    static void setup() {
        AsanaTestFactory.insertProject();
    }

    @IsTest
    static void repairsDriftReportsMissingTasksAndPurgesOldLogs() {
        AsanaTestFactory.config();
        String status = AsanaTestFactory.statusValues(4)[0];
        Id projectId = [SELECT Id FROM copado__Project__c].Id;
        copado__User_Story__c ahead = AsanaTestFactory.insertStory(projectId, AsanaTestFactory.TASK_GID, status);
        ahead.copado__User_Story_Title__c = 'Renamed in Copado';
        ahead.Asana_Modified_At__c = AsanaTestFactory.MODIFIED_AT;
        AsanaSyncContext.inboundInProgress = true;
        update ahead;
        AsanaSyncContext.inboundInProgress = false;
        copado__User_Story__c behind = AsanaTestFactory.insertStory(projectId, '4000000000000002', status);
        copado__User_Story__c gone = AsanaTestFactory.insertStory(projectId, '4000000000000003', status);
        Asana_Sync_Log__c oldLog = new Asana_Sync_Log__c(
            Direction__c = AsanaSyncLogger.POLL,
            Status__c = AsanaSyncLogger.SUCCESS
        );
        insert oldLog;
        Test.setCreatedDate(oldLog.Id, Datetime.now().addDays(-40));

        Map<String, Object> renamed = AsanaTestFactory.taskNode('4000000000000002', TODO, false);
        renamed.put('name', 'Renamed in Asana');
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply(
                    'GET',
                    TASKS_OF_PROJECT,
                    200,
                    AsanaTestFactory.page(
                        new List<Object>{
                            AsanaTestFactory.taskNode(AsanaTestFactory.TASK_GID, TODO, false),
                            renamed,
                            AsanaTestFactory.taskNode('4000000000000004', TODO, false)
                        },
                        null
                    )
                )
        );

        Test.startTest();
        new AsanaNightlyCheck().execute(null);
        Test.stopTest();

        Assert.areEqual(
            'Renamed in Asana',
            [SELECT copado__User_Story_Title__c FROM copado__User_Story__c WHERE Id = :behind.Id]
            .copado__User_Story_Title__c
        );
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM copado__User_Story__c WHERE Asana_Task_Gid__c = '4000000000000004'],
            'a missing story is created'
        );
        Asana_Outbox__c queued = [SELECT Changed_Fields__c FROM Asana_Outbox__c WHERE User_Story__c = :ahead.Id];
        Assert.isTrue(AsanaOutbox.fields(queued).contains('copado__User_Story_Title__c'), queued.Changed_Fields__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c WHERE Id = :oldLog.Id], 'purged');

        String goneName = [SELECT Name FROM copado__User_Story__c WHERE Id = :gone.Id].Name;
        Asana_Sync_Log__c summary = summary();
        Assert.areEqual(AsanaSyncLogger.SUCCESS, summary.Status__c);
        Assert.isTrue(summary.Message__c.contains('3 task(s) in 1 Asana project(s)'), summary.Message__c);
        Assert.isTrue(summary.Message__c.contains('2 story(ies) updated, created or linked'), summary.Message__c);
        Assert.isTrue(summary.Message__c.contains('1 queued to send to Asana'), summary.Message__c);
        Assert.isTrue(
            summary.Message__c.contains('no longer match a task') && summary.Message__c.contains(goneName),
            summary.Message__c
        );
        Assert.isTrue(summary.Message__c.contains('Deleted 1 sync log row(s) older than 30 days'), summary.Message__c);
        Assert.isTrue(AsanaOutbox.drainRequested);
    }

    @IsTest
    static void aFailedProjectIsReportedAndNothingIsCalledMissing() {
        AsanaTestFactory.config();
        AsanaTestFactory.insertStory(
            [SELECT Id FROM copado__Project__c].Id,
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.statusValues(4)[0]
        );
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/tasks', 500, AsanaTestFactory.error('Server error'))
        );

        Test.startTest();
        new AsanaNightlyCheck().execute(null);
        Test.stopTest();

        Asana_Sync_Log__c summary = summary();
        Assert.areEqual(AsanaSyncLogger.ERROR, summary.Status__c);
        Assert.isTrue(summary.Message__c.contains('Not checked: Asana "Acme Web"'), summary.Message__c);
        Assert.isFalse(summary.Message__c.contains('no longer match'), summary.Message__c);
    }

    @IsTest
    static void continuesOnTheNextPage() {
        AsanaTestFactory.config();
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', 'offset=page2', 200, AsanaTestFactory.page(new List<Object>(), null))
            .reply('GET', TASKS_OF_PROJECT, 200, AsanaTestFactory.page(new List<Object>(), 'page2'));
        Test.setMock(HttpCalloutMock.class, mock);
        AsanaNightlyCheck job = new AsanaNightlyCheck();

        Test.startTest();
        job.execute(null);
        Assert.areEqual('page2', job.offset);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c], 'no summary before the end');
        job.execute(null);
        Test.stopTest();

        Assert.areEqual(1, job.projectIndex);
        Assert.isTrue(AsanaTestFactory.path(mock.requests[1]).endsWith('&offset=page2'));
        Assert.isTrue(
            summary().Message__c.startsWith('Nightly check: 0 task(s) in 1 Asana project(s).'),
            summary().Message__c
        );
    }

    @IsTest
    static void doesNothingWhileSyncIsOff() {
        AsanaTestFactory.config().syncEnabled = false;
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaNightlyCheck().execute(null);
        Test.stopTest();

        Assert.isTrue(mock.requests.isEmpty());
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c]);
    }

    private static Asana_Sync_Log__c summary() {
        List<Asana_Sync_Log__c> rows = new List<Asana_Sync_Log__c>();
        for (Asana_Sync_Log__c log : [
            SELECT Status__c, Message__c
            FROM Asana_Sync_Log__c
            WHERE Direction__c = :AsanaSyncLogger.NIGHTLY AND Asana_Task_Gid__c = NULL
        ]) {
            if (log.Message__c.startsWith('Nightly check:')) {
                rows.add(log);
            }
        }
        Assert.areEqual(1, rows.size(), 'one summary per run');
        return rows[0];
    }

    @IsTest
    static void reconcilesSubtasksOfTasksThatHaveThem() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.syncSubtasks = true;
        Id projectId = [SELECT Id FROM copado__Project__c].Id;
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            projectId,
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.statusValues(1)[0]
        );
        copado__User_Story__c quiet = AsanaTestFactory.insertStory(
            projectId,
            '4000000000000002',
            AsanaTestFactory.statusValues(1)[0]
        );
        copado__User_Story_Task__c orphan = AsanaTestFactory.insertTask(
            quiet.Id,
            'Deleted in Asana',
            'In Progress',
            '6000000000000002'
        );
        Map<String, Object> withSubtasks = AsanaTestFactory.taskNode(AsanaTestFactory.TASK_GID, TODO, false);
        withSubtasks.put('num_subtasks', 1);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                TASKS_OF_PROJECT,
                200,
                AsanaTestFactory.page(
                    new List<Object>{
                        withSubtasks,
                        AsanaTestFactory.taskNode('4000000000000002', TODO, false),
                        AsanaTestFactory.taskNode('4000000000000003', TODO, false)
                    },
                    null
                )
            )
            .reply(
                'GET',
                '^/tasks/' + AsanaTestFactory.TASK_GID + '/subtasks',
                200,
                AsanaTestFactory.page(
                    new List<Object>{
                        AsanaTestFactory.subtaskNode(AsanaTestFactory.SUBTASK_GID, 'Write tests', false)
                    },
                    null
                )
            )
            .reply('GET', '^/tasks/4000000000000002/subtasks', 200, AsanaTestFactory.page(new List<Object>(), null));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaNightlyCheck().execute(null);
        Test.stopTest();

        Assert.areEqual(2, mock.sent('GET', '/subtasks').size(), 'tasks with subtasks, and stories with Copado tasks');
        Assert.areEqual(
            story.Id,
            [
                SELECT copado__User_Story__c
                FROM copado__User_Story_Task__c
                WHERE Asana_Task_Gid__c = :AsanaTestFactory.SUBTASK_GID
            ]
            .copado__User_Story__c
        );
        Assert.isNull(
            [SELECT Asana_Task_Gid__c FROM copado__User_Story_Task__c WHERE Id = :orphan.Id].Asana_Task_Gid__c
        );
        String summary = '';
        for (Asana_Sync_Log__c log : [SELECT Message__c FROM Asana_Sync_Log__c]) {
            summary = log.Message__c.startsWith('Nightly check:') ? log.Message__c : summary;
        }
        Assert.isTrue(summary.contains('2 Copado task(s) synced with Asana subtasks'), summary);
    }
}
