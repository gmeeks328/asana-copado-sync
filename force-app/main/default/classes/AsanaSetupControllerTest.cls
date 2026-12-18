@IsTest
private class AsanaSetupControllerTest {
    private static final List<String> STEP_KEYS = new List<String>{
        'admin',
        'connect',
        'workspace',
        'projects',
        'fields',
        'polling',
        'nightly',
        'syncOn',
        'access',
        'intake',
        'instant'
    };

    @IsTest
    static void freshInstallListsEveryStepInOrder() {
        AsanaSetupController.pollingMinutesOverride = new List<Integer>();
        AsanaSetupController.nightlyCheckTimeOverride = '';

        AsanaSetupController.SetupStatus status = AsanaSetupController.getStatus();

        List<String> keys = new List<String>();
        for (AsanaSetupController.Step s : status.steps) {
            keys.add(s.key);
        }
        Assert.areEqual(STEP_KEYS, keys);
        Assert.isFalse(stepNamed(status, 'connect').done);
        Assert.isFalse(stepNamed(status, 'workspace').done);
        Assert.isFalse(stepNamed(status, 'polling').done);
        Assert.isFalse(stepNamed(status, 'nightly').done);
        Assert.isFalse(stepNamed(status, 'syncOn').done);
        Assert.isTrue(stepNamed(status, 'access').optional);
        Assert.isTrue(stepNamed(status, 'intake').optional);
        Assert.isTrue(stepNamed(status, 'instant').optional);
        Assert.isFalse(stepNamed(status, 'instant').done);
        Assert.isNull(status.instantSyncSite);
        Assert.isFalse(status.syncEnabled);
        Assert.areEqual(AsanaSetupController.POLLING_INTERVALS, status.pollingIntervals);
    }

    @IsTest
    static void mappingStepsFollowTheConfiguration() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        AsanaSetupController.SetupStatus status = new AsanaSetupController.SetupStatus();

        List<AsanaSetupController.Step> steps = AsanaSetupController.steps(cfg, status);
        Assert.isTrue(steps[3].done, 'every project has its story field and statuses');
        Assert.isTrue(steps[4].done);

