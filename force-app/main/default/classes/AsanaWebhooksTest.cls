@IsTest
private class AsanaWebhooksTest {
    private static final String SITE_URL = 'https://example.my.salesforce-sites.com';
    private static final String RECEIVER = SITE_URL + AsanaWebhooks.RECEIVER_PATH;
    private static final String OTHER_PROJECT = '1000000000000555';

    private static AsanaSyncConfig instantConfig() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = SITE_URL;
        return cfg;
    }

    private static Asana_Project_State__c row(String projectGid) {
        List<Asana_Project_State__c> rows = [
            SELECT Webhook_Gid__c, Webhook_Status__c, Webhook_Secret__c, Handshake_Open_Until__c, Last_Ring_At__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c = :projectGid
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static Map<String, Object> hook(String gid, String target, Boolean active) {
        return new Map<String, Object>{ 'gid' => gid, 'target' => target, 'active' => active };
    }

    private static String hooks(List<Object> items) {
        return AsanaTestFactory.page(items, null);
    }

    // ------------------------------------------------------------------ doorbell

    @IsTest
    static void ringRecordsTheRingAndStartsAPoll() {
        instantConfig();
        AsanaWebhooks.onRing(
            new List<Asana_Webhook__e>{ new Asana_Webhook__e(Project_Gid__c = AsanaTestFactory.PROJECT_GID) }
        );

        Assert.isNotNull(row(AsanaTestFactory.PROJECT_GID).Last_Ring_At__c);
        Assert.areEqual(1, AsanaPollGate.started);
    }

    @IsTest
    static void ringWithSyncOffStartsNothing() {
        instantConfig().syncEnabled = false;
        AsanaWebhooks.onRing(
            new List<Asana_Webhook__e>{ new Asana_Webhook__e(Project_Gid__c = AsanaTestFactory.PROJECT_GID) }
        );
        Assert.areEqual(0, AsanaPollGate.started);
    }

    @IsTest
    static void handshakeSecretIsStoredOnlyWhileTheWindowIsOpen() {
        instantConfig();
        insert new List<Asana_Project_State__c>{
            new Asana_Project_State__c(
                Project_Gid__c = AsanaTestFactory.PROJECT_GID,
                Handshake_Open_Until__c = Datetime.now().addMinutes(5)
            ),
            new Asana_Project_State__c(
                Project_Gid__c = AsanaTestFactory.INTAKE_GID,
                Webhook_Secret__c = 'kept',
                Handshake_Open_Until__c = Datetime.now().addMinutes(-5)
            )
        };

        AsanaWebhooks.onRing(
            new List<Asana_Webhook__e>{
                new Asana_Webhook__e(Project_Gid__c = AsanaTestFactory.PROJECT_GID, Hook_Secret__c = 'fresh'),
                new Asana_Webhook__e(Project_Gid__c = AsanaTestFactory.INTAKE_GID, Hook_Secret__c = 'late'),
                new Asana_Webhook__e(Project_Gid__c = '')
            }
        );

        Asana_Project_State__c open = row(AsanaTestFactory.PROJECT_GID);
        Assert.areEqual('fresh', open.Webhook_Secret__c);
        Assert.isNull(open.Handshake_Open_Until__c);
        Assert.areEqual('kept', row(AsanaTestFactory.INTAKE_GID).Webhook_Secret__c);
        Assert.areEqual(0, AsanaPollGate.started, 'Handshakes are not changes.');
    }

    @IsTest
    static void ringsDuringARunAreFound() {
        instantConfig();
        Datetime started = Datetime.now().addMinutes(-1);
        Assert.isFalse(AsanaWebhooks.rungSince(started), 'No ring yet.');

        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Last_Ring_At__c = Datetime.now()
        );
        Assert.isTrue(AsanaWebhooks.rungSince(started));
        Assert.isFalse(AsanaWebhooks.rungSince(Datetime.now().addMinutes(1)), 'Ring before the run.');
        Assert.isFalse(AsanaWebhooks.rungSince(null));
    }

    @IsTest
    static void ringsAreIgnoredWhenInstantSyncIsOff() {
        AsanaTestFactory.config();
        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Last_Ring_At__c = Datetime.now()
        );
        Assert.isFalse(AsanaWebhooks.rungSince(Datetime.now().addMinutes(-1)));
    }

    // ------------------------------------------------------------------ turning it on and off

    @IsTest
    static void enableSavesTheSiteOpensHandshakesAndQueuesRegistration() {
        instantConfig().instantSyncSite = null;

        Test.startTest();
        AsanaWebhooks.enable('Asana Webhooks', SITE_URL + '/');
        Test.stopTest();

        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        Assert.areEqual('Asana Webhooks', settings.Instant_Sync_Site__c);
        Assert.areEqual(SITE_URL, settings.Instant_Sync_Url__c);
        for (String gid : new List<String>{ AsanaTestFactory.PROJECT_GID, AsanaTestFactory.INTAKE_GID }) {
            Asana_Project_State__c s = row(gid);
            Assert.areEqual(AsanaWebhooks.REGISTERING, s.Webhook_Status__c);
            Assert.isTrue(s.Handshake_Open_Until__c > Datetime.now());
        }
        AsanaWebhooks last = AsanaWebhooks.queued[AsanaWebhooks.queued.size() - 1];
        Assert.areEqual(AsanaWebhooks.Mode.REGISTER, last.jobMode);
        Assert.areEqual(2, last.projectGids.size());
    }

    @IsTest
    static void registerReplacesThisOrgsWebhookOnly() {
        instantConfig();
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/webhooks\\?.*resource=' + AsanaTestFactory.PROJECT_GID,
                200,
                hooks(
                    new List<Object>{
                        hook('8000000000000001', RECEIVER + '?project=' + AsanaTestFactory.PROJECT_GID, false),
                        hook('8000000000000002', 'https://elsewhere.example.com/hook', true)
                    }
                )
            )
            .reply('POST', '^/webhooks$', 201, AsanaTestFactory.data(hook('8000000000000003', null, true)));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        new AsanaWebhooks(AsanaWebhooks.Mode.REGISTER, new List<String>{ AsanaTestFactory.PROJECT_GID }).execute(null);
        Test.stopTest();

        Assert.areEqual(1, mock.sent('DELETE', '/webhooks/8000000000000001').size());
        Assert.areEqual(0, mock.sent('DELETE', '/webhooks/8000000000000002').size(), 'Not ours.');
        Map<String, Object> body = AsanaTestFactory.bodyData(mock.sent('POST', '/webhooks')[0]);
        Assert.areEqual(AsanaTestFactory.PROJECT_GID, body.get('resource'));
        Assert.areEqual(RECEIVER + '?project=' + AsanaTestFactory.PROJECT_GID, body.get('target'));
        Asana_Project_State__c s = row(AsanaTestFactory.PROJECT_GID);
        Assert.areEqual('8000000000000003', s.Webhook_Gid__c);
        Assert.areEqual(AsanaWebhooks.ACTIVE, s.Webhook_Status__c);
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
    }

    @IsTest
    static void registerRecordsAFailedHandshake() {
        instantConfig();
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', '^/webhooks', 200, hooks(new List<Object>()))
                .reply(
                    'POST',
                    '^/webhooks$',
                    400,
                    AsanaTestFactory.error('The remote server did not respond with the handshake secret.')
                )
        );

        Test.startTest();
        new AsanaWebhooks(AsanaWebhooks.Mode.REGISTER, new List<String>{ AsanaTestFactory.PROJECT_GID }).execute(null);
        Test.stopTest();

        Asana_Project_State__c s = row(AsanaTestFactory.PROJECT_GID);
        Assert.isNull(s.Webhook_Gid__c);
        Assert.isTrue(s.Webhook_Status__c.startsWith(AsanaWebhooks.FAILED), s.Webhook_Status__c);
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
    }

    @IsTest
    static void registerDoesNothingWhenInstantSyncIsOff() {
        AsanaTestFactory.config();
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock();
        Test.setMock(HttpCalloutMock.class, mock);
        new AsanaWebhooks(AsanaWebhooks.Mode.REGISTER, new List<String>{ AsanaTestFactory.PROJECT_GID }).execute(null);
        Assert.areEqual(0, mock.requests.size());
    }

    @IsTest
    static void checkKeepsActiveRepairsMissingAndRemovesUnsynced() {
        instantConfig();
        insert new Asana_Project_State__c(
            Project_Gid__c = OTHER_PROJECT,
            Webhook_Gid__c = '8000000000000009',
            Webhook_Status__c = AsanaWebhooks.ACTIVE
        );
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                'resource=' + AsanaTestFactory.PROJECT_GID,
                200,
                hooks(
                    new List<Object>{
                        hook('8000000000000001', RECEIVER + '?project=' + AsanaTestFactory.PROJECT_GID, true),
                        hook('8000000000000004', RECEIVER + '?project=' + AsanaTestFactory.PROJECT_GID, true)
                    }
                )
            )
            .reply('GET', 'resource=' + AsanaTestFactory.INTAKE_GID, 200, hooks(new List<Object>()));
        Test.setMock(HttpCalloutMock.class, mock);
        AsanaWebhooks.enqueueInTests = false;

        Test.startTest();
        new AsanaWebhooks(AsanaWebhooks.Mode.CHECK, null).execute(null);
        Test.stopTest();

        Assert.areEqual('8000000000000001', row(AsanaTestFactory.PROJECT_GID).Webhook_Gid__c);
        Assert.areEqual(1, mock.sent('DELETE', '/webhooks/8000000000000004').size(), 'Duplicate removed.');
        Assert.areEqual(1, mock.sent('DELETE', '/webhooks/8000000000000009').size(), 'Unsynced project.');
        Assert.areEqual(AsanaWebhooks.OFF, row(OTHER_PROJECT).Webhook_Status__c);
        Asana_Project_State__c intake = row(AsanaTestFactory.INTAKE_GID);
        Assert.areEqual(AsanaWebhooks.REGISTERING, intake.Webhook_Status__c);
        Assert.isNotNull(intake.Handshake_Open_Until__c);
        AsanaWebhooks last = AsanaWebhooks.queued[AsanaWebhooks.queued.size() - 1];
        Assert.areEqual(AsanaWebhooks.Mode.REGISTER, last.jobMode);
        Assert.areEqual(new List<String>{ AsanaTestFactory.INTAKE_GID }, last.projectGids);
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
    }

    @IsTest
    static void checkLogsAProjectItCouldNotRead() {
        instantConfig();
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', 'resource=' + AsanaTestFactory.PROJECT_GID, 500, AsanaTestFactory.error('Server error'))
                .reply(
                    'GET',
                    'resource=' + AsanaTestFactory.INTAKE_GID,
                    200,
                    hooks(
                        new List<Object>{
                            hook('8000000000000001', RECEIVER + '?project=' + AsanaTestFactory.INTAKE_GID, true)
                        }
                    )
                )
        );

        Test.startTest();
        new AsanaWebhooks(AsanaWebhooks.Mode.CHECK, null).execute(null);
        Test.stopTest();

        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
        Assert.isNull(row(AsanaTestFactory.PROJECT_GID), 'Left alone until the next check.');
    }

    @IsTest
    static void disableClearsTheSiteAndRemovesTheWebhooks() {
        instantConfig();
        upsert new Asana_Integration_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Instant_Sync_Site__c = 'Asana Webhooks',
            Instant_Sync_Url__c = SITE_URL
        );
        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Webhook_Gid__c = '8000000000000001',
            Webhook_Secret__c = 'secret',
            Webhook_Status__c = AsanaWebhooks.ACTIVE
        );
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('DELETE', '/webhooks/8000000000000001', 404, AsanaTestFactory.error('Not found'));
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        AsanaWebhooks.disable();
        Test.stopTest();

        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        Assert.isNull(settings.Instant_Sync_Site__c);
        Assert.isNull(settings.Instant_Sync_Url__c);
        Assert.areEqual(1, mock.sent('DELETE', '/webhooks/8000000000000001').size());
        Asana_Project_State__c s = row(AsanaTestFactory.PROJECT_GID);
        Assert.isNull(s.Webhook_Gid__c);
        Assert.isNull(s.Webhook_Secret__c);
        Assert.areEqual(AsanaWebhooks.OFF, s.Webhook_Status__c);
        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.SUCCESS));
    }

    @IsTest
    static void removeLogsWebhooksItCouldNotDelete() {
        instantConfig();
        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Webhook_Gid__c = '8000000000000001'
        );
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('DELETE', '/webhooks/', 500, AsanaTestFactory.error('Server error'))
        );

        Test.startTest();
        new AsanaWebhooks(AsanaWebhooks.Mode.REMOVE, new List<String>{ AsanaTestFactory.PROJECT_GID }).execute(null);
        Test.stopTest();

        Assert.areEqual(1, AsanaTestFactory.logCount(AsanaSyncLogger.ERROR));
        Assert.areEqual(AsanaWebhooks.OFF, row(AsanaTestFactory.PROJECT_GID).Webhook_Status__c);
    }

    @IsTest
    static void checkSoonOnlyWhileInstantSyncIsOn() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        AsanaWebhooks.checkSoon();
        Assert.areEqual(0, AsanaWebhooks.queued.size());

        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = SITE_URL;
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock().reply('GET', '^/webhooks', 200, hooks(new List<Object>()))
        );
        Test.startTest();
        AsanaWebhooks.checkSoon();
        Test.stopTest();
        Assert.areEqual(AsanaWebhooks.Mode.CHECK, AsanaWebhooks.queued[0].jobMode);
    }

    @IsTest
    static void targetJoinsTheSiteAndReceiver() {
        Assert.areEqual(
            SITE_URL + '/services/apexrest/asana/webhook?project=123',
            AsanaWebhooks.targetFor(SITE_URL + '/', '123')
        );
    }
}
