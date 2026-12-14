@IsTest
private class AsanaStoryTraceControllerTest {
    private static final String TASK = AsanaTestFactory.TASK_GID;

    @IsTest
    static void showsALinkedStoryWithItsProjectAndHistory() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        AsanaSyncLogger.log(AsanaSyncLogger.INBOUND, AsanaSyncLogger.SUCCESS, TASK, story.Id, 'Updated');
        AsanaSyncLogger.log(AsanaSyncLogger.INBOUND, AsanaSyncLogger.ERROR, TASK, null, 'First import failed');
        AsanaSyncLogger.log(AsanaSyncLogger.INBOUND, AsanaSyncLogger.ERROR, '4000000000000999', null, 'Other task');
        AsanaSyncLogger.flush();

        AsanaStoryTraceController.StoryTrace trace = AsanaStoryTraceController.getTrace(story.Id);

        Assert.isTrue(trace.linked);
        Assert.areEqual(AsanaStoryTraceController.SYNCED, trace.state);
        Assert.areEqual(TASK, trace.taskGid);
        Assert.areEqual('Acme Web', trace.projectName, 'the Asana project name');
        Assert.isNotNull(trace.lastSynced);
        Assert.isNotNull(trace.asanaModifiedAt);
        Assert.areEqual(2, trace.events.size(), 'its own entry and the one about its task, not other tasks');
        Assert.isFalse(trace.canSendToAsana, 'already linked');
    }

    @IsTest
    static void waitingAndFailedSendsShowInTheBadge() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        AsanaOutbox.record(new Map<Id, Set<String>>{ story.Id => new Set<String>{ 'copado__Status__c' } });

        AsanaStoryTraceController.StoryTrace trace = AsanaStoryTraceController.getTrace(story.Id);
        Assert.areEqual(AsanaStoryTraceController.WAITING, trace.state);
        Assert.isTrue(trace.outboxFields.contains('Status'), trace.outboxFields);

        Asana_Outbox__c row = [SELECT Id FROM Asana_Outbox__c LIMIT 1];
        row.Status__c = AsanaOutbox.FAILED;
        row.Last_Error__c = 'Asana said no';
        update row;

        trace = AsanaStoryTraceController.getTrace(story.Id);
        Assert.areEqual(AsanaStoryTraceController.FAILED, trace.state);
        Assert.areEqual('Asana said no', trace.outboxLastError);
    }

    @IsTest
    static void outboxMarkersReadAsWords() {
        Assert.areEqual(
            'Copado Story field, Move to project, Story link',
            AsanaStoryTraceController.readableFields('#link,#route,#attach')
        );
        Assert.isNull(AsanaStoryTraceController.readableFields(''));
        Assert.areEqual('Mystery__c', AsanaStoryTraceController.readableFields('Mystery__c'));
    }

    @IsTest
    static void unlinkedStoryCanBeSentToAsana() {
        User me = new User(Id = UserInfo.getUserId());
        System.runAs(me) {
            // Asana User carries edit access to Asana Intake; the request is saved in user mode.
            AsanaSetup.assignPermissionSet('Asana_User', new List<Id>{ me.Id });
        }
        System.runAs(me) {
            AsanaTestFactory.config();
            copado__Project__c project = AsanaTestFactory.insertProject();
            copado__User_Story__c story = AsanaTestFactory.insertStory(project.Id, null, null);

            AsanaStoryTraceController.StoryTrace trace = AsanaStoryTraceController.getTrace(story.Id);
            Assert.isFalse(trace.linked);
            Assert.areEqual(AsanaStoryTraceController.NOT_LINKED, trace.state);
            Assert.isTrue(trace.canSendToAsana);

            String message = AsanaStoryTraceController.sendToAsana(story.Id);

            Assert.isTrue(message.startsWith('Requested'), message);
            Assert.areEqual(
                AsanaStoryTraceController.INTAKE_REQUESTED,
                [SELECT Asana_Intake__c FROM copado__User_Story__c WHERE Id = :story.Id].Asana_Intake__c
            );
            Assert.areEqual(AsanaStoryTraceController.REQUESTED, AsanaStoryTraceController.getTrace(story.Id).state);
        }
    }

    @IsTest
    static void sendToAsanaNeedsAnIntakeProjectAndNoTask() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.intakeProjectGid = null;
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c unlinked = AsanaTestFactory.insertStory(project.Id, null, null);
        copado__User_Story__c linked = AsanaTestFactory.insertStory(project.Id, TASK, null);

        assertRefused(new SendCall(unlinked.Id), 'intake project');
        cfg.intakeProjectGid = AsanaTestFactory.INTAKE_GID;
        assertRefused(new SendCall(linked.Id), 'already has an Asana task');
    }

    @IsTest
    static void syncNowStartsARefreshForUsersWhoMaySend() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        AsanaStoryTraceController.canSendOverride = true;

        Test.startTest();
        String message = AsanaStoryTraceController.syncNow(story.Id);
        Assert.areEqual(1, Limits.getQueueableJobs());
        Test.stopTest();

        Assert.isTrue(message.startsWith('Syncing'), message);
    }

    @IsTest
    static void syncNowRequeuesAFailedSendForOtherUsers() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        insert new Asana_Outbox__c(
            Record_Key__c = String.valueOf(story.Id),
            User_Story__c = story.Id,
            Changed_Fields__c = 'copado__Status__c',
            Status__c = AsanaOutbox.FAILED,
            Attempts__c = 8,
            Next_Attempt_At__c = Datetime.now()
        );
        AsanaStoryTraceController.canSendOverride = false;

        String message = AsanaStoryTraceController.syncNow(story.Id);

        Assert.isTrue(message.startsWith('Queued'), message);
        Asana_Outbox__c row = [SELECT Status__c, Attempts__c, Changed_Fields__c FROM Asana_Outbox__c];
        Assert.areEqual(AsanaOutbox.PENDING, row.Status__c);
        Assert.areEqual(0, row.Attempts__c);
        Assert.isTrue(row.Changed_Fields__c.contains('copado__Status__c'), row.Changed_Fields__c);
    }

    @IsTest
    static void syncNowNeedsALinkedStoryAndTheSyncOn() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c unlinked = AsanaTestFactory.insertStory(project.Id, null, null);
        copado__User_Story__c linked = AsanaTestFactory.insertStory(project.Id, TASK, null);

        assertRefused(new SyncCall(unlinked.Id), 'not linked');
        cfg.syncEnabled = false;
        assertRefused(new SyncCall(linked.Id), 'Sync is off');
        assertRefused(new TraceCall(UserInfo.getUserId()), 'could not be read');
    }

    @IsTest
    static void refreshJobAppliesTheTaskToItsStory() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, AsanaTestFactory.SECTION_DOING, false);
        node.put('name', 'Renamed in Asana');
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/tasks/' + TASK, 200, AsanaTestFactory.data(node))
        );

        Test.startTest();
        new AsanaTaskRefreshJob(TASK, AsanaTestFactory.PROJECT_GID).execute(null);
        Test.stopTest();

        Assert.areEqual(
            'Renamed in Asana',
            [SELECT copado__User_Story_Title__c FROM copado__User_Story__c WHERE Id = :story.Id]
            .copado__User_Story_Title__c
        );
    }

    @IsTest
    static void refreshJobSaysWhenTheStoryIsCurrent() {
        AsanaTestFactory.config();
        copado__User_Story__c story = linkedStory();
        story.Asana_Modified_At__c = AsanaTestFactory.MODIFIED_AT;
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply(
                    'GET',
                    '^/tasks/' + TASK,
                    200,
                    AsanaTestFactory.data(AsanaTestFactory.taskNode(TASK, AsanaTestFactory.SECTION_DOING, false))
                )
        );

        Test.startTest();
        new AsanaTaskRefreshJob(TASK, null).execute(null); // no project given: found from the task
        Test.stopTest();

        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SKIPPED));
    }

    @IsTest
    static void refreshJobDoesNothingWhileSyncIsOff() {
        AsanaTestFactory.config().syncEnabled = false;
        new AsanaTaskRefreshJob(TASK, null).execute(null);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c]);
    }

    @IsTest
    static void refreshJobLogsWhenAsanaFails() {
        AsanaTestFactory.config();
        linkedStory();
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/tasks/', 404, AsanaTestFactory.error('Unknown object'))
        );

        Test.startTest();
        new AsanaTaskRefreshJob(TASK, null).execute(null);
        Test.stopTest();

        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
    }

    @IsTest
    static void formatsAsanaTimestamps() {
        Assert.isNull(AsanaStoryTraceController.formatIso(null));
        Assert.areEqual('garbage', AsanaStoryTraceController.formatIso('garbage'));
        Assert.areEqual(
            Datetime.newInstanceGmt(2026, 10, 7, 9, 10, 55).format(),
            AsanaStoryTraceController.formatIso('2026-10-07T09:10:55.123Z')
        );
    }

    // ------------------------------------------------------------------ helpers

    private static copado__User_Story__c linkedStory() {
        copado__Project__c project = AsanaTestFactory.insertProject();
        copado__User_Story__c story = AsanaTestFactory.insertStory(project.Id, TASK, null);
        story.Asana_Last_Synced__c = Datetime.now();
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;
        return story;
    }

    private interface Call {
        void run();
    }

    private class SendCall implements Call {
        private Id recordId;
        SendCall(Id recordId) {
            this.recordId = recordId;
        }
        public void run() {
            AsanaStoryTraceController.sendToAsana(recordId);
        }
    }

    private class SyncCall implements Call {
        private Id recordId;
        SyncCall(Id recordId) {
            this.recordId = recordId;
        }
        public void run() {
            AsanaStoryTraceController.syncNow(recordId);
        }
    }

    private class TraceCall implements Call {
        private Id recordId;
        TraceCall(Id recordId) {
            this.recordId = recordId;
        }
        public void run() {
            AsanaStoryTraceController.getTrace(recordId);
        }
    }

    private static void assertRefused(Call call, String expected) {
        try {
            call.run();
            Assert.fail('expected a refusal mentioning: ' + expected);
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
    }
}
