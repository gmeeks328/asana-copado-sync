@IsTest
private class AsanaPlanningTest {
    private static final String TASK = AsanaTestFactory.TASK_GID;
    private static final String PROJECT = AsanaTestFactory.PROJECT_GID;
    private static final String OPTION = AsanaTestFactory.OPTION_GID;

    @TestSetup
    static void setup() {
        AsanaTestFactory.config();
        copado__Project__c project = AsanaTestFactory.insertProject();
        AsanaTestFactory.insertStory(project.Id, TASK, AsanaTestFactory.statusValues(4)[0]);
    }

    private static Id projectId() {
        return [SELECT Id FROM copado__Project__c WHERE Name = :AsanaTestFactory.PROJECT_NAME].Id;
    }

    private static copado__User_Story__c story() {
        return [
            SELECT Id, copado__Sprint__c, copado__Release__c, Asana_Modified_At__c
            FROM copado__User_Story__c
            WHERE Asana_Task_Gid__c = :TASK
        ];
    }

    private static List<copado__Sprint__c> sprints() {
        return [
            SELECT Id, Name, Asana_Option_Gid__c, copado__Project__c, Asana_Last_Synced__c
            FROM copado__Sprint__c
            ORDER BY CreatedDate, Name
        ];
    }

    private static AsanaTaskSync.Result apply(List<Object> nodes) {
        AsanaTaskSync.Result result = new AsanaTaskSync(AsanaSyncLogger.POLL).apply(AsanaTask.fromList(nodes), PROJECT);
        AsanaSyncLogger.flush();
        return result;
    }