        cfg.projects[0].storyFieldGid = null;
        Assert.isFalse(AsanaSetupController.steps(cfg, status)[3].done, 'the story field is missing');
    }

    @IsTest
    static void connectingRemembersTheUserAndPicksTheOnlyWorkspace() {
        AsanaSetupController.saveToken('2/1234567890/abcdef');
        Test.setMock(HttpCalloutMock.class, me(new List<String>{ AsanaTestFactory.WORKSPACE_GID }));

        AsanaSetupController.ConnectionView view = AsanaSetupController.connect();

        Assert.areEqual('Sync Bot', view.name);
        Assert.areEqual(1, view.workspaces.size());
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        Assert.areEqual('Sync Bot', settings.Connected_As__c);
        Assert.areEqual(AsanaTestFactory.WORKSPACE_GID, settings.Workspace_Gid__c);
        Assert.areEqual('Workspace ' + AsanaTestFactory.WORKSPACE_GID, settings.Workspace_Name__c);
    }

    @IsTest
    static void severalWorkspacesAreLeftForTheAdminToChoose() {
        Test.setMock(HttpCalloutMock.class, me(new List<String>{ '9000000000000001', '9000000000000002' }));

        AsanaSetupController.connect();
        Assert.isNull(Asana_Integration_Settings__c.getOrgDefaults().Workspace_Gid__c);
        Test.startTest(); // connect saved the settings; a callout after DML needs a fresh context
        Assert.areEqual(2, AsanaSetupController.getWorkspaces().size());
        Test.stopTest();

        AsanaSetupController.SetupStatus status = AsanaSetupController.setWorkspace('9000000000000002', 'Acme');
        Assert.areEqual('9000000000000002', status.workspaceGid);
        Assert.areEqual('Acme', status.workspaceName);
        Assert.isTrue(stepNamed(status, 'workspace').done);
        Assert.isTrue(stepNamed(status, 'connect').done);
    }

    @IsTest
    static void aRejectedTokenSaysSo() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/users/me', 401, AsanaTestFactory.error('Not Authorized'))
        );
        try {
            AsanaSetupController.connect();
            Assert.fail('connected with a rejected token');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('did not accept the token'), e.getMessage());
            Assert.isTrue(e.getMessage().contains('copied whole'), e.getMessage());
        }
    }

    @IsTest
    static void aRejectedTokenNamesTheNamedCredentialWhenThatIsTheCause() {
        AsanaSetup.calloutOptionsOverride = new AsanaSetup.CalloutOptions(true, false);
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/users/me', 401, AsanaTestFactory.error('Not Authorized'))
        );
        try {
            AsanaSetupController.connect();
            Assert.fail('connected with a named credential that drops the token');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Allow Formulas in HTTP Header'), e.getMessage());
            Assert.isFalse(e.getMessage().contains('did not accept the token'), e.getMessage());
        }
    }

    @IsTest
    static void brokenTokensAndGidsAreRefused() {
        try {
            AsanaSetupController.saveToken('two words');
            Assert.fail('stored a token with a space');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('without spaces'), e.getMessage());
        }
        try {
            AsanaSetupController.setWorkspace('not-a-gid', 'Acme');
            Assert.fail('accepted a bad gid');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('gids are numbers'), e.getMessage());
        }
    }

    @IsTest
    static void intakeProjectCanBeSetAndCleared() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', '/custom_field_settings', 200, AsanaTestFactory.page(new List<Object>(), null))
            .reply(
                'POST',
                '/addCustomFieldSetting',
                200,
                AsanaTestFactory.data(
                    new Map<String, Object>{
                        'custom_field' => new Map<String, Object>{ 'gid' => AsanaTestFactory.STORY_FIELD_GID }
                    }
                )
            );
        Test.setMock(HttpCalloutMock.class, mock);

        AsanaSetupController.SetupStatus status = AsanaSetupController.setIntakeProject(
            AsanaTestFactory.INTAKE_GID,
            'Copado Intake'
        );
        Assert.areEqual(AsanaTestFactory.INTAKE_GID, status.intakeProjectGid);
        Assert.areEqual('Copado Intake', status.intakeProjectName);
        Assert.areEqual(
            AsanaTestFactory.STORY_FIELD_GID,
            Asana_Integration_Settings__c.getOrgDefaults().Intake_Story_Field_Gid__c,
            'remembers the intake project\'s own field, to empty it when a task leaves'
        );
        Assert.isTrue(stepNamed(status, 'intake').done);
        Assert.areEqual(
            1,
            mock.sent('POST', '/projects/' + AsanaTestFactory.INTAKE_GID + '/addCustomFieldSetting').size()
        );

        status = AsanaSetupController.setIntakeProject(null, 'ignored');
        Assert.isNull(status.intakeProjectGid);
        Assert.isNull(status.intakeProjectName);
        Assert.isNull(Asana_Integration_Settings__c.getOrgDefaults().Intake_Story_Field_Gid__c);
    }

    @IsTest
    static void intakeProjectThatCannotBePreparedIsNotSaved() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', '/custom_field_settings', 403, AsanaTestFactory.error('Not a member'))
        );
        try {
            AsanaSetupController.setIntakeProject(AsanaTestFactory.INTAKE_GID, 'Copado Intake');
            Assert.fail('saved an intake project it could not prepare');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Not a member'), e.getMessage());
        }
        Assert.isNull(Asana_Integration_Settings__c.getOrgDefaults().Intake_Project_Gid__c);
    }

    @IsTest
    static void switchesAndSchedules() {
        AsanaSetupController.pollingMinutesOverride = new List<Integer>{ 4, 19, 34, 49 };
        AsanaSetupController.nightlyCheckTimeOverride = '02:25';

        AsanaSetupController.SetupStatus status = AsanaSetupController.setSyncEnabled(true);
        Assert.isTrue(status.syncEnabled);
        Assert.isTrue(stepNamed(status, 'syncOn').done);
        Assert.areEqual(15, status.pollingIntervalMinutes);
        Assert.areEqual('02:25', status.nightlyCheckTime);
        Assert.isFalse(status.subtasksEnabled);
        Assert.isTrue(AsanaSetupController.setSubtaskSync(true).subtasksEnabled);
        Assert.isTrue(Asana_Integration_Settings__c.getOrgDefaults().Sync_Subtasks__c);

        // The started jobs run at stopTest against whatever mappings the org has: answer every read
        // with an empty page.
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '.', 200, AsanaTestFactory.page(new List<Object>(), null))
        );
        Test.startTest();
        AsanaSetupController.setPolling(15);
        AsanaSetupController.setNightlyCheck(2, 25);
        Assert.isNotNull(AsanaSetupController.runPollNow());
        Assert.isNotNull(AsanaSetupController.runNightlyCheckNow());
        AsanaSetupController.setPolling(null);
        AsanaSetupController.setNightlyCheck(null, null);
        Test.stopTest();

        AsanaSetupController.pollingMinutesOverride = new List<Integer>{ 4 };
        Assert.areEqual(60, AsanaSetupController.getStatus().pollingIntervalMinutes, 'one job a hour');
    }

    @IsTest
    static void badPollingIntervalIsRefused() {
        try {
            AsanaSetupController.setPolling(7);
            Assert.fail('accepted a 7-minute interval');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().startsWith('Could not change polling'), e.getMessage());
        }
    }

    @IsTest
    static void runningNeedsTheSyncOn() {
        try {
            AsanaSetupController.runPollNow();
            Assert.fail('ran with the sync off');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('sync is off'), e.getMessage());
        }
    }

    @IsTest
    static void recentLogsAreShown() {
        AsanaSyncLogger.logNow(AsanaSyncLogger.POLL, AsanaSyncLogger.SUCCESS, null, 'Poll finished');

        AsanaSetupController.SetupStatus status = AsanaSetupController.getStatus();

        Assert.areEqual(1, status.recentLogs.size());
        Assert.areEqual('Poll finished', status.recentLogs[0].message);
        Assert.areEqual(AsanaSyncLogger.POLL, status.recentLogs[0].direction);
    }

    @IsTest
    static void adminCanGiveThemselvesAccess() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            AsanaSetupController.SetupStatus status = AsanaSetupController.grantAdminAccessToMe();
            Assert.isTrue(status.hasAdminAccess);
            Assert.isTrue(stepNamed(status, 'admin').done);
            Assert.isTrue(status.usersWithAccess >= 1);
        }
    }

    @IsTest
    static void usersCanBeFoundAndGivenAccess() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isNotNull(me(AsanaSetupController.searchUsers(UserInfo.getUserEmail())), 'found by email');
            Assert.areEqual(0, AsanaSetupController.grantUserAccess(new List<Id>()));

            Integer assigned = AsanaSetupController.grantUserAccess(new List<Id>{ UserInfo.getUserId() });
            Assert.isTrue(assigned <= 1);
            Assert.isTrue(me(AsanaSetupController.searchUsers(UserInfo.getUserEmail())).hasAccess);
            Assert.areEqual(0, AsanaSetupController.grantUserAccess(new List<Id>{ UserInfo.getUserId() }));
        }
    }

    // ------------------------------------------------------------------ helpers

    private static AsanaTestFactory.AsanaMock me(List<String> workspaceGids) {
        List<Object> workspaces = new List<Object>();
        for (String gid : workspaceGids) {
            workspaces.add(new Map<String, Object>{ 'gid' => gid, 'name' => 'Workspace ' + gid });
        }
        return new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/users/me',
                200,
                AsanaTestFactory.data(
                    new Map<String, Object>{ 'gid' => '1', 'name' => 'Sync Bot', 'workspaces' => workspaces }
                )
            );
    }

    private static AsanaSetupController.UserView me(List<AsanaSetupController.UserView> users) {
        for (AsanaSetupController.UserView u : users) {
            if (u.id == UserInfo.getUserId()) {
                return u;
            }
        }
        return null;
    }

    @IsTest
    static void instantSyncStatusCountsHealthyWebhooks() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = 'https://example.my.salesforce-sites.com';
        Datetime rang = Datetime.now().addMinutes(-2);
        insert new List<Asana_Project_State__c>{
            new Asana_Project_State__c(
                Project_Gid__c = AsanaTestFactory.PROJECT_GID,
                Webhook_Status__c = AsanaWebhooks.ACTIVE,
                Last_Ring_At__c = rang
            ),
            new Asana_Project_State__c(
                Project_Gid__c = AsanaTestFactory.INTAKE_GID,
                Webhook_Status__c = AsanaWebhooks.FAILED + ': handshake refused'
            )
        };
        AsanaSetupController.SetupStatus status = new AsanaSetupController.SetupStatus();

        AsanaSetupController.addInstantSync(cfg, status);

        Assert.areEqual('Asana Webhooks', status.instantSyncSite);
        Assert.areEqual(2, status.webhooksTotal);
        Assert.areEqual(1, status.webhooksActive);
        Assert.areEqual(1, status.webhookIssues.size());
        Assert.isTrue(status.webhookIssues[0].contains('handshake refused'), status.webhookIssues[0]);
        Assert.areEqual(rang.format(), status.lastRing);
        Assert.isFalse(AsanaSetupController.steps(cfg, status)[10].done, 'One webhook is not working.');
    }

    @IsTest
    static void instantSyncNeedsTheSyncOnAndAKnownSite() {
        AsanaTestFactory.config().syncEnabled = false;
        try {
            AsanaSetupController.enableInstantSync('Asana Webhooks');
            Assert.fail('turned on with the sync off');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('sync is off'), e.getMessage());
        }
        AsanaTestFactory.config();
        try {
            AsanaSetupController.enableInstantSync('No Such Site ' + Crypto.getRandomInteger());
            Assert.fail('turned on with an unknown site');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('was not found'), e.getMessage());
        }
    }

    @IsTest
    static void sitesCanBeListed() {
        // Sites are org setup, visible to tests: every active one with a URL must be offered.
        Integer withUrl = 0;
        for (Site site : [SELECT Id FROM Site WHERE Status = 'Active' AND GuestUserId != NULL]) {
            String shortId = AsanaSetupController.shortId(site.Id);
            for (SiteDetail detail : [SELECT SecureUrl FROM SiteDetail WHERE DurableId = :shortId]) {
                if (String.isNotBlank(detail.SecureUrl)) {
                    withUrl++;
                }
            }
        }
        Assert.areEqual(withUrl, AsanaSetupController.getSites().size());
        Assert.areEqual(15, AsanaSetupController.shortId(UserInfo.getUserId()).length());
    }

    @IsTest
    static void instantSyncCanBeTurnedOff() {
        upsert new Asana_Integration_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Instant_Sync_Site__c = 'Asana Webhooks',
            Instant_Sync_Url__c = 'https://example.my.salesforce-sites.com'
        );
        AsanaSetupController.pollingMinutesOverride = new List<Integer>();
        AsanaSetupController.nightlyCheckTimeOverride = '';

        Test.startTest();
        AsanaSetupController.SetupStatus status = AsanaSetupController.disableInstantSync();
        Test.stopTest();

        Assert.isNull(status.instantSyncSite);
        Assert.isNull(Asana_Integration_Settings__c.getOrgDefaults().Instant_Sync_Site__c);
    }

    private static AsanaSetupController.Step stepNamed(AsanaSetupController.SetupStatus status, String key) {
        for (AsanaSetupController.Step s : status.steps) {
            if (s.key == key) {
                return s;
            }
        }
        Assert.fail('no step ' + key);
        return null;
    }
}
