@IsTest
private class AsanaWebhookReceiverTest {
    private static final String SITE_URL = 'https://example.my.salesforce-sites.com';
    private static final String SECRET = 'test-hook-secret';

    private static AsanaSyncConfig instantConfig() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = SITE_URL;
        return cfg;
    }

    private static Asana_Project_State__c state(String secret, Datetime handshakeOpenUntil) {
        Asana_Project_State__c s = new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Webhook_Secret__c = secret,
            Handshake_Open_Until__c = handshakeOpenUntil
        );
        insert s;
        return s;
    }

    private static Integer call(String projectGid, Map<String, String> headers, String body) {
        RestRequest req = new RestRequest();
        req.httpMethod = 'POST';
        req.requestURI = '/services/apexrest/asana/webhook';
        if (projectGid != null) {
            req.params.put('project', projectGid);
        }
        for (String name : headers.keySet()) {
            req.headers.put(name, headers.get(name));
        }
        req.requestBody = body == null ? null : Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = new RestResponse();
        AsanaWebhookReceiver.receive();
        return RestContext.response.statusCode;
    }

    private static String signed(String body) {
        return AsanaWebhookReceiver.signatureOf(Blob.valueOf(body), SECRET);
    }

    private static Asana_Project_State__c reload() {
        return [
            SELECT Webhook_Secret__c, Handshake_Open_Until__c, Last_Ring_At__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c = :AsanaTestFactory.PROJECT_GID
        ];
    }

    @IsTest
    static void handshakeIsEchoedAndItsSecretStoredWhileTheWindowIsOpen() {
        instantConfig();
        state(null, Datetime.now().addMinutes(5));

        Test.startTest();
        Integer status = call(AsanaTestFactory.PROJECT_GID, new Map<String, String>{ 'x-hook-secret' => SECRET }, null);
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(200, status);
        Assert.areEqual(SECRET, RestContext.response.headers.get('X-Hook-Secret'));
        Asana_Project_State__c s = reload();
        Assert.areEqual(SECRET, s.Webhook_Secret__c);
        Assert.isNull(s.Handshake_Open_Until__c, 'One handshake per registration.');
        Assert.isNull(s.Last_Ring_At__c, 'A handshake is not a change.');
    }

    @IsTest
    static void handshakeOutsideTheWindowIsRefused() {
        instantConfig();
        state('old-secret', Datetime.now().addMinutes(-1));

        Test.startTest();
        Integer status = call(
            AsanaTestFactory.PROJECT_GID,
            new Map<String, String>{ 'X-Hook-Secret' => 'attacker' },
            null
        );
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(403, status);
        Assert.isNull(RestContext.response.headers.get('X-Hook-Secret'));
        Assert.areEqual('old-secret', reload().Webhook_Secret__c);
    }

    @IsTest
    static void signedChangeRingsTheSync() {
        instantConfig();
        state(SECRET, null);
        String body = '{"events":[{"action":"changed","resource":{"gid":"4000000000000001","resource_type":"task"}}]}';

        Test.startTest();
        Integer status = call(
            AsanaTestFactory.PROJECT_GID,
            new Map<String, String>{ 'X-Hook-Signature' => signed(body) },
            body
        );
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(200, status);
        Assert.isNotNull(reload().Last_Ring_At__c);
    }

    @IsTest
    static void badOrMissingSignatureIsRefused() {
        instantConfig();
        state(SECRET, null);
        String body = '{"events":[{"action":"changed"}]}';

        Test.startTest();
        Integer forged = call(
            AsanaTestFactory.PROJECT_GID,
            new Map<String, String>{
                'X-Hook-Signature' => AsanaWebhookReceiver.signatureOf(Blob.valueOf(body), 'guess')
            },
            body
        );
        Integer unsigned = call(AsanaTestFactory.PROJECT_GID, new Map<String, String>(), body);
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(401, forged);
        Assert.areEqual(401, unsigned);
        Assert.isNull(reload().Last_Ring_At__c);
    }

    @IsTest
    static void deliveryBeforeTheSecretIsStoredIsRefused() {
        instantConfig();
        state(null, Datetime.now().addMinutes(5));
        String body = '{"events":[{"action":"changed"}]}';

        Assert.areEqual(
            401,
            call(AsanaTestFactory.PROJECT_GID, new Map<String, String>{ 'X-Hook-Signature' => signed(body) }, body)
        );
    }

    @IsTest
    static void heartbeatDoesNotRing() {
        instantConfig();
        state(SECRET, null);
        String body = '{"events":[]}';

        Test.startTest();
        Integer status = call(
            AsanaTestFactory.PROJECT_GID,
            new Map<String, String>{ 'X-Hook-Signature' => signed(body) },
            body
        );
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(200, status);
        Assert.isNull(reload().Last_Ring_At__c);
    }

    @IsTest
    static void unreadableSignedBodyStillRings() {
        instantConfig();
        state(SECRET, null);
        String body = 'not json';

        Test.startTest();
        Integer status = call(
            AsanaTestFactory.PROJECT_GID,
            new Map<String, String>{ 'X-Hook-Signature' => signed(body) },
            body
        );
        Test.getEventBus().deliver();
        Test.stopTest();

        Assert.areEqual(200, status);
        Assert.isNotNull(reload().Last_Ring_At__c);
    }

    @IsTest
    static void unsyncedProjectOrInstantSyncOffIsGone() {
        AsanaSyncConfig cfg = instantConfig();
        Assert.areEqual(410, call('1000000000000555', new Map<String, String>(), '{}'), 'Not a synced project.');
        cfg.instantSyncSite = null;
        Assert.areEqual(
            410,
            call(AsanaTestFactory.PROJECT_GID, new Map<String, String>(), '{}'),
            'Instant sync is off.'
        );
    }

    @IsTest
    static void badProjectParameterIsRejected() {
        instantConfig();
        Assert.areEqual(400, call(null, new Map<String, String>(), '{}'));
        Assert.areEqual(400, call('12ab', new Map<String, String>(), '{}'));
    }

    @IsTest
    static void comparesWholeTexts() {
        Assert.isTrue(AsanaWebhookReceiver.sameText('abc', 'abc'));
        Assert.isFalse(AsanaWebhookReceiver.sameText('abc', 'abd'));
        Assert.isFalse(AsanaWebhookReceiver.sameText('abc', 'abcd'));
        Assert.isFalse(AsanaWebhookReceiver.sameText(null, 'abc'));
    }
}
