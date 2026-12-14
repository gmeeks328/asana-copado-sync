@IsTest
private class AsanaTaskSyncTest {
    private static final String PROJECT = AsanaTestFactory.PROJECT_GID;
    private static final String TASK = AsanaTestFactory.TASK_GID;
    private static final String TODO = AsanaTestFactory.SECTION_TODO;
    private static final String DOING = AsanaTestFactory.SECTION_DOING;

    @TestSetup
    static void setup() {
        AsanaTestFactory.insertProject();
    }

    @IsTest
    static void createsAStoryFromANewTask() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);

        AsanaTaskSync.Result result = apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        copado__User_Story__c story = story(TASK);
        Assert.areEqual(1, result.created);
        Assert.areEqual('Checkout flow', story.copado__User_Story_Title__c);
        Assert.areEqual(statuses[1], story.copado__Status__c);
        Assert.areEqual(projectId(), story.copado__Project__c);
        Assert.areEqual(matchedUserId(), story.copado__Developer__c);
        Assert.isTrue(
            story.copado__Functional_Specifications__c.contains('<b>I want</b>'),
            story.copado__Functional_Specifications__c
        );
        Assert.areEqual(PROJECT, story.Asana_Project_Gid__c);
        Assert.areEqual(AsanaTestFactory.MODIFIED_AT, story.Asana_Modified_At__c);
        Assert.areEqual('https://app.asana.com/0/' + PROJECT + '/' + TASK, story.Asana_URL__c);
        Assert.areEqual('Linked', story.Asana_Intake__c);
        Assert.areEqual(
            AsanaSyncConfig.statusKey(DOING, false),
            story.Asana_Status_Key__c,
            'remembers Asana\'s status'
        );
        Assert.isNotNull(story.Asana_Last_Synced__c);
        Assert.areEqual(
            new Set<String>{ AsanaOutbox.ATTACH },
            result.outbound.get(story.Id),
            'the story link goes on the task'
        );
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c], 'the caller records the sends');
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
    }

    @IsTest
    static void skipsATaskThatHasNotChanged() {
        AsanaTestFactory.config();
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            projectId(),
            TASK,
            AsanaTestFactory.statusValues(4)[0]
        );
        story.Asana_Modified_At__c = AsanaTestFactory.MODIFIED_AT;
        update story;
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, DOING, false);
        node.put('name', 'Renamed');

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, PROJECT);

        Assert.areEqual(1, result.skipped);
        Assert.areEqual('Checkout flow', story(TASK).copado__User_Story_Title__c);
    }

    @IsTest
    static void updatesALinkedStoryAndRefreshesTheLinkWhenTheStatusChanges() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]);
        rememberAsanaStatus(story, TODO);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, DOING, false);
        node.put('name', 'Checkout flow v2');

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(1, result.updated);
        Assert.areEqual('Checkout flow v2', updated.copado__User_Story_Title__c);
        Assert.areEqual(statuses[1], updated.copado__Status__c);
        Assert.areEqual(AsanaTestFactory.MODIFIED_AT, updated.Asana_Modified_At__c);
        Assert.areEqual(
            new Set<String>{ AsanaOutbox.LINK },
            result.outbound.get(story.Id),
            '"US-... · status" is rewritten'
        );
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Outbox__c], 'the sync\'s own write is not echoed back');
        String message = onlyLogMessage();
        Assert.isTrue(message.contains('task name') && message.contains('status'), message);
    }

    @IsTest
    static void countsAnEchoOfItsOwnWriteAsUnchanged() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, TODO, false);
        story.copado__Developer__c = matchedUserId();
        story.copado__Functional_Specifications__c = AsanaRichText.fromAsana((String) node.get('html_notes'));
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, PROJECT);

        Assert.areEqual(1, result.unchanged);
        Assert.areEqual(0, result.updated);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c], 'nothing to report');
        Assert.areEqual(
            AsanaTestFactory.MODIFIED_AT,
            story(TASK).Asana_Modified_At__c,
            'but the task is marked as seen'
        );
    }

    @IsTest
    static void keepsAFinerCopadoStatus() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[3]);

        AsanaTaskSync.Result result = apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        Assert.areEqual(statuses[3], story(TASK).copado__Status__c, 'it already sends the task to Doing');
        Assert.isFalse(result.outbound.containsKey(story.Id));
        Assert.areEqual(AsanaSyncConfig.statusKey(DOING, false), story(TASK).Asana_Status_Key__c);
    }

    @IsTest
    static void keepsAnyCopadoStatusWhileAsanaHasNotChangedItsStatus() {
        AsanaTestFactory.config();
        String unmapped = AsanaTestFactory.statusValues(5)[4];
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, unmapped);
        rememberAsanaStatus(story, DOING);
        // The sync's own "Copado Story" write changed the task's modified_at, and nothing else.
        AsanaTaskSync.Result result = apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(unmapped, updated.copado__Status__c, 'a status with no mapping is not reverted');
        Assert.areEqual(AsanaTestFactory.MODIFIED_AT, updated.Asana_Modified_At__c);
        Assert.isFalse(result.outbound.containsKey(story.Id), 'the status did not change: nothing to send back');
        String message = onlyLogMessage();
        Assert.isFalse(message.contains('status'), message);
    }

    @IsTest
    static void aStatusChangedInAsanaStillWins() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(5);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[4]);
        rememberAsanaStatus(story, TODO);

        AsanaTaskSync.Result result = apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(statuses[1], updated.copado__Status__c, 'the task moved to Doing in Asana');
        Assert.areEqual(AsanaSyncConfig.statusKey(DOING, false), updated.Asana_Status_Key__c);
        Assert.areEqual(new Set<String>{ AsanaOutbox.LINK }, result.outbound.get(story.Id));
    }

    @IsTest
    static void aStoryThatHasNotRecordedAsanasStatusKeepsItsOwn() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]); // e.g. adopted

        apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(statuses[0], updated.copado__Status__c, 'Copado\'s values won when the task was linked');
        Assert.areEqual(AsanaSyncConfig.statusKey(DOING, false), updated.Asana_Status_Key__c, 'and now it knows');
    }

    @IsTest
    static void completingATaskInAsanaIsAStatusChange() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(5);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[4]);
        rememberAsanaStatus(story, DOING);

        apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, true) }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(statuses[2], updated.copado__Status__c);
        Assert.areEqual(AsanaSyncConfig.statusKey(DOING, true), updated.Asana_Status_Key__c);
    }

    @IsTest
    static void anUnmappedAsanaStatusIsReportedOnce() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        rememberAsanaStatus(AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]), TODO);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, '2000000000000099', false);
        Map<String, Object> membership = (Map<String, Object>) ((List<Object>) node.get('memberships'))[0];
        ((Map<String, Object>) membership.get('section')).put('name', 'Icebox');

        apply(new List<Object>{ node }, PROJECT);
        Assert.isTrue(onlyLogMessage().contains('"Icebox" has no status mapping'), onlyLogMessage());
        delete [SELECT Id FROM Asana_Sync_Log__c];
        node.put('modified_at', '2026-10-03T12:00:00.000Z');
        apply(new List<Object>{ node }, PROJECT);

        Assert.areEqual(statuses[0], story(TASK).copado__Status__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c], 'the task is still where it was');
    }

    @IsTest
    static void aCompletedTaskTakesTheCompletingStatus() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        rememberAsanaStatus(AsanaTestFactory.insertStory(projectId(), TASK, statuses[1]), DOING);

        apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, true) }, PROJECT);

        Assert.areEqual(statuses[2], story(TASK).copado__Status__c);
    }

    @IsTest
    static void leavesAFieldWithAPendingCopadoChangeAlone() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]);
        rememberAsanaStatus(story, TODO);
        insertOutboxRow(story.Id, AsanaOutbox.PENDING);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, DOING, false);
        node.put('name', 'Checkout flow v2');

        apply(new List<Object>{ node }, PROJECT);

        copado__User_Story__c updated = story(TASK);
        Assert.areEqual(statuses[0], updated.copado__Status__c, 'Copado\'s change is newer and on its way');
        Assert.areEqual('Checkout flow v2', updated.copado__User_Story_Title__c, 'other fields still update');
        Assert.isTrue(onlyLogMessage().contains('kept'), onlyLogMessage());
    }

    @IsTest
    static void aFailedCopadoChangeNoLongerProtectsTheField() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[0]);
        rememberAsanaStatus(story, TODO);
        insertOutboxRow(story.Id, AsanaOutbox.FAILED);

        apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, DOING, false) }, PROJECT);

        Assert.areEqual(statuses[1], story(TASK).copado__Status__c);
    }

    @IsTest
    static void adoptsAnIntakeTaskAndRoutesItToItsProject() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), null, statuses[0]);

        AsanaTaskSync.Result result = apply(
            new List<Object>{ AsanaTestFactory.intakeNode(TASK, story.Name) },
            AsanaTestFactory.INTAKE_GID
        );

        copado__User_Story__c adopted = story(TASK);
        Assert.areEqual(1, result.adopted);
        Assert.areEqual(story.Id, adopted.Id);
        Assert.areEqual('Checkout flow', adopted.copado__User_Story_Title__c, 'adoption leaves the story as it is');
        Assert.areEqual(statuses[0], adopted.copado__Status__c);
        Assert.areEqual(PROJECT, adopted.Asana_Project_Gid__c, 'headed for the project mapped to its Copado project');
        Assert.areEqual('Linked', adopted.Asana_Intake__c);
        Assert.areEqual(
            new Set<String>{
                'copado__User_Story_Title__c',
                'copado__Status__c',
                'copado__Developer__c',
                AsanaOutbox.LINK,
                AsanaOutbox.ATTACH,
                AsanaOutbox.ROUTE
            },
            result.outbound.get(story.Id)
        );
        Assert.areEqual(1, [SELECT COUNT() FROM copado__User_Story__c], 'no duplicate story');
    }

    @IsTest
    static void anIntakeTaskCanNameItsStoryInItsName() {
        AsanaTestFactory.config();
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), null, null);
        Map<String, Object> node = AsanaTestFactory.intakeNode(TASK, null);
        node.put('name', story.Name + ' Checkout flow');
        node.put('custom_fields', new List<Object>());

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, AsanaTestFactory.INTAKE_GID);

        Assert.areEqual(1, result.adopted);
        Assert.areEqual(story.Id, story(TASK).Id);
    }

    @IsTest
    static void aProjectTaskNamedLikeAStoryIsNotAdoptedByItsName() {
        AsanaTestFactory.config();
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), null, null);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, TODO, false);
        node.put('name', story.Name + ' Checkout flow');

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, PROJECT);

        Assert.areEqual(0, result.adopted, 'only intake tasks are matched by name');
        Assert.areEqual(1, result.created);
    }

    @IsTest
    static void anIntakeTaskWithoutAMappedHomeStaysInIntake() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.projects[0].copadoProjectName = 'Another Copado Project';
        copado__User_Story__c story = AsanaTestFactory.insertStory(
            projectId(),
            null,
            AsanaTestFactory.statusValues(4)[0]
        );

        AsanaTaskSync.Result result = apply(
            new List<Object>{ AsanaTestFactory.intakeNode(TASK, story.Name) },
            AsanaTestFactory.INTAKE_GID
        );

        Assert.areEqual(1, result.adopted);
        Assert.areEqual(AsanaTestFactory.INTAKE_GID, story(TASK).Asana_Project_Gid__c);
        Assert.isFalse(result.outbound.get(story.Id).contains(AsanaOutbox.ROUTE));
        Assert.isTrue(onlyLogMessage().contains('stays in the intake project'), onlyLogMessage());
    }

    @IsTest
    static void adoptsATaskInAMappedProjectThatNamesItsStory() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), null, statuses[0]);
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, DOING, false);
        node.put('custom_fields', new List<Object>{ AsanaTestFactory.storyField(story.Name + ' · ' + statuses[0]) });

        AsanaTaskSync.Result result = apply(new List<Object>{ node }, PROJECT);

        Assert.areEqual(1, result.adopted);
        Assert.areEqual(0, result.created);
        Assert.isFalse(result.outbound.get(story.Id).contains(AsanaOutbox.ROUTE));
        Assert.areEqual(PROJECT, story(TASK).Asana_Project_Gid__c);
        Assert.areEqual(statuses[0], story(TASK).copado__Status__c, 'Copado\'s values win on adoption');
    }

    @IsTest
    static void neverLinksAMissingOrAlreadyLinkedStory() {
        AsanaTestFactory.config();
        copado__User_Story__c linked = AsanaTestFactory.insertStory(
            projectId(),
            '4000000000000009',
            AsanaTestFactory.statusValues(4)[0]
        );
        Map<String, Object> missing = AsanaTestFactory.taskNode('4000000000000002', TODO, false);
        missing.put('custom_fields', new List<Object>{ AsanaTestFactory.storyField('US-9999999') });
        Map<String, Object> second = AsanaTestFactory.taskNode('4000000000000003', TODO, false);
        second.put('custom_fields', new List<Object>{ AsanaTestFactory.storyField(linked.Name) });

        AsanaTaskSync.Result result = apply(new List<Object>{ missing, second }, PROJECT);

        Assert.areEqual(2, result.skipped);
        Assert.areEqual(1, [SELECT COUNT() FROM copado__User_Story__c]);
        Assert.areEqual('4000000000000009', [SELECT Asana_Task_Gid__c FROM copado__User_Story__c].Asana_Task_Gid__c);
        Assert.areEqual(2, AsanaTestFactory.logCount(AsanaSyncLogger.SKIPPED));
    }

    @IsTest
    static void ignoresSubtasksAndIntakeTasksThatNameNoStory() {
        AsanaTestFactory.config();
        Map<String, Object> subtask = AsanaTestFactory.taskNode('4000000000000002', TODO, false);
        subtask.put('parent', new Map<String, Object>{ 'gid' => TASK });

        AsanaTaskSync.Result inProject = apply(new List<Object>{ subtask }, PROJECT);
        AsanaTaskSync.Result inIntake = apply(
            new List<Object>{ AsanaTestFactory.intakeNode('4000000000000003', null) },
            AsanaTestFactory.INTAKE_GID
        );

        Assert.areEqual(1, inProject.skipped);
        Assert.areEqual(1, inIntake.skipped);
        Assert.areEqual(0, [SELECT COUNT() FROM copado__User_Story__c]);
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c]);
        Assert.areEqual(0, new AsanaTaskSync(AsanaSyncLogger.POLL).apply(new List<AsanaTask>(), PROJECT).skipped);
    }

    @IsTest
    static void reportsAMissingCopadoProject() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.projects[0].copadoProjectName = 'No Such Copado Project';

        AsanaTaskSync.Result result = apply(new List<Object>{ AsanaTestFactory.taskNode(TASK, TODO, false) }, PROJECT);

        Assert.areEqual(1, result.skipped);
        Assert.areEqual(0, [SELECT COUNT() FROM copado__User_Story__c]);
        Assert.isTrue(onlyLogMessage().contains('No Such Copado Project'), onlyLogMessage());
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
    }

    @IsTest
    static void notesWhatItCouldNotMatch() {
        AsanaTestFactory.config();
        Map<String, Object> node = AsanaTestFactory.taskNode(TASK, '2000000000000099', false);
        ((Map<String, Object>) node.get('assignee')).put('email', 'nobody.asana-sync-test@example.com');
        Map<String, Object> membership = (Map<String, Object>) ((List<Object>) node.get('memberships'))[0];
        ((Map<String, Object>) membership.get('section')).put('name', 'Icebox');

        apply(new List<Object>{ node }, PROJECT);

        Assert.isNull(story(TASK).copado__Developer__c);
        String message = onlyLogMessage();
        Assert.isTrue(message.contains('No active Salesforce user'), message);
        Assert.isTrue(message.contains('"Icebox" has no status mapping'), message);
    }

    @IsTest
    static void findsCopadoValuesThatNeverReachedAsana() {
        AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        copado__User_Story__c story = AsanaTestFactory.insertStory(projectId(), TASK, statuses[3]);
        story.copado__User_Story_Title__c = 'Renamed in Copado';
        story.copado__Developer__c = matchedUserId();
        story.Asana_Modified_At__c = AsanaTestFactory.MODIFIED_AT;
        // Asana's status has not changed either, but Copado's sends the task elsewhere.
        story.Asana_Status_Key__c = AsanaSyncConfig.statusKey(TODO, false);
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;
        AsanaTestFactory.insertStory(projectId(), '4000000000000002', statuses[0]);
        List<AsanaTask> tasks = AsanaTask.fromList(
            new List<Object>{
                AsanaTestFactory.taskNode(TASK, TODO, false),
                AsanaTestFactory.taskNode('4000000000000002', DOING, false)
            }
        );

        Map<Id, Set<String>> ahead = new AsanaTaskSync(AsanaSyncLogger.NIGHTLY).copadoAhead(tasks, PROJECT);
        AsanaSyncLogger.flush();

        Assert.areEqual(new Set<Id>{ story.Id }, ahead.keySet(), 'a task that changed in Asana is apply()\'s job');
        Assert.areEqual(new Set<String>{ 'copado__User_Story_Title__c', 'copado__Status__c' }, ahead.get(story.Id));
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
        Assert.isTrue(new AsanaTaskSync(AsanaSyncLogger.NIGHTLY).copadoAhead(null, PROJECT).isEmpty());
    }

    @IsTest
    static void comparesStringsExactly() {
        Assert.isFalse(AsanaTaskSync.sameValue('Checkout', 'checkout'));
        Assert.isTrue(AsanaTaskSync.sameValue('Checkout', 'Checkout'));
        Assert.isTrue(AsanaTaskSync.sameValue(null, null));
        Assert.isFalse(AsanaTaskSync.sameValue(null, ''));
        Assert.isTrue(AsanaTaskSync.sameValue(Date.newInstance(2026, 1, 1), Date.newInstance(2026, 1, 1)));
    }

    private static AsanaTaskSync.Result apply(List<Object> nodes, String projectGid) {
        AsanaTaskSync.Result result = new AsanaTaskSync(AsanaSyncLogger.POLL)
            .apply(AsanaTask.fromList(nodes), projectGid);
        AsanaSyncLogger.flush();
        return result;
    }

    private static copado__User_Story__c story(String taskGid) {
        return [
            SELECT
                Id,
                Name,
                copado__User_Story_Title__c,
                copado__Status__c,
                copado__Project__c,
                copado__Developer__c,
                copado__Functional_Specifications__c,
                Asana_Task_Gid__c,
                Asana_Project_Gid__c,
                Asana_URL__c,
                Asana_Modified_At__c,
                Asana_Intake__c,
                Asana_Status_Key__c,
                Asana_Last_Synced__c
            FROM copado__User_Story__c
            WHERE Asana_Task_Gid__c = :taskGid
        ];
    }

    /** The story last agreed with Asana when the task was in this section (not completed). */
    private static void rememberAsanaStatus(copado__User_Story__c story, String sectionGid) {
        story.Asana_Status_Key__c = AsanaSyncConfig.statusKey(sectionGid, false);
        AsanaSyncContext.inboundInProgress = true;
        update story;
        AsanaSyncContext.inboundInProgress = false;
    }

    private static Id projectId() {
        return [SELECT Id FROM copado__Project__c WHERE Name = :AsanaTestFactory.PROJECT_NAME].Id;
    }

    /** The user the sync matches to the test assignee's email (the oldest active user with it). */
    private static Id matchedUserId() {
        String email = UserInfo.getUserEmail();
        return [SELECT Id FROM User WHERE IsActive = TRUE AND Email = :email ORDER BY CreatedDate LIMIT 1].Id;
    }

    private static String onlyLogMessage() {
        return [SELECT Message__c FROM Asana_Sync_Log__c].Message__c;
    }

    private static void insertOutboxRow(Id storyId, String status) {
        insert new Asana_Outbox__c(
            Record_Key__c = storyId,
            User_Story__c = storyId,
            Changed_Fields__c = 'copado__Status__c',
            Status__c = status,
            Attempts__c = 0,
            Next_Attempt_At__c = Datetime.now(),
            Version__c = 1
        );
    }
}
