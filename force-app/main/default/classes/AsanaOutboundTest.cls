@IsTest
private class AsanaOutboundTest {
    private static final String TASK = AsanaTestFactory.TASK_GID;
    private static final String ASANA_USER_GID = '5000000000000001';

    @TestSetup
    static void setup() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        AsanaTestFactory.insertStory(project.Id, TASK, AsanaTestFactory.statusValues(4)[0]);
    }

    // ---- trigger -> outbox ----

    @IsTest
    static void recordsMappedCopadoChangesAndMergesThem() {
        AsanaTestFactory.config();
        AsanaSyncContext.canSendOverride = false;
        copado__User_Story__c story = linkedStory();

        story.copado__User_Story_Title__c = 'checkout flow'; // only the case changes
        update story;
        story.copado__Developer__c = UserInfo.getUserId();
        story.copado__Functional_Specifications__c = '<p>Inbound only</p>';
        update story;

        List<Asana_Outbox__c> rows = outbox();
        Assert.areEqual(1, rows.size(), 'one row per story');
        Assert.areEqual(String.valueOf(story.Id), rows[0].Record_Key__c);
        Assert.areEqual(
            new Set<String>{ 'copado__User_Story_Title__c', 'copado__Developer__c' },
            AsanaOutbox.fields(rows[0])
        );
        Assert.areEqual(AsanaOutbox.PENDING, rows[0].Status__c);
        Assert.areEqual(2, rows[0].Version__c);
        Assert.isFalse(AsanaOutbox.drainRequested, 'without Asana_Send the next poll sends it');
    }

    @IsTest
    static void startsSendingRightAwayWhenTheUserMay() {
        AsanaTestFactory.config();
        AsanaSyncContext.canSendOverride = true;
        copado__User_Story__c story = linkedStory();

        story.copado__Status__c = AsanaTestFactory.statusValues(4)[1];
        update story;

        Assert.areEqual(1, outbox().size());
        Assert.isTrue(AsanaOutbox.drainRequested);
    }

    @IsTest
    static void ignoresUnlinkedStoriesAndTheSyncsOwnWrites() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        AsanaSyncContext.canSendOverride = false;
        copado__User_Story__c unlinked = AsanaTestFactory.insertStory(
            projectId(),
            null,
            AsanaTestFactory.statusValues(4)[0]
        );
        unlinked.copado__User_Story_Title__c = 'Not in Asana';
        update unlinked;
        copado__User_Story__c story = linkedStory();
        AsanaSyncContext.inboundInProgress = true;
        story.copado__User_Story_Title__c = 'From Asana';
        update story;
        AsanaSyncContext.inboundInProgress = false;
        cfg.syncEnabled = false;
        story.copado__User_Story_Title__c = 'While sync is off';
        update story;

        Assert.areEqual(0, outbox().size());
        Assert.areEqual(FeatureManagement.checkPermission(AsanaSyncContext.SEND_PERMISSION), canSendWithoutOverride());
    }

    // ---- queueable -> Asana ----

    @IsTest
    static void sendsFieldsStatusAssigneeAndTheStoryLink() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = linkedStory();
        story.copado__Status__c = statuses[2];
        story.copado__Developer__c = UserInfo.getUserId();
        stampQuietly(story);
        record(
            story.Id,
            new Set<String>{
                'copado__User_Story_Title__c',
                'copado__Status__c',
                'copado__Developer__c',
                AsanaOutbox.ATTACH
            }
        );
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/workspaces/' + AsanaTestFactory.WORKSPACE_GID + '/users/',
                200,
                AsanaTestFactory.data(new Map<String, Object>{ 'gid' => ASANA_USER_GID })
            )
            .reply('GET', '^/attachments', 200, AsanaTestFactory.page(new List<Object>(), null))
            .reply(
                'POST',
                '^/attachments$',
                200,
                AsanaTestFactory.data(new Map<String, Object>{ 'gid' => '6000000000000001' })
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Assert.areEqual('Checkout flow', body.get('name'));
        Assert.areEqual(true, body.get('completed'), 'the Done status completes the task');
        Assert.areEqual(ASANA_USER_GID, body.get('assignee'));
        Assert.areEqual(story.Name + ' · ' + statuses[2], customFields(body).get(AsanaTestFactory.STORY_FIELD_GID));
        Assert.areEqual(1, mock.sent('POST', '/sections/' + AsanaTestFactory.SECTION_DONE + '/addTask').size());
        String form = mock.sent('POST', '/attachments')[0].getBody();
        Assert.isTrue(form.contains(AsanaOutboundQueueable.storyUrl(story.Id)), form);
        Assert.isTrue(form.contains('Copado ' + story.Name), form);
        Assert.areEqual(0, outbox().size(), 'sent rows are removed');
        Assert.isNotNull(linkedStory().Asana_Last_Synced__c);
        Assert.areEqual(
            AsanaSyncConfig.statusKey(AsanaTestFactory.SECTION_DONE, true),
            linkedStory().Asana_Status_Key__c,
            'the story remembers the status it gave the task'
        );
        Assert.isTrue(onlyLogMessage().startsWith('Sent name, status, assignee, story link'), onlyLogMessage());
        Assert.isTrue(AsanaOutbox.drainRequested, 'checks for more due rows');
    }

    @IsTest
    static void movesAnIntakeTaskIntoItsProject() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        story.copado__Status__c = AsanaTestFactory.statusValues(4)[1];
        stampQuietly(story);
        record(story.Id, new Set<String>{ 'copado__Status__c', AsanaOutbox.ROUTE });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Map<String, Object> add = AsanaTestFactory.bodyData(mock.sent('POST', '/tasks/' + TASK + '/addProject')[0]);
        Assert.areEqual(AsanaTestFactory.PROJECT_GID, add.get('project'));
        Assert.areEqual(AsanaTestFactory.SECTION_DOING, add.get('section'), 'lands straight in its status section');
        Assert.areEqual(
            AsanaTestFactory.INTAKE_GID,
            AsanaTestFactory.bodyData(mock.sent('POST', '/tasks/' + TASK + '/removeProject')[0]).get('project')
        );
        Assert.isTrue(mock.sent('POST', '/sections/').isEmpty(), 'no second section move');
        List<String> calls = new List<String>();
        for (HttpRequest req : mock.requests) {
            calls.add(req.getMethod() + ' ' + AsanaTestFactory.path(req));
        }
        String task = '/tasks/' + TASK;
        Assert.areEqual(
            new List<String>{
                'POST ' +
                task +
                '/addProject', // the project's own fields can only be set on a task in it
                'PUT ' +
                task, // empties the intake field while the task is still in the intake project
                'POST ' +
                task +
                '/removeProject',
                'PUT ' + task
            },
            calls
        );
        List<HttpRequest> updates = mock.sent('PUT', task);
        Map<String, Object> cleared = customFields(AsanaTestFactory.bodyData(updates[0]));
        Assert.areEqual(new Set<String>{ AsanaTestFactory.INTAKE_STORY_FIELD_GID }, cleared.keySet());
        Assert.isNull(cleared.get(AsanaTestFactory.INTAKE_STORY_FIELD_GID), 'emptied');
        Map<String, Object> body = AsanaTestFactory.bodyData(updates[1]);
        Assert.areEqual(false, body.get('completed'));
        Assert.isTrue(customFields(body).containsKey(AsanaTestFactory.STORY_FIELD_GID));
        Assert.areEqual(
            AsanaSyncConfig.statusKey(AsanaTestFactory.SECTION_DOING, false),
            linkedStory().Asana_Status_Key__c
        );
    }

    @IsTest
    static void aMoveRepeatedByARetryDoesNotFailOnTheEmptiedIntakeField() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        story.copado__Status__c = AsanaTestFactory.statusValues(4)[1];
        stampQuietly(story);
        record(story.Id, new Set<String>{ 'copado__Status__c', AsanaOutbox.ROUTE });
        // An earlier try emptied the field and moved the task, so the field is no longer on it.
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .replyIfBodyContains(
                'PUT',
                '^/tasks/' + TASK + '$',
                AsanaTestFactory.INTAKE_STORY_FIELD_GID,
                400,
                AsanaTestFactory.error(
                    'Custom field with ID ' + AsanaTestFactory.INTAKE_STORY_FIELD_GID + ' is not on given object'
                )
            );

        drain(mock);

        Assert.areEqual(2, mock.sent('PUT', '/tasks/' + TASK).size(), 'the fields are still sent');
        Assert.areEqual(1, mock.sent('POST', '/removeProject').size());
        Assert.areEqual(0, outbox().size(), 'nothing left to retry');
        Assert.isTrue(onlyLogMessage().startsWith('Sent status, move to'), onlyLogMessage());
    }

    @IsTest
    static void aLinkOnlyRowWritesTheStoryFieldAndAddsTheLinkOnce() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        record(story.Id, new Set<String>{ AsanaOutbox.ATTACH });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/attachments',
                200,
                AsanaTestFactory.page(
                    new List<Object>{
                        new Map<String, Object>{
                            'gid' => '1',
                            'name' => 'Spec',
                            'view_url' => AsanaOutboundQueueable.storyUrl(story.Id)
                        }
                    },
                    null
                )
            );

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/' + TASK)[0]);
        Assert.areEqual(new Set<String>{ 'custom_fields' }, body.keySet());
        Assert.isTrue(((String) customFields(body).get(AsanaTestFactory.STORY_FIELD_GID)).startsWith(story.Name));
        Assert.isTrue(mock.sent('POST', '/attachments').isEmpty(), 'the task already has the link');
        Assert.areEqual('Updated the Copado story link on the Asana task.', onlyLogMessage());
    }

    @IsTest
    static void anAssigneeUnknownToAsanaIsNotedNotRetried() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        story.copado__Developer__c = UserInfo.getUserId();
        stampQuietly(story);
        record(story.Id, new Set<String>{ 'copado__Developer__c' });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', '^/workspaces/', 404, AsanaTestFactory.error('Not a recognized user'));

        drain(mock);

        Assert.isFalse(AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/')[0]).containsKey('assignee'));
        Assert.areEqual(0, outbox().size());
        Assert.isTrue(onlyLogMessage().contains('No Asana user in the workspace'), onlyLogMessage());
    }

    @IsTest
    static void aFailedUserLookupIsRetried() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        story.copado__Developer__c = UserInfo.getUserId();
        stampQuietly(story);
        record(story.Id, new Set<String>{ 'copado__Developer__c' });

        drain(
            new AsanaTestFactory.AsanaMock()
                .reply('GET', '^/workspaces/', 503, AsanaTestFactory.error('Service unavailable'))
        );

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(AsanaOutbox.PENDING, row.Status__c);
        Assert.areEqual(1, row.Attempts__c);
        Assert.isTrue(row.Last_Error__c.contains('could not be looked up'), row.Last_Error__c);
    }

    @IsTest
    static void aDeletedTaskIsParkedAsFailed() {
        AsanaTestFactory.config();
        record(linkedStory().Id, new Set<String>{ 'copado__User_Story_Title__c' });

        drain(new AsanaTestFactory.AsanaMock().reply('PUT', '^/tasks/', 404, AsanaTestFactory.error('Unknown object')));

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(AsanaOutbox.FAILED, row.Status__c, 'retrying cannot help');
        Assert.isNull(row.Next_Attempt_At__c);
        Asana_Sync_Log__c log = [SELECT Status__c, Message__c FROM Asana_Sync_Log__c];
        Assert.areEqual(AsanaSyncLogger.ERROR, log.Status__c);
        Assert.isTrue(log.Message__c.contains('it was deleted'), log.Message__c);
    }

    @IsTest
    static void aServerErrorIsRetriedWithBackoff() {
        AsanaTestFactory.config();
        record(linkedStory().Id, new Set<String>{ 'copado__User_Story_Title__c' });
        Datetime before = Datetime.now();

        drain(new AsanaTestFactory.AsanaMock().reply('PUT', '^/tasks/', 500, AsanaTestFactory.error('Server error')));

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(AsanaOutbox.PENDING, row.Status__c);
        Assert.areEqual(1, row.Attempts__c);
        Assert.isTrue(row.Next_Attempt_At__c >= before.addMinutes(14), String.valueOf(row.Next_Attempt_At__c));
        Assert.isTrue(row.Last_Error__c.contains('HTTP 500'), row.Last_Error__c);
    }

    @IsTest
    static void givesUpAfterTheLastAttempt() {
        AsanaTestFactory.config();
        record(linkedStory().Id, new Set<String>{ 'copado__User_Story_Title__c' });
        Asana_Outbox__c row = outbox()[0];
        row.Attempts__c = AsanaOutbox.MAX_ATTEMPTS - 1;
        update row;

        drain(new AsanaTestFactory.AsanaMock().reply('PUT', '^/tasks/', 500, AsanaTestFactory.error('Server error')));

        Assert.areEqual(AsanaOutbox.FAILED, outbox()[0].Status__c);
        Integer gaveUp = 0;
        for (Asana_Sync_Log__c log : [SELECT Message__c FROM Asana_Sync_Log__c]) {
            gaveUp += log.Message__c.startsWith('Gave up after ' + AsanaOutbox.MAX_ATTEMPTS) ? 1 : 0;
        }
        Assert.areEqual(1, gaveUp);
    }

    @IsTest
    static void clearsRowsOfStoriesThatAreNoLongerLinked() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        record(story.Id, new Set<String>{ 'copado__User_Story_Title__c' });
        story.Asana_Task_Gid__c = null;
        stampQuietly(story);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Assert.isTrue(mock.requests.isEmpty());
        Assert.areEqual(0, outbox().size());
    }

    @IsTest
    static void waitsWhileSyncIsOff() {
        AsanaTestFactory.config().syncEnabled = false;
        record(linkedStory().Id, new Set<String>{ 'copado__User_Story_Title__c' });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Assert.isTrue(mock.requests.isEmpty());
        Assert.areEqual(1, outbox().size());
    }

    @IsTest
    static void sendsCustomFieldsByType() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.fields.add(customMapping('cf-text', 'text', 'copado__Acceptance_Criteria__c'));
        cfg.fields.add(customMapping('cf-number', 'number', 'copado__Priority__c'));
        cfg.fields.add(customMapping('cf-bad-number', 'number', 'copado__userStory_Role__c'));
        cfg.fields.add(customMapping('cf-enum', 'enum', 'copado__userStory_Role__c'));
        cfg.fields.add(customMapping('cf-multi', 'multi_enum', 'copado__userStory_need__c'));
        cfg.fields.add(customMapping('cf-date', 'date', 'copado__userStory_reason__c'));
        cfg.fields.add(customMapping('cf-people', 'people', 'copado__Developer__c'));
        copado__User_Story__c story = linkedStory();
        story.copado__Acceptance_Criteria__c = 'Pays by card';
        story.copado__Priority__c = 2;
        story.copado__userStory_Role__c = 'High';
        story.copado__userStory_need__c = 'UI;Missing';
        story.copado__userStory_reason__c = '2026-12-01';
        story.copado__Developer__c = UserInfo.getUserId();
        stampQuietly(story);
        record(
            story.Id,
            new Set<String>{
                'copado__Acceptance_Criteria__c',
                'copado__Priority__c',
                'copado__userStory_Role__c',
                'copado__userStory_need__c',
                'copado__userStory_reason__c',
                'copado__Developer__c'
            }
        );
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/workspaces/',
                200,
                AsanaTestFactory.data(new Map<String, Object>{ 'gid' => ASANA_USER_GID })
            )
            .reply('GET', '^/custom_fields/cf-enum', 200, options(new List<String>{ 'high', 'Low' }))
            .reply('GET', '^/custom_fields/cf-multi', 200, options(new List<String>{ 'UI', 'API' }));

        drain(mock);

        Map<String, Object> custom = customFields(AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/')[0]));
        Assert.areEqual('Pays by card', custom.get('cf-text'));
        Assert.areEqual(2, Decimal.valueOf(String.valueOf(custom.get('cf-number'))).intValue());
        Assert.isFalse(custom.containsKey('cf-bad-number'), '"High" is not a number');
        Assert.areEqual('opt-high', custom.get('cf-enum'), 'options match in any case');
        Assert.areEqual(new List<Object>{ 'opt-UI' }, custom.get('cf-multi'));
        Assert.areEqual(new Map<String, Object>{ 'date' => '2026-12-01' }, custom.get('cf-date'));
        Assert.areEqual(new List<Object>{ ASANA_USER_GID }, custom.get('cf-people'));
        Assert.areEqual(ASANA_USER_GID, AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/')[0]).get('assignee'));
        Assert.areEqual(1, mock.sent('GET', '/workspaces/').size(), 'users are looked up once per run');
        String message = onlyLogMessage();
        Assert.isTrue(message.contains('is not a number'), message);
        Assert.isTrue(message.contains('has no option "Missing"'), message);
    }

    @IsTest
    static void sendsDescriptionsAsAsanaRichTextAndNotesUnmappedStatuses() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.fieldFor('notes').direction = AsanaSyncConfig.DIR_BIDIRECTIONAL;
        String unmapped = AsanaTestFactory.statusValues(5)[4];
        copado__User_Story__c story = linkedStory();
        story.copado__Functional_Specifications__c = '<p>Hi <b>there</b></p>';
        story.copado__Status__c = unmapped;
        stampQuietly(story);
        record(story.Id, new Set<String>{ 'copado__Functional_Specifications__c', 'copado__Status__c' });
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();

        drain(mock);

        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('PUT', '/tasks/')[0]);
        Assert.areEqual('<body>Hi <strong>there</strong></body>', body.get('html_notes'));
        Assert.isFalse(body.containsKey('completed'));
        Assert.isNull(linkedStory().Asana_Status_Key__c, 'Asana\'s status did not change');
        Assert.isTrue(onlyLogMessage().contains('has no Asana status mapping'), onlyLogMessage());
    }

    // ---- outbox ----

    @IsTest
    static void backsOffExponentiallyUpToTwelveHours() {
        Assert.areEqual(15, AsanaOutbox.delayMinutes(0));
        Assert.areEqual(15, AsanaOutbox.delayMinutes(1));
        Assert.areEqual(30, AsanaOutbox.delayMinutes(2));
        Assert.areEqual(480, AsanaOutbox.delayMinutes(6));
        Assert.areEqual(720, AsanaOutbox.delayMinutes(7));
        Assert.areEqual(720, AsanaOutbox.delayMinutes(50));
    }

    @IsTest
    static void aChangeThatArrivesDuringASendIsNotCleared() {
        Id storyId = linkedStory().Id;
        record(storyId, new Set<String>{ 'copado__User_Story_Title__c' });
        List<Asana_Outbox__c> inFlight = AsanaOutbox.due(10);
        record(storyId, new Set<String>{ 'copado__Status__c' });

        AsanaOutbox.complete(inFlight, new Map<Id, String>());

        Asana_Outbox__c row = outbox()[0];
        Assert.areEqual(new Set<String>{ 'copado__User_Story_Title__c', 'copado__Status__c' }, AsanaOutbox.fields(row));
        Assert.isTrue(AsanaOutbox.hasDue());
        Assert.isTrue(AsanaOutbox.record(null).isEmpty());
    }

    @IsTest
    static void onlyPendingRowsHoldFieldsBack() {
        Id storyId = linkedStory().Id;
        record(storyId, new Set<String>());
        Assert.areEqual(
            new Set<String>{ AsanaOutbox.LINK },
            AsanaOutbox.waitingFields(new Set<Id>{ storyId }).get(storyId)
        );
        Asana_Outbox__c row = outbox()[0];
        row.Status__c = AsanaOutbox.FAILED;
        update row;

        Assert.isTrue(AsanaOutbox.waitingFields(new Set<Id>{ storyId }).isEmpty());
        Assert.isTrue(AsanaOutbox.waitingFields(null).isEmpty());
    }

    @IsTest
    static void formatsAsanaDates() {
        Assert.areEqual('2026-12-01', AsanaOutboundQueueable.toAsanaDate(Date.newInstance(2026, 12, 1)));
        Assert.areEqual(
            '2026-12-01',
            AsanaOutboundQueueable.toAsanaDate(Datetime.newInstanceGmt(2026, 12, 1, 23, 0, 0))
        );
        Assert.areEqual('2026-12-01', AsanaOutboundQueueable.toAsanaDate('2026-12-01T10:00:00Z'));
        Assert.isNull(AsanaOutboundQueueable.toAsanaDate(null));
    }

    // ---- helpers ----

    private static void drain(AsanaTestFactory.AsanaMock mock) {
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        new AsanaOutboundQueueable().execute(null);
        Test.stopTest();
    }

    private static void record(Id storyId, Set<String> fields) {
        Assert.isTrue(AsanaOutbox.record(new Map<Id, Set<String>>{ storyId => fields }).isEmpty());
    }

    /** Saves the story without the trigger recording the change. */
    private static void stampQuietly(copado__User_Story__c story) {
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;
    }

    private static copado__User_Story__c linkedStory() {
        return [
            SELECT
                Id,
                Name,
                copado__Status__c,
                copado__User_Story_Title__c,
                copado__Developer__c,
                Asana_Task_Gid__c,
                Asana_Status_Key__c,
                Asana_Last_Synced__c
            FROM copado__User_Story__c
            WHERE Asana_Project_Gid__c = :AsanaTestFactory.PROJECT_GID
            LIMIT 1
        ];
    }

    private static Id projectId() {
        return [SELECT Id FROM copado__Project__c WHERE Name = :AsanaTestFactory.PROJECT_NAME].Id;
    }

    private static List<Asana_Outbox__c> outbox() {
        return [
            SELECT
                Record_Key__c,
                Changed_Fields__c,
                Status__c,
                Attempts__c,
                Next_Attempt_At__c,
                Last_Error__c,
                Version__c
            FROM Asana_Outbox__c
        ];
    }

    private static String onlyLogMessage() {
        return [SELECT Message__c FROM Asana_Sync_Log__c].Message__c;
    }

    private static Map<String, Object> customFields(Map<String, Object> body) {
        return (Map<String, Object>) body.get('custom_fields');
    }

    private static AsanaSyncConfig.FieldMapping customMapping(String gid, String type, String copadoField) {
        return new AsanaSyncConfig.FieldMapping(
                AsanaFieldCatalog.CUSTOM_FIELD,
                copadoField,
                AsanaSyncConfig.DIR_OUTBOUND
            )
            .customField(gid, 'Field ' + gid, type);
    }

    private static String options(List<String> names) {
        List<Object> items = new List<Object>();
        for (String name : names) {
            items.add(new Map<String, Object>{ 'gid' => 'opt-' + name, 'name' => name, 'enabled' => true });
        }
        items.add(new Map<String, Object>{ 'gid' => 'opt-old', 'name' => 'Missing', 'enabled' => false });
        return AsanaTestFactory.data(new Map<String, Object>{ 'enum_options' => items });
    }

    private static Boolean canSendWithoutOverride() {
        AsanaSyncContext.canSendOverride = null;
        return AsanaSyncContext.canSendNow();
    }
}
