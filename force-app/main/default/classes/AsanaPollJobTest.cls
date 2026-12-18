@IsTest
private class AsanaPollJobTest {
    private static final String PROJECT = AsanaTestFactory.PROJECT_GID;
    private static final String TASKS_OF_PROJECT = '^/tasks\\?project=' + AsanaTestFactory.PROJECT_GID + '&';

    @TestSetup
    static void setup() {
        AsanaTestFactory.insertProject();
    }

    @IsTest
    static void firstRunBackfillsEveryTaskAndMovesTheWatermark() {
        AsanaTestFactory.config().intakeProjectGid = null;
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                TASKS_OF_PROJECT,
                200,
                AsanaTestFactory.page(
                    new List<Object>{
                        AsanaTestFactory.taskNode(AsanaTestFactory.TASK_GID, AsanaTestFactory.SECTION_TODO, false)
                    },
                    null
                )
            );
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaPollJob().execute(null);
        Test.stopTest();

        String path = AsanaTestFactory.path(mock.requests[0]);
        Assert.isFalse(path.contains('modified_since'), 'the first run reads every task: ' + path);
        Assert.isTrue(path.contains('limit=' + AsanaPollJob.PAGE_SIZE), path);
        Assert.isTrue(path.contains('opt_fields='), path);
        Id storyId = [SELECT Id FROM copado__User_Story__c WHERE Asana_Task_Gid__c = :AsanaTestFactory.TASK_GID].Id;
        Asana_Outbox__c row = [SELECT User_Story__c, Changed_Fields__c FROM Asana_Outbox__c];
        Assert.areEqual(storyId, row.User_Story__c, 'the new story\'s link is queued');
        Assert.areEqual(AsanaOutbox.ATTACH, row.Changed_Fields__c);
        Assert.isNotNull(Asana_Integration_Settings__c.getOrgDefaults().Last_Polled_At__c);
        Assert.isTrue(AsanaOutbox.drainRequested, 'a finished run drains the outbox');
    }

    @IsTest
    static void readsChangesSinceTheLastRunWithOverlap() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.intakeProjectGid = null;
        cfg.lastPolledAt = Datetime.newInstanceGmt(2026, 10, 1, 12, 0, 0);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', TASKS_OF_PROJECT, 200, AsanaTestFactory.page(new List<Object>(), null));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaPollJob().execute(null);
        Test.stopTest();

        String path = AsanaTestFactory.path(mock.requests[0]);
        Assert.isTrue(path.contains('modified_since=2026-10-01T11%3A55%3A00.000Z'), path);
    }

    @IsTest
    static void followsPagesAndProjectsBeforeMovingTheWatermark() {
        AsanaTestFactory.config();
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', 'offset=page2', 200, AsanaTestFactory.page(new List<Object>(), null))
            .reply('GET', TASKS_OF_PROJECT, 200, AsanaTestFactory.page(new List<Object>(), 'page2'))
            .reply(
                'GET',
                '^/tasks\\?project=' + AsanaTestFactory.INTAKE_GID,
                200,
                AsanaTestFactory.page(new List<Object>(), null)
            );
        Test.setMock(HttpCalloutMock.class, mock);
        AsanaPollJob job = new AsanaPollJob();

        Test.startTest();
        job.execute(null);
        Assert.areEqual('page2', job.offset);
        Assert.areEqual(0, job.projectIndex);
        job.execute(null);
        Assert.areEqual(1, job.projectIndex, 'on to the intake project');
        Assert.isNull(Asana_Integration_Settings__c.getOrgDefaults().Last_Polled_At__c, 'not finished yet');
        Assert.isFalse(AsanaOutbox.drainRequested);
        job.execute(null);
        Test.stopTest();

        Assert.areEqual(3, mock.requests.size());
        Assert.isTrue(AsanaTestFactory.path(mock.requests[1]).endsWith('&offset=page2'));
        Assert.isTrue(AsanaTestFactory.path(mock.requests[2]).contains(AsanaTestFactory.INTAKE_GID));
        Assert.isNotNull(Asana_Integration_Settings__c.getOrgDefaults().Last_Polled_At__c);
        Assert.isTrue(AsanaOutbox.drainRequested);
    }

    @IsTest
    static void aFailedProjectKeepsTheWatermark() {
        AsanaTestFactory.config().intakeProjectGid = null;
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/tasks', 503, AsanaTestFactory.error('Unavailable'))
        );

        Test.startTest();
        new AsanaPollJob().execute(null);
        Test.stopTest();

        Assert.isNull(
            Asana_Integration_Settings__c.getOrgDefaults().Last_Polled_At__c,
            'the next poll covers the same window'
        );
        Asana_Sync_Log__c log = [SELECT Direction__c, Status__c, Message__c FROM Asana_Sync_Log__c];
        Assert.areEqual(AsanaSyncLogger.POLL, log.Direction__c);
        Assert.areEqual(AsanaSyncLogger.ERROR, log.Status__c);
        Assert.isTrue(log.Message__c.contains(PROJECT), log.Message__c);
        Assert.isTrue(AsanaOutbox.drainRequested, 'Copado changes are still sent');
    }

    @IsTest
    static void doesNothingWhileSyncIsOff() {
        AsanaTestFactory.config().syncEnabled = false;
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaPollJob().execute(null);
        Test.stopTest();

        Assert.isTrue(mock.requests.isEmpty());
    }

    @IsTest
    static void theScheduleStartsThePoll() {
        AsanaTestFactory.config().syncEnabled = false;
        Test.setMock(HttpCalloutMock.class, new AsanaTestFactory.AsanaMock());

        Test.startTest();
        new AsanaPollSchedule().execute(null);
        new AsanaNightlyCheckSchedule().execute(null);
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'AsanaPollJob']);
        Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'AsanaNightlyCheck']);
    }

    // ---- subtask events pass ----

    private static final String EVENTS = '^/events\\?resource=' + AsanaTestFactory.PROJECT_GID;

    private static AsanaPollJob subtaskJob() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.intakeProjectGid = null;
        cfg.syncSubtasks = true;
        return new AsanaPollJob();
    }

    @IsTest
    static void theFirstSubtaskPassStoresTheFeedToken() {
        AsanaPollJob job = subtaskJob();
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', TASKS_OF_PROJECT, 200, AsanaTestFactory.page(new List<Object>(), null))
                .reply('GET', EVENTS, 412, AsanaTestFactory.eventsRestart('token-1'))
        );

        Test.startTest();
        job.execute(null);
        Assert.isTrue(job.readingSubtasks, 'the project\'s tasks come first, then its events');
        job.execute(null);
        Test.stopTest();

        Asana_Project_State__c state = [
            SELECT Project_Gid__c, Events_Sync_Token__c, Events_Read_At__c
            FROM Asana_Project_State__c
        ];
        Assert.areEqual(PROJECT, state.Project_Gid__c);
        Assert.areEqual('token-1', state.Events_Sync_Token__c);
        Assert.isNotNull(state.Events_Read_At__c);
        Assert.areEqual(1, job.projectIndex);
        String message = '';
        for (Asana_Sync_Log__c log : [SELECT Message__c FROM Asana_Sync_Log__c]) {
            message = log.Message__c.startsWith('Started following') ? log.Message__c : message;
        }
        Assert.isTrue(message.contains('nightly check'), message);
    }

    @IsTest
    static void subtaskEventsReconcileTheirStoryAndMoveTheToken() {
        AsanaPollJob job = subtaskJob();
        Id projectId = [SELECT Id FROM copado__Project__c].Id;
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            projectId,
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.statusValues(1)[0]
        );
        insert new Asana_Project_State__c(Project_Gid__c = PROJECT, Events_Sync_Token__c = 'token-1');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                EVENTS + '&sync=token-1',
                200,
                AsanaTestFactory.events(
                    new List<Object>{
                        AsanaTestFactory.taskEvent(
                            'added',
                            AsanaTestFactory.SUBTASK_GID,
                            'task',
                            AsanaTestFactory.TASK_GID
                        ),
                        AsanaTestFactory.taskEvent('added', '4000000000000009', 'project', PROJECT),
                        AsanaTestFactory.taskEvent('added', '6000000000000009', 'task', '4000000000000999')
                    },
                    'token-2',
                    false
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
            );
        Test.setMock(HttpCalloutMock.class, mock);
        job.readingSubtasks = true;

        Test.startTest();
        job.execute(null);
        Test.stopTest();

        Assert.areEqual(1, mock.sent('GET', '/subtasks').size(), 'only linked stories are read');
        copado__User_Story_Task__c task = [
            SELECT copado__User_Story__c, copado__Subject__c
            FROM copado__User_Story_Task__c
            WHERE Asana_Task_Gid__c = :AsanaTestFactory.SUBTASK_GID
        ];
        Assert.areEqual(story.Id, task.copado__User_Story__c);
        Assert.areEqual('token-2', [SELECT Events_Sync_Token__c FROM Asana_Project_State__c].Events_Sync_Token__c);
    }

    @IsTest
    static void eventsOnALinkedSubtaskReadItsStoryAndAFailureKeepsTheToken() {
        AsanaPollJob job = subtaskJob();
        Id projectId = [SELECT Id FROM copado__Project__c].Id;
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            projectId,
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.statusValues(1)[0]
        );
        AsanaTestFactory.insertTask(story.Id, 'Linked', 'In Progress', AsanaTestFactory.SUBTASK_GID);
        insert new Asana_Project_State__c(Project_Gid__c = PROJECT, Events_Sync_Token__c = 'token-1');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                EVENTS,
                200,
                AsanaTestFactory.events(
                    new List<Object>{ AsanaTestFactory.taskEvent('changed', AsanaTestFactory.SUBTASK_GID, null, null) },
                    'token-2',
                    false
                )
            )
            .reply('GET', '/subtasks', 500, AsanaTestFactory.error('Server error'));
        Test.setMock(HttpCalloutMock.class, mock);
        job.readingSubtasks = true;

        Test.startTest();
        job.execute(null);
        Test.stopTest();

        Assert.areEqual(1, mock.sent('GET', '/tasks/' + AsanaTestFactory.TASK_GID + '/subtasks').size());
        Assert.areEqual('token-1', [SELECT Events_Sync_Token__c FROM Asana_Project_State__c].Events_Sync_Token__c);
        Assert.isFalse(job.readingSubtasks);
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
    }

    @IsTest
    static void aBusyFeedIsReadAcrossJobs() {
        AsanaPollJob job = subtaskJob();
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', EVENTS, 200, AsanaTestFactory.events(new List<Object>(), 'more', true));
        Test.setMock(HttpCalloutMock.class, mock);
        job.readingSubtasks = true;

        Test.startTest();
        job.execute(null);
        Test.stopTest();

        Assert.areEqual(AsanaPollJob.EVENT_READS_PER_JOB, mock.requests.size());
        Assert.isTrue(job.readingSubtasks, 'the next job reads on');
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Project_State__c], 'not saved until the feed is read');
    }
}
