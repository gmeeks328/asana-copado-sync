@IsTest
private class AsanaPlanningOutboundTest {
    private static final String TASK = AsanaTestFactory.TASK_GID;
    private static final String FIELD = AsanaTestFactory.SPRINT_FIELD_GID;
    private static final String OPTION = AsanaTestFactory.OPTION_GID;
    private static final String FIELD_PATH = '^/custom_fields/' + AsanaTestFactory.SPRINT_FIELD_GID;
    private static final String OPTIONS_PATH = '^/custom_fields/' + AsanaTestFactory.SPRINT_FIELD_GID + '/enum_options';

    @TestSetup
    static void setup() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        AsanaTestFactory.insertStory(project.Id, TASK, AsanaTestFactory.statusValues(4)[0]);
    }

    private static Id projectId() {
        return [SELECT Id FROM copado__Project__c WHERE Name = :AsanaTestFactory.PROJECT_NAME].Id;
    }

    private static Id storyId() {
        return [SELECT Id FROM copado__User_Story__c WHERE Asana_Task_Gid__c = :TASK].Id;
    }

    private static copado__Sprint__c sprint(Id sprintId) {
        return [SELECT Name, Asana_Option_Gid__c, Asana_Last_Synced__c FROM copado__Sprint__c WHERE Id = :sprintId];
    }

    private static String options(List<List<Object>> options) {
        return AsanaTestFactory.fieldOptions(options);
    }

    private static void drain(AsanaTestFactory.AsanaMock mock) {
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        new AsanaOutboundQueueable().execute(null);
        Test.stopTest();
    }

    private static void queue(Id recordId, String change) {
        AsanaOutbox.record(new Map<Id, Set<String>>{ recordId => new Set<String>{ change } });
    }

    // ---- new and renamed sprints ----

    @IsTest
    static void aNewSprintAddsAnOption() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', null);
        queue(s.Id, AsanaPlanning.CREATE);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', FIELD_PATH, 200, options(new List<List<Object>>()))
            .reply(
                'POST',
                OPTIONS_PATH,
                201,
                AsanaTestFactory.data(
                    new Map<String, Object>{ 'gid' => OPTION, 'name' => 'Sprint 4', 'enabled' => true }
                )
            );

        drain(mock);

        Assert.areEqual('Sprint 4', AsanaTestFactory.bodyData(mock.sent('POST', '/enum_options')[0]).get('name'));
        Assert.areEqual(OPTION, sprint(s.Id).Asana_Option_Gid__c);
        Assert.isNotNull(sprint(s.Id).Asana_Last_Synced__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c], 'saving the gid queues nothing');
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
    }

    @IsTest
    static void aNewSprintTakesTheDisabledOptionOfItsNameAndEnablesIt() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', null);
        queue(s.Id, AsanaPlanning.CREATE);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                FIELD_PATH,
                200,
                options(new List<List<Object>>{ new List<Object>{ OPTION, 'SPRINT 4', false } })
            );

        drain(mock);

        Assert.areEqual(0, mock.sent('POST', '/enum_options').size());
        Assert.areEqual(true, AsanaTestFactory.bodyData(mock.sent('PUT', '/enum_options/' + OPTION)[0]).get('enabled'));
        Assert.areEqual(OPTION, sprint(s.Id).Asana_Option_Gid__c);
    }

    /** Lists no options at the first read and the option at later reads; refuses to make it. */
    private class RaceMock implements HttpCalloutMock {
        Integer reads = 0;
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (req.getMethod() == 'GET') {
                reads++;
                res.setStatusCode(200);
                res.setBody(
                    options(
                        reads == 1
                            ? new List<List<Object>>()
                            : new List<List<Object>>{ new List<Object>{ OPTION, 'Sprint 4', true } }
                    )
                );
            } else {
                res.setStatusCode(403);
                res.setBody(AsanaTestFactory.error('An enum option already exists with the name: Sprint 4'));
            }
            return res;
        }
    }

    @IsTest
    static void anOptionMadeMeanwhileIsTakenWhenAsanaRefusesTheDuplicate() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', null);
        queue(s.Id, AsanaPlanning.CREATE);
        RaceMock mock = new RaceMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaOutboundQueueable().execute(null);
        Test.stopTest();

        Assert.areEqual(2, mock.reads);
        Assert.areEqual(OPTION, sprint(s.Id).Asana_Option_Gid__c);
    }

    @IsTest
    static void aRenamedSprintRenamesItsOption() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4 (Checkout)', OPTION);
        queue(s.Id, 'Name');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                FIELD_PATH,
                200,
                options(new List<List<Object>>{ new List<Object>{ OPTION, 'Sprint 4', true } })
            );

        drain(mock);

        Assert.areEqual(
            'Sprint 4 (Checkout)',
            AsanaTestFactory.bodyData(mock.sent('PUT', '/enum_options/' + OPTION)[0]).get('name')
        );
        Assert.areEqual(0, mock.sent('POST', '/enum_options').size());
    }

    @IsTest
    static void aSprintWhoseOptionWasDeletedGetsANewOne() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', OPTION);
        queue(s.Id, 'Name');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', FIELD_PATH, 200, options(new List<List<Object>>()))
            .reply(
                'POST',
                OPTIONS_PATH,
                201,
                AsanaTestFactory.data(
                    new Map<String, Object>{ 'gid' => AsanaTestFactory.OTHER_OPTION_GID, 'name' => 'Sprint 4' }
                )
            );

        drain(mock);

        Assert.areEqual(AsanaTestFactory.OTHER_OPTION_GID, sprint(s.Id).Asana_Option_Gid__c);
    }

    @IsTest
    static void sprintsOutsideMappedProjectsAreNotSent() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(null, 'Loose sprint', null);
        queue(s.Id, AsanaPlanning.CREATE);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Assert.areEqual(0, mock.requests.size());
        Assert.isNull(sprint(s.Id).Asana_Option_Gid__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c]);
    }

    @IsTest
    static void aFailedSendIsRetried() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', null);
        queue(s.Id, AsanaPlanning.CREATE);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', FIELD_PATH, 500, AsanaTestFactory.error('Server error'));

        drain(mock);

        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
        Assert.areEqual(AsanaOutbox.PENDING, [SELECT Status__c FROM Asana_Outbox__c].Status__c);
    }

    // ---- story lookups ----

    @IsTest
    static void aStorysSprintIsSentAsItsOption() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 4', OPTION);
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = storyId(), copado__Sprint__c = s.Id);
        AsanaSyncContext.inboundInProgress = false;
        queue(storyId(), 'copado__Sprint__c');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                FIELD_PATH,
                200,
                options(new List<List<Object>>{ new List<Object>{ OPTION, 'Sprint 4', true } })
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Assert.areEqual(OPTION, ((Map<String, Object>) body.get('custom_fields')).get(FIELD));
    }

    @IsTest
    static void anUnlinkedSprintGetsItsOptionWhenAStoryIsSent() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c s = AsanaTestFactory.insertSprint(projectId(), 'Sprint 5', null);
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = storyId(), copado__Sprint__c = s.Id);
        AsanaSyncContext.inboundInProgress = false;
        queue(storyId(), 'copado__Sprint__c');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', FIELD_PATH, 200, options(new List<List<Object>>()))
            .reply(
                'POST',
                OPTIONS_PATH,
                201,
                AsanaTestFactory.data(
                    new Map<String, Object>{ 'gid' => OPTION, 'name' => 'Sprint 5', 'enabled' => true }
                )
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Assert.areEqual(OPTION, ((Map<String, Object>) body.get('custom_fields')).get(FIELD));
        Assert.areEqual(OPTION, sprint(s.Id).Asana_Option_Gid__c);
    }

    @IsTest
    static void aClearedSprintClearsTheField() {
        AsanaTestFactory.planningConfig();
        queue(storyId(), 'copado__Sprint__c');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Map<String, Object> fields = (Map<String, Object>) body.get('custom_fields');
        Assert.isTrue(fields.containsKey(FIELD));
        Assert.isNull(fields.get(FIELD));
    }

    @IsTest
    static void aStorysReleaseIsSentToo() {
        AsanaTestFactory.planningConfig();
        copado__Release__c r = AsanaTestFactory.insertRelease(projectId(), 'Winter', OPTION);
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = storyId(), copado__Release__c = r.Id);
        AsanaSyncContext.inboundInProgress = false;
        queue(storyId(), 'copado__Release__c');
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/custom_fields/' + AsanaTestFactory.RELEASE_FIELD_GID,
                200,
                options(new List<List<Object>>{ new List<Object>{ OPTION, 'Winter', false } })
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Assert.areEqual(
            OPTION,
            ((Map<String, Object>) body.get('custom_fields')).get(AsanaTestFactory.RELEASE_FIELD_GID)
        );
        Assert.areEqual(1, mock.sent('PUT', '/enum_options/' + OPTION).size(), 'the disabled option is enabled');
    }
}