    private static void setSprint(Id sprintId) {
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = story().Id, copado__Sprint__c = sprintId);
        AsanaSyncContext.inboundInProgress = false;
    }

    private static Integer sprintOutboxRows() {
        Integer count = 0;
        for (Asana_Outbox__c row : [SELECT Record_Key__c FROM Asana_Outbox__c]) {
            if (Id.valueOf(row.Record_Key__c).getSObjectType() == copado__Sprint__c.SObjectType) {
                count++;
            }
        }
        return count;
    }

    // ---- Asana -> Copado ----

    @IsTest
    static void aNewOptionCreatesTheSprintInTheStorysProjectAndLinksTheStory() {
        AsanaTestFactory.planningConfig();

        apply(new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, OPTION, 'Sprint 1') });

        List<copado__Sprint__c> all = sprints();
        Assert.areEqual(1, all.size());
        Assert.areEqual('Sprint 1', all[0].Name);
        Assert.areEqual(OPTION, all[0].Asana_Option_Gid__c);
        Assert.areEqual(projectId(), all[0].copado__Project__c);
        Assert.isNotNull(all[0].Asana_Last_Synced__c);
        Assert.areEqual(all[0].Id, story().copado__Sprint__c);
        Assert.areEqual(0, sprintOutboxRows(), 'a sprint made from Asana is not sent back');
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM Asana_Sync_Log__c WHERE User_Story__c = NULL AND Asana_Task_Gid__c = :OPTION],
            'the new sprint is logged, without a story lookup'
        );
    }

    @IsTest
    static void anUnlinkedSprintOfTheSameNameIsLinkedInsteadOfDuplicated() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c existing = AsanaTestFactory.insertSprint(projectId(), 'sprint 1', null);

        apply(new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, OPTION, 'Sprint 1') });

        List<copado__Sprint__c> all = sprints();
        Assert.areEqual(1, all.size());
        Assert.areEqual(existing.Id, all[0].Id);
        Assert.areEqual(OPTION, all[0].Asana_Option_Gid__c);
        Assert.areEqual('sprint 1', all[0].Name, 'linking keeps the Copado name');
        Assert.areEqual(existing.Id, story().copado__Sprint__c);
    }

    @IsTest
    static void anOptionRenamedInAsanaRenamesItsSprint() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c linked = AsanaTestFactory.insertSprint(projectId(), 'Sprint 1', OPTION);
        setSprint(linked.Id);

        apply(new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, OPTION, 'Sprint 1 (Payments)') });

        Assert.areEqual('Sprint 1 (Payments)', sprints()[0].Name);
        Assert.areEqual(linked.Id, story().copado__Sprint__c);
        Assert.areEqual(0, sprintOutboxRows());
    }

    @IsTest
    static void aRenameWaitingToReachAsanaIsNotUndone() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c linked = AsanaTestFactory.insertSprint(projectId(), 'Sprint 1b', OPTION);
        setSprint(linked.Id);
        AsanaOutbox.record(new Map<Id, Set<String>>{ linked.Id => new Set<String>{ 'Name' } });

        apply(new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, OPTION, 'Sprint 1') });

        Assert.areEqual('Sprint 1b', sprints()[0].Name);
    }

    @IsTest
    static void anEmptyFieldClearsTheSprintAndAMissingFieldLeavesIt() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c linked = AsanaTestFactory.insertSprint(projectId(), 'Sprint 1', OPTION);
        setSprint(linked.Id);

        apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, AsanaTestFactory.SECTION_TODO, false) });
        Assert.areEqual(linked.Id, story().copado__Sprint__c, 'the field is not on the task: nothing to read');

        Map<String, Object> node = AsanaTestFactory.sprintTaskNode(TASK, null, null);
        node.put('modified_at', '2026-10-03T12:00:00.000Z');
        apply(new List<Object>{ node });
        Assert.isNull(story().copado__Sprint__c);
    }

    @IsTest
    static void aNewStoryFromAsanaGetsItsSprintAndTwoTasksShareOneNewSprint() {
        AsanaTestFactory.planningConfig();
        delete [SELECT Id FROM copado__User_Story__c];

        apply(
            new List<Object>{
                AsanaTestFactory.sprintTaskNode('4000000000000011', OPTION, 'Sprint 7'),
                AsanaTestFactory.sprintTaskNode('4000000000000012', OPTION, 'Sprint 7')
            }
        );

        List<copado__Sprint__c> all = sprints();
        Assert.areEqual(1, all.size());
        for (copado__User_Story__c s : [SELECT copado__Sprint__c FROM copado__User_Story__c]) {
            Assert.areEqual(all[0].Id, s.copado__Sprint__c);
        }
        Assert.areEqual(2, [SELECT COUNT() FROM copado__User_Story__c]);
    }

    @IsTest
    static void aStoryWithoutAProjectIsSkippedWithANote() {
        AsanaTestFactory.planningConfig();
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = story().Id, copado__Project__c = null);
        AsanaSyncContext.inboundInProgress = false;

        apply(new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, OPTION, 'Sprint 1') });

        Assert.areEqual(0, sprints().size());
        Boolean noted = false;
        for (Asana_Sync_Log__c log : [SELECT Message__c FROM Asana_Sync_Log__c]) {
            noted = noted || log.Message__c.contains('has no Copado project');
        }
        Assert.isTrue(noted);
    }

    @IsTest
    static void aSprintChangedInCopadoThatNeverReachedAsanaIsQueued() {
        AsanaTestFactory.planningConfig();
        copado__Sprint__c inAsana = AsanaTestFactory.insertSprint(projectId(), 'Sprint 1', OPTION);
        copado__Sprint__c inCopado = AsanaTestFactory.insertSprint(
            projectId(),
            'Sprint 2',
            AsanaTestFactory.OTHER_OPTION_GID
        );
        setSprint(inCopado.Id);
        AsanaSyncContext.inboundInProgress = true;
        update new copado__User_Story__c(Id = story().Id, Asana_Modified_At__c = AsanaTestFactory.MODIFIED_AT);
        AsanaSyncContext.inboundInProgress = false;

        Map<Id, Set<String>> ahead = new AsanaTaskSync(AsanaSyncLogger.NIGHTLY)
            .copadoAhead(
                AsanaTask.fromList(
                    new List<Object>{ AsanaTestFactory.sprintTaskNode(TASK, inAsana.Asana_Option_Gid__c, 'Sprint 1') }
                ),
                PROJECT
            );

        Assert.isTrue(ahead.get(story().Id).contains('copado__Sprint__c'));
        Assert.areEqual(2, sprints().size(), 'comparing never creates records');
    }

    // ---- trigger -> outbox ----

    @IsTest
    static void newAndRenamedSprintsOfMappedProjectsAreQueued() {
        AsanaTestFactory.planningConfig();
        AsanaSyncContext.canSendOverride = false;
        copado__Sprint__c sprint = new copado__Sprint__c(Name = 'Sprint 9');
        sprint.put('copado__Project__c', projectId());
        insert sprint;

        Asana_Outbox__c row = [SELECT Record_Key__c, User_Story__c, Changed_Fields__c FROM Asana_Outbox__c];
        Assert.areEqual(String.valueOf(sprint.Id), row.Record_Key__c);
        Assert.isNull(row.User_Story__c);
        Assert.areEqual(AsanaPlanning.CREATE, row.Changed_Fields__c);
        Assert.isFalse(AsanaOutbox.drainRequested, 'without Asana_Send the next poll sends it');

        delete row;
        sprint.Name = 'Sprint 9 (renamed)';
        update sprint;
        Assert.areEqual('Name', [SELECT Changed_Fields__c FROM Asana_Outbox__c].Changed_Fields__c);
    }

    @IsTest
    static void sprintsAreNotQueuedWithoutAMappingOrAMappedProject() {
        AsanaTestFactory.config(); // no planning mapping
        copado__Sprint__c sprint = new copado__Sprint__c(Name = 'Unmapped');
        sprint.put('copado__Project__c', projectId());
        insert sprint;
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c]);

        AsanaTestFactory.planningConfig();
        insert new copado__Sprint__c(Name = 'No project');
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c]);
    }

    @IsTest
    static void releasesAreQueuedToo() {
        AsanaTestFactory.planningConfig();
        AsanaSyncContext.canSendOverride = false;
        copado__Release__c release = new copado__Release__c(Name = 'Winter');
        release.put('copado__Project__c', projectId());
        insert release;
        Assert.areEqual(String.valueOf(release.Id), [SELECT Record_Key__c FROM Asana_Outbox__c].Record_Key__c);
    }

    // ---- nightly ----

    @IsTest
    static void theNightlyCheckRenamesLinksAndQueuesSprints() {
        AsanaTestFactory.planningConfig();
        Id project = projectId();
        copado__Sprint__c renamed = AsanaTestFactory.insertSprint(project, 'Old name', OPTION);
        copado__Sprint__c sameName = AsanaTestFactory.insertSprint(project, 'Sprint 2', null);
        copado__Sprint__c missing = AsanaTestFactory.insertSprint(project, 'Sprint 3', null);
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/custom_fields/' + AsanaTestFactory.SPRINT_FIELD_GID,
                200,
                AsanaTestFactory.fieldOptions(
                    new List<List<Object>>{
                        new List<Object>{ OPTION, 'New name', true },
                        new List<Object>{ AsanaTestFactory.OTHER_OPTION_GID, 'SPRINT 2', false }
                    }
                )
            )
            .reply(
                'GET',
                '^/custom_fields/' + AsanaTestFactory.RELEASE_FIELD_GID,
                200,
                AsanaTestFactory.fieldOptions(new List<List<Object>>())
            )
            .reply('GET', '^/tasks', 200, AsanaTestFactory.page(new List<Object>(), null));
        Test.setMock(HttpCalloutMock.class, mock);

        AsanaNightlyCheck job = new AsanaNightlyCheck();
        Test.startTest();
        job.execute(null);
        Test.stopTest();

        Map<Id, copado__Sprint__c> byId = new Map<Id, copado__Sprint__c>(sprints());
        Assert.areEqual('New name', byId.get(renamed.Id).Name);
        Assert.areEqual(AsanaTestFactory.OTHER_OPTION_GID, byId.get(sameName.Id).Asana_Option_Gid__c);
        Assert.areEqual(
            AsanaPlanning.CREATE,
            [SELECT Changed_Fields__c FROM Asana_Outbox__c WHERE Record_Key__c = :missing.Id].Changed_Fields__c
        );
        Assert.areEqual(1, [SELECT COUNT() FROM Asana_Outbox__c], 'the renames are not sent back');
        Assert.isTrue(job.planningChecked);
        Assert.areEqual(0, mock.sent('GET', '/tasks').size(), 'task pages run in the next job');

        job.projectIndex = 1; // past the only project: straight to the summary
        job.execute(null);
        String summary;
        for (Asana_Sync_Log__c log : [SELECT Message__c FROM Asana_Sync_Log__c]) {
            if (log.Message__c.startsWith('Nightly check:')) {
                summary = log.Message__c;
            }
        }
        Assert.isTrue(summary.contains('3 Copado sprint(s) or release(s) synced'), summary);
    }

    // ---- helpers ----

    @IsTest
    static void onlySprintAndReleaseLookupsArePlanningFields() {
        Assert.isTrue(AsanaPlanning.isPlanningField(copado__User_Story__c.copado__Sprint__c.getDescribe()));
        Assert.isTrue(AsanaPlanning.isPlanningField(copado__User_Story__c.copado__Release__c.getDescribe()));
        Assert.isFalse(AsanaPlanning.isPlanningField(copado__User_Story__c.copado__Developer__c.getDescribe()));
        Assert.isFalse(AsanaPlanning.isPlanningField(copado__User_Story__c.copado__Status__c.getDescribe()));
        Assert.isFalse(AsanaPlanning.isPlanningField(null));
        Assert.areEqual('sprint', AsanaPlanning.noun('copado__sprint__c'));
        Assert.areEqual('release', AsanaPlanning.noun('copado__release__c'));
        Assert.areEqual(2, AsanaPlanning.mappings(AsanaTestFactory.planningConfig()).size());
        Assert.areEqual(0, AsanaPlanning.mappings(AsanaTestFactory.config()).size());
    }

    @IsTest
    static void singleSelectFieldsCanMapToSprintAndRelease() {
        Assert.isTrue(
            AsanaFieldCatalog.isCompatible(
                AsanaFieldCatalog.get(AsanaFieldCatalog.CUSTOM_FIELD),
                'enum',
                copado__User_Story__c.copado__Sprint__c.getDescribe()
            )
        );
        Assert.isFalse(
            AsanaFieldCatalog.isCompatible(
                AsanaFieldCatalog.get(AsanaFieldCatalog.CUSTOM_FIELD),
                'text',
                copado__User_Story__c.copado__Sprint__c.getDescribe()
            )
        );
    }

    @IsTest
    static void logsOfSprintsFillNoLookup() {
        copado__Sprint__c sprint = AsanaTestFactory.insertSprint(projectId(), 'Logged', null);
        AsanaSyncLogger.log(AsanaSyncLogger.POLL, AsanaSyncLogger.SUCCESS, OPTION, sprint.Id, 'Sprint log');
        AsanaSyncLogger.log(AsanaSyncLogger.POLL, AsanaSyncLogger.SUCCESS, TASK, story().Id, 'Story log');
        AsanaSyncLogger.flush();
        Assert.isNull([SELECT User_Story__c FROM Asana_Sync_Log__c WHERE Asana_Task_Gid__c = :OPTION].User_Story__c);
        Assert.areEqual(
            story().Id,
            [SELECT User_Story__c FROM Asana_Sync_Log__c WHERE Asana_Task_Gid__c = :TASK].User_Story__c
        );
    }
}
