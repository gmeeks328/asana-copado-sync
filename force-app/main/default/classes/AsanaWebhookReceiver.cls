/**
 * Public endpoint for instant sync: Asana webhooks call it through a Salesforce Site, so it runs
 * as that Site's guest user. It is only a doorbell. It never reads or applies the request body
 * beyond telling a heartbeat from a change, makes no callouts and writes no records: it publishes
 * an Asana_Webhook__e and AsanaWebhookTrigger takes it from there (a regular poll does the work).
 *
 *  - Handshake (X-Hook-Secret header): accepted only while registration has the project's
 *    handshake window open; the secret is echoed and handed to the trigger to store.
 *  - Delivery: the X-Hook-Signature header must be the HMAC-SHA256 of the body keyed with the
 *    stored secret, else 401 (Asana retries). An empty events list is a heartbeat: 200, no ring.
 *  - A project that is not synced, or instant sync turned off: 410, which makes Asana delete
 *    the webhook.
 *
 * URL: <site URL>/services/apexrest/asana/webhook?project=<Asana project gid>
 */
@RestResource(urlMapping='/asana/webhook')
global without sharing class AsanaWebhookReceiver {
    @HttpPost
    global static void receive() {
        RestResponse res = RestContext.response;
        res.statusCode = handle(RestContext.request, res);
    }

    @TestVisible
    private static Integer handle(RestRequest req, RestResponse res) {
        String projectGid = req.params.get('project');
        if (String.isBlank(projectGid) || !projectGid.isNumeric() || projectGid.length() > 32) {
            return 400;
        }
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        if (!cfg.instantSyncOn() || !cfg.pollProjectGids().contains(projectGid)) {
            return 410;
        }
        List<Asana_Project_State__c> states = [
            SELECT Webhook_Secret__c, Handshake_Open_Until__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c = :projectGid
            LIMIT 1
        ];
        Asana_Project_State__c state = states.isEmpty() ? null : states[0];

        String hookSecret = header(req, 'X-Hook-Secret');
        if (hookSecret != null) {
            if (
                state == null ||
                state.Handshake_Open_Until__c == null ||
                state.Handshake_Open_Until__c < Datetime.now() ||
                hookSecret.length() > 255
            ) {
                return 403;
            }
            EventBus.publish(new Asana_Webhook__e(Project_Gid__c = projectGid, Hook_Secret__c = hookSecret));
            res.addHeader('X-Hook-Secret', hookSecret);
            return 200;
        }

        Blob body = req.requestBody == null ? Blob.valueOf('') : req.requestBody;
        String signature = header(req, 'X-Hook-Signature');
        if (
            state == null ||
            String.isBlank(state.Webhook_Secret__c) ||
            signature == null ||
            !sameText(signature.toLowerCase(), signatureOf(body, state.Webhook_Secret__c))
        ) {
            return 401;
        }
        if (hasEvents(body)) {
            EventBus.publish(new Asana_Webhook__e(Project_Gid__c = projectGid));
        }
        return 200;
    }

    /** Hex HMAC-SHA256 of the body, as Asana computes X-Hook-Signature. */
    @TestVisible
    private static String signatureOf(Blob body, String secret) {
        return EncodingUtil.convertToHex(Crypto.generateMac('hmacSHA256', body, Blob.valueOf(secret)));
    }

    /** Compares in time that does not depend on where the texts differ. */
    @TestVisible
    private static Boolean sameText(String a, String b) {
        if (a == null || b == null || a.length() != b.length()) {
            return false;
        }
        Integer difference = 0;
        for (Integer i = 0; i < a.length(); i++) {
            difference |= a.charAt(i) ^ b.charAt(i);
        }
        return difference == 0;
    }

    /** False only for a heartbeat (an empty events list); anything unreadable still rings. */
    private static Boolean hasEvents(Blob body) {
        try {
            Object events = ((Map<String, Object>) JSON.deserializeUntyped(body.toString())).get('events');
            return !(events instanceof List<Object>) || !((List<Object>) events).isEmpty();
        } catch (Exception e) {
            return true;
        }
    }

    /** Header value regardless of the case the caller used for its name. */
    private static String header(RestRequest req, String name) {
        for (String key : req.headers.keySet()) {
            if (key.equalsIgnoreCase(name)) {
                String value = req.headers.get(key);
                return String.isBlank(value) ? null : value;
            }
        }
        return null;
    }
}
