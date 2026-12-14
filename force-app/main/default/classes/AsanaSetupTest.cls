@IsTest
private class AsanaSetupTest {
    private static final String PROJECT = AsanaTestFactory.PROJECT_GID;

    @IsTest
    static void testsTheConnectionWithoutShowingTheToken() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply(
                    'GET',
                    '^/users/me',
                    200,
                    AsanaTestFactory.data(
                        new Map<String, Object>{
                            'gid' => '1',
                            'name' => 'Sync Bot',
                            'workspaces' => new List<Object>{
                                new Map<String, Object>{ 'gid' => '2' },
                                new Map<String, Object>{ 'gid' => '3' }
                            }
                        }
                    )
                )
        );

        Assert.areEqual('Connected to Asana as Sync Bot (2 workspaces).', AsanaSetup.testConnection());
    }

    @IsTest
    static void storesATrimmedTokenAndRefusesBrokenOnes() {
        AsanaSetup.storeToken('  2/1234567890/abcdef  ');
        Assert.areEqual('2/1234567890/abcdef', AsanaSetup.storedTokenForTest);

        for (String bad : new List<String>{ null, ' ', 'two words' }) {
            try {
                AsanaSetup.storeToken(bad);
                Assert.fail('accepted ' + bad);
            } catch (AsanaSetup.SetupException e) {
                Assert.isTrue(e.getMessage().contains('without spaces'), e.getMessage());
            }
        }
    }

    @IsTest
    static void reusesAnExistingCopadoStoryField() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                'offset=page2',
                200,
                AsanaTestFactory.page(
                    new List<Object>{ setting('3000000000000002', AsanaSyncConfig.STORY_FIELD_NAME, 'text') },
                    null
                )
            )
            .reply(
                'GET',
                '^/projects/' + PROJECT + '/custom_field_settings',
                200,
                AsanaTestFactory.page(
                    new List<Object>{
                        setting('3000000000000001', 'Priority', 'enum'),
                        setting('3000000000000003', AsanaSyncConfig.STORY_FIELD_NAME, 'number')
                    },
                    'page2'
                )
            );
        Test.setMock(HttpCalloutMock.class, mock);

        Assert.areEqual('3000000000000002', AsanaSetup.prepareProject(PROJECT));
        Assert.isTrue(mock.sent('POST', '/addCustomFieldSetting').isEmpty(), 'nothing created');
    }

    @IsTest
    static void createsTheCopadoStoryFieldOnTheProjectOnly() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('GET', '/custom_field_settings', 200, AsanaTestFactory.page(new List<Object>(), null))
            .reply(
                'POST',
                '/addCustomFieldSetting',
                200,
                AsanaTestFactory.data(
                    new Map<String, Object>{ 'custom_field' => new Map<String, Object>{ 'gid' => '3000000000000009' } }
                )
            );
        Test.setMock(HttpCalloutMock.class, mock);

        Assert.areEqual('3000000000000009', AsanaSetup.prepareProject(PROJECT));

        Map<String, Object> body = AsanaTestFactory.bodyData(
            mock.sent('POST', '/projects/' + PROJECT + '/addCustomFieldSetting')[0]
        );
        Map<String, Object> field = (Map<String, Object>) body.get('custom_field');
        Assert.areEqual(AsanaSyncConfig.STORY_FIELD_NAME, field.get('name'));
        Assert.areEqual('text', field.get('resource_subtype'));
        Assert.isFalse(field.containsKey('workspace'), 'a project-local field, not one in the workspace library');
    }

    @IsTest
    static void complainsWhenAsanaReturnsNoField() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', '/custom_field_settings', 200, AsanaTestFactory.page(new List<Object>(), null))
                .reply('POST', '/addCustomFieldSetting', 200, AsanaTestFactory.data(new Map<String, Object>()))
        );
        try {
            AsanaSetup.prepareProject(PROJECT);
            Assert.fail('expected a SetupException');
        } catch (AsanaSetup.SetupException e) {
            Assert.isTrue(e.getMessage().contains(AsanaSyncConfig.STORY_FIELD_NAME), e.getMessage());
        }
    }

    @IsTest
    static void schedulesPollingInSlotsAndReplacesThem() {
        List<Id> jobs = AsanaSetup.schedulePolling(15);
        Assert.areEqual(4, jobs.size());
        Assert.areEqual(
            '0 4 * * * ?',
            [SELECT CronExpression FROM CronTrigger WHERE CronJobDetail.Name = 'Asana poll :04'].CronExpression
        );
        Assert.areEqual(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = 'Asana poll :49']);

        Assert.areEqual(12, AsanaSetup.schedulePolling(5).size(), 'the old slots are replaced');
        Assert.areEqual(12, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name LIKE 'Asana poll :%']);
        Assert.areEqual(1, AsanaSetup.schedulePolling(60).size());
        Assert.areEqual(1, AsanaSetup.unschedulePolling());

        for (Integer bad : new List<Integer>{ null, 0, 7, 45 }) {
            try {
                AsanaSetup.schedulePolling(bad);
                Assert.fail('accepted ' + bad);
            } catch (IllegalArgumentException e) {
                Assert.isTrue(e.getMessage().contains('intervalMinutes'));
            }
        }
    }

    @IsTest
    static void schedulesTheNightlyCheck() {
        AsanaSetup.scheduleNightlyCheck(2, 25);
        AsanaSetup.scheduleNightlyCheck(3, 5);
        CronTrigger job = [
            SELECT CronExpression
            FROM CronTrigger
            WHERE CronJobDetail.Name = :AsanaSetup.NIGHTLY_CHECK_NAME
        ];
        Assert.areEqual('0 5 3 * * ?', job.CronExpression, 'rescheduling replaces the old time');
        Assert.isTrue(AsanaSetup.unscheduleNightlyCheck());
        Assert.isFalse(AsanaSetup.unscheduleNightlyCheck());
        try {
            AsanaSetup.scheduleNightlyCheck(24, 0);
            Assert.fail('accepted hour 24');
        } catch (IllegalArgumentException e) {
            Assert.isTrue(e.getMessage().contains('hour'));
        }
    }

    @IsTest
    static void runsTheJobsOnDemand() {
        AsanaTestFactory.config().syncEnabled = false;
        Test.setMock(HttpCalloutMock.class, new AsanaTestFactory.AsanaMock());
        Test.startTest();
        Assert.isNotNull(AsanaSetup.runPollNow());
        Assert.isNotNull(AsanaSetup.runNightlyCheckNow());
        Test.stopTest();
    }

    @IsTest
    static void assignsAPermissionSetOnce() {
        Id me = UserInfo.getUserId();
        Integer before = [
            SELECT COUNT()
            FROM PermissionSetAssignment
            WHERE AssigneeId = :me AND PermissionSet.Name = 'Asana_Viewer'
        ];

        Integer assigned = AsanaSetup.assignPermissionSet('Asana_Viewer', new List<Id>{ me, me });

        Assert.areEqual(1 - before, assigned);
        Assert.areEqual(0, AsanaSetup.assignPermissionSet('Asana_Viewer', new List<Id>{ me }), 'already assigned');
        try {
            AsanaSetup.assignPermissionSet('No_Such_Permission_Set', new List<Id>{ me });
            Assert.fail('expected a SetupException');
        } catch (AsanaSetup.SetupException e) {
            Assert.isTrue(e.getMessage().contains('No_Such_Permission_Set'));
        }
    }

    @IsTest
    static void aCompleteSetupHasNoProblems() {
        AsanaTestFactory.config();
        AsanaTestFactory.insertProject();
        AsanaSetup.pollScheduleCountOverride = 4;
        AsanaSetup.nightlyCheckScheduledOverride = true;
        AsanaSetup.calloutOptionsOverride = new AsanaSetup.CalloutOptions(false, true);

        List<String> problems = AsanaSetup.checkConfig();

        Assert.isTrue(problems.isEmpty(), String.join(problems, '\n'));
        Assert.areEqual('', AsanaSetup.namespacePrefix());
    }

    @IsTest
    static void aNamedCredentialThatDropsTheTokenIsReported() {
        AsanaTestFactory.config();
        AsanaTestFactory.insertProject();
        AsanaSetup.pollScheduleCountOverride = 4;
        AsanaSetup.nightlyCheckScheduledOverride = true;
        AsanaSetup.calloutOptionsOverride = new AsanaSetup.CalloutOptions(true, false);

        List<String> problems = AsanaSetup.checkConfig();

        Assert.areEqual(1, problems.size(), String.join(problems, '\n'));
        Assert.isTrue(problems[0].contains('turn off "Generate Authorization Header"'), problems[0]);
        Assert.isTrue(problems[0].contains('turn on "Allow Formulas in HTTP Header"'), problems[0]);

        AsanaSetup.calloutOptionsOverride = new AsanaSetup.CalloutOptions(true, true);
        String onlyGenerate = AsanaSetup.credentialProblem();
        Assert.isTrue(onlyGenerate.contains('Generate Authorization Header'), onlyGenerate);
        Assert.isFalse(onlyGenerate.contains('Allow Formulas'), onlyGenerate);
    }

    @IsTest
    static void unreadableCalloutOptionsRaiseNoAlarm() {
        AsanaSetup.calloutOptionsOverride = null;
        Assert.isNull(AsanaSetup.credentialProblem());
        AsanaSetup.calloutOptionsOverride = new AsanaSetup.CalloutOptions(null, null);
        Assert.isNull(AsanaSetup.credentialProblem());
    }

    @IsTest
    static void listsEverythingThatStopsTheSync() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.syncEnabled = false;
        cfg.workspaceGid = null;
        cfg.problems.add('A mapping problem.');
        AsanaSyncConfig.ProjectMapping mapped = cfg.projects[0];
        mapped.storyFieldGid = null;
        mapped.statusSource = AsanaSyncConfig.STATUS_FROM_FIELD;
        cfg.statuses.add(
            new AsanaSyncConfig.StatusMapping(PROJECT, '2000000000000009', 'Blocked', 'Not A Copado Status').target()
        );
        cfg.projects.add(
            new AsanaSyncConfig.ProjectMapping('1000000000000002', 'Acme Mobile', 'No Such Copado Project')
        );
        AsanaTestFactory.insertProject();
        AsanaTestFactory.insertProject();
        insert new Asana_Outbox__c(
            Record_Key__c = 'failed-row',
            Status__c = AsanaOutbox.FAILED,
            Changed_Fields__c = '#link'
        );
        AsanaSetup.pollScheduleCountOverride = 0;
        AsanaSetup.nightlyCheckScheduledOverride = false;

        String problems = String.join(AsanaSetup.checkConfig(), '\n');

        for (
            String expected : new List<String>{
                'A mapping problem.',
                'switched off',
                'No Asana workspace',
                'Polling is not scheduled',
                'nightly check is not scheduled',
                '1 Copado change(s) could not be sent',
                'more than one Copado project is named',
                'has no "Copado Story" field yet',
                'reads its status from a field, but no field is chosen',
                '"Blocked" -> "Not A Copado Status" is not an active value',
                '"No Such Copado Project" does not exist',
                '"Acme Mobile" has no status mappings'
            }
        ) {
            Assert.isTrue(problems.contains(expected), 'missing "' + expected + '" in:\n' + problems);
        }
    }

    private static Map<String, Object> setting(String gid, String name, String type) {
        return new Map<String, Object>{
            'custom_field' => new Map<String, Object>{ 'gid' => gid, 'name' => name, 'resource_subtype' => type }
        };
    }
}
