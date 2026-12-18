/**
 * Instant sync: Asana webhooks that ring the sync the moment a polled project changes, so changes
 * reach Copado in seconds instead of at the next scheduled poll. The scheduled poll stays as the
 * safety net, and does all the work either way: a ring only starts a poll sooner.
 *
 *   Asana webhook -> AsanaWebhookReceiver (Site guest) -> Asana_Webhook__e
 *     -> AsanaWebhookTrigger (Automated Process) -> onRing() -> AsanaPollJob
 *
 * Polls never overlap (two could both import a new task): a ring starts a poll through
 * AsanaPollGate, which starts one only when none is queued or running, and a poll that finishes
 * after a ring it did not start for polls once more.
 *
 * As a queueable it manages the webhooks, callouts first and records last:
 *  - PREPARE: saves the Site and opens each project's handshake window, then queues REGISTER.
 *  - REGISTER: replaces each project's webhook (Asana calls the receiver back during the call).
 *  - CHECK (after the nightly check): re-registers webhooks Asana dropped or deactivated, and
 *    removes those of projects no longer synced.
 *  - REMOVE (instant sync turned off): deletes the webhooks.
 */
public without sharing class AsanaWebhooks implements Queueable, Database.AllowsCallouts {
    public static final String RECEIVER_PATH = '/services/apexrest/asana/webhook';
    public static final String GUEST_PERMISSION_SET = 'Asana_Webhook_Guest';
    public static final String AUTOMATION_PERMISSION_SET = 'Asana_Sync_Automation';
    public static final String ACTIVE = 'Active';
    public static final String REGISTERING = 'Registering';
    public static final String OFF = 'Off';
    public static final String FAILED = 'Failed';
    @TestVisible
    private static final Integer HANDSHAKE_MINUTES = 10;

    public enum Mode {
        PREPARE,
        REGISTER,
        CHECK,
        REMOVE
    }

    @TestVisible
    private Mode jobMode;
    @TestVisible
    private List<String> projectGids;
    private String siteName;
    private String siteUrl;

    /** Jobs that would have been queued; tests cannot chain queueables, so they read this. */
    @TestVisible
    private static List<AsanaWebhooks> queued = new List<AsanaWebhooks>();
    /** Tests set false to only record jobs queued outside a queueable too. */
    @TestVisible
    private static Boolean enqueueInTests = true;

    public AsanaWebhooks(Mode jobMode, List<String> projectGids) {
        this.jobMode = jobMode;
        this.projectGids = projectGids == null ? new List<String>() : projectGids;
    }

    // ------------------------------------------------------------------ turning it on and off

    /**
     * Turns instant sync on with a Site: its URL receives the webhooks. Call after the guest and
     * Automated Process users have their permission sets (a separate transaction: permission set
     * assignments cannot share one with these records).
     */
    public static Id enable(String siteName, String siteUrl) {
        AsanaWebhooks job = new AsanaWebhooks(Mode.PREPARE, AsanaSyncConfig.get().pollProjectGids());
        job.siteName = siteName;
        job.siteUrl = siteUrl.removeEnd('/');
        return enqueue(job);
    }

    /** Turns instant sync off: clears the Site at once, then deletes the webhooks. */
    public static Id disable() {
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        settings.Instant_Sync_Site__c = null;
        settings.Instant_Sync_Url__c = null;
        upsert settings;
        List<String> gids = new List<String>();
        for (Asana_Project_State__c s : [
            SELECT Project_Gid__c
            FROM Asana_Project_State__c
            WHERE Webhook_Gid__c != NULL
        ]) {
            gids.add(s.Project_Gid__c);
        }
        return enqueue(new AsanaWebhooks(Mode.REMOVE, gids));
    }

    /** After the nightly check: repairs the webhooks while instant sync is on. */
    public static void checkSoon() {
        if (AsanaSyncConfig.get().instantSyncOn()) {
            enqueue(new AsanaWebhooks(Mode.CHECK, null));
        }
    }

    // ------------------------------------------------------------------ the doorbell

    /** AsanaWebhookTrigger: stores handshake secrets, records rings, and starts a poll. */
    public static void onRing(List<Asana_Webhook__e> events) {
        Map<String, String> secrets = new Map<String, String>();
        Set<String> rung = new Set<String>();
        for (Asana_Webhook__e e : events) {
            if (String.isBlank(e.Project_Gid__c)) {
                continue;
            }
            if (String.isNotBlank(e.Hook_Secret__c)) {
                secrets.put(e.Project_Gid__c, e.Hook_Secret__c);
            } else {
                rung.add(e.Project_Gid__c);
            }
        }
        Set<String> gids = new Set<String>(rung);
        gids.addAll(secrets.keySet());
        Map<String, Asana_Project_State__c> existing = states(gids);
        Datetime now = Datetime.now();
        List<Asana_Project_State__c> changes = new List<Asana_Project_State__c>();
        for (String gid : gids) {
            Asana_Project_State__c row = new Asana_Project_State__c(Project_Gid__c = gid);
            Boolean changed = false;
            Asana_Project_State__c current = existing.get(gid);
            // Checked again here: the receiver's check ran in another transaction.
            if (
                secrets.containsKey(gid) &&
                current != null &&
                current.Handshake_Open_Until__c != null &&
                current.Handshake_Open_Until__c >= now
            ) {
                row.Webhook_Secret__c = secrets.get(gid);
                row.Handshake_Open_Until__c = null; // one handshake per registration
                changed = true;
            }
            if (rung.contains(gid)) {
                row.Last_Ring_At__c = now;
                changed = true;
            }
            if (changed) {
                changes.add(row);
            }
        }
        Database.upsert(changes, Asana_Project_State__c.Project_Gid__c, false);
        if (!rung.isEmpty() && AsanaSyncConfig.get().syncEnabled) {
            AsanaPollGate.start();
        }
    }

    /** Rings once more, for a poll that could not queue its follow-up (no job slot left). */
    public static void ringAgain() {
        List<String> gids = AsanaSyncConfig.get().pollProjectGids();
        if (!gids.isEmpty()) {
            rangAgain = true;
            EventBus.publish(new Asana_Webhook__e(Project_Gid__c = gids[0]));
        }
    }

    @TestVisible
    private static Boolean rangAgain = false;

    /**
     * AsanaPollGate, as a poll finishes: whether a project rang since the run started (that ring
     * found the poll running, so it did not start one).
     */
    public static Boolean rungSince(Datetime runStartedAt) {
        if (runStartedAt == null || !AsanaSyncConfig.get().instantSyncOn()) {
            return false;
        }
        return [SELECT COUNT() FROM Asana_Project_State__c WHERE Last_Ring_At__c >= :runStartedAt] > 0;
    }

    // ------------------------------------------------------------------ managing the webhooks

    public void execute(QueueableContext context) {
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        if (jobMode == Mode.PREPARE) {
            prepare();
        } else if (jobMode == Mode.REGISTER) {
            register(cfg);
        } else if (jobMode == Mode.CHECK) {
            check(cfg);
        } else {
            remove(cfg);
        }
        AsanaSyncLogger.flush();
    }

    private void prepare() {
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        settings.Instant_Sync_Site__c = siteName;
        settings.Instant_Sync_Url__c = siteUrl;
        upsert settings;
        openHandshakes(projectGids);
        enqueue(new AsanaWebhooks(Mode.REGISTER, projectGids));
    }

    /** Marks the projects as registering and lets each accept one handshake for a few minutes. */
    private static void openHandshakes(List<String> gids) {
        List<Asana_Project_State__c> rows = new List<Asana_Project_State__c>();
        Datetime until = Datetime.now().addMinutes(HANDSHAKE_MINUTES);
        for (String gid : gids) {
            rows.add(
                new Asana_Project_State__c(
                    Project_Gid__c = gid,
                    Webhook_Status__c = REGISTERING,
                    Handshake_Open_Until__c = until
                )
            );
        }
        upsert rows Asana_Project_State__c.Project_Gid__c;
    }

    private void register(AsanaSyncConfig cfg) {
        if (!cfg.instantSyncOn()) {
            return;
        }
        AsanaClient client = new AsanaClient();
        List<Asana_Project_State__c> rows = new List<Asana_Project_State__c>();
        List<String> failures = new List<String>();
        for (String gid : projectGids) {
            Asana_Project_State__c row = new Asana_Project_State__c(Project_Gid__c = gid);
            try {
                for (Map<String, Object> hook : ours(client, cfg, gid)) {
                    deleteHook(client, (String) hook.get('gid'));
                }
                Map<String, Object> created = (Map<String, Object>) client.send(
                    'POST',
                    '/webhooks',
                    new Map<String, Object>{ 'resource' => gid, 'target' => targetFor(cfg.instantSyncUrl, gid) }
                );
                row.Webhook_Gid__c = (String) created.get('gid');
                row.Webhook_Status__c = created.get('active') == false
                    ? FAILED + ': Asana created it inactive.'
                    : ACTIVE;
            } catch (Exception e) {
                row.Webhook_Gid__c = null;
                row.Webhook_Status__c = (FAILED + ': ' + e.getMessage()).abbreviate(255);
                failures.add('project ' + gid + ': ' + e.getMessage());
            }
            rows.add(row);
        }
        upsert rows Asana_Project_State__c.Project_Gid__c;
        AsanaSyncLogger.log(
            AsanaSyncLogger.CONFIG,
            failures.isEmpty() ? AsanaSyncLogger.SUCCESS : AsanaSyncLogger.ERROR,
            null,
            null,
            failures.isEmpty()
                ? 'Instant sync: webhooks registered for ' + rows.size() + ' Asana project(s).'
                : 'Instant sync: could not register the webhook of ' + String.join(failures, '; ')
        );
    }

    private void check(AsanaSyncConfig cfg) {
        if (!cfg.instantSyncOn()) {
            return;
        }
        AsanaClient client = new AsanaClient();
        List<String> polled = cfg.pollProjectGids();
        List<String> missing = new List<String>();
        List<Asana_Project_State__c> rows = new List<Asana_Project_State__c>();
        List<String> notes = new List<String>();
        Boolean failed = false;
        for (String gid : polled) {
            try {
                Map<String, Object> liveHook;
                for (Map<String, Object> hook : ours(client, cfg, gid)) {
                    if (hook.get('active') == true && liveHook == null) {
                        liveHook = hook;
                    } else {
                        deleteHook(client, (String) hook.get('gid')); // inactive or duplicate
                    }
                }
                if (liveHook == null) {
                    missing.add(gid);
                } else {
                    rows.add(
                        new Asana_Project_State__c(
                            Project_Gid__c = gid,
                            Webhook_Gid__c = (String) liveHook.get('gid'),
                            Webhook_Status__c = ACTIVE
                        )
                    );
                }
            } catch (Exception e) {
                failed = true;
                notes.add('could not check project ' + gid + ': ' + e.getMessage());
            }
        }
        List<Asana_Project_State__c> orphans = [
            SELECT Project_Gid__c, Webhook_Gid__c
            FROM Asana_Project_State__c
            WHERE Webhook_Gid__c != NULL AND Project_Gid__c NOT IN :polled
        ];
        for (Asana_Project_State__c orphan : orphans) {
            try {
                deleteHook(client, orphan.Webhook_Gid__c);
                rows.add(cleared(orphan.Project_Gid__c));
            } catch (Exception e) {
                failed = true;
                notes.add(
                    'could not remove the webhook of unsynced project ' + orphan.Project_Gid__c + ': ' + e.getMessage()
                );
            }
        }
        upsert rows Asana_Project_State__c.Project_Gid__c;
        if (!missing.isEmpty()) {
            openHandshakes(missing);
            enqueue(new AsanaWebhooks(Mode.REGISTER, missing));
            notes.add(
                're-registering the webhook of ' + missing.size() + ' project(s) (' + String.join(missing, ', ') + ')'
            );
        }
        if (!notes.isEmpty() || !orphans.isEmpty()) {
            AsanaSyncLogger.log(
                AsanaSyncLogger.NIGHTLY,
                failed ? AsanaSyncLogger.ERROR : AsanaSyncLogger.SUCCESS,
                null,
                null,
                'Instant sync check: ' +
                    (notes.isEmpty() ? 'removed webhooks of projects no longer synced' : String.join(notes, '; ')) +
                    '.'
            );
        }
    }

    private void remove(AsanaSyncConfig cfg) {
        AsanaClient client = new AsanaClient();
        List<Asana_Project_State__c> rows = new List<Asana_Project_State__c>();
        List<String> failures = new List<String>();
        for (Asana_Project_State__c s : [
            SELECT Project_Gid__c, Webhook_Gid__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c IN :projectGids AND Webhook_Gid__c != NULL
        ]) {
            try {
                deleteHook(client, s.Webhook_Gid__c);
            } catch (Exception e) {
                failures.add('project ' + s.Project_Gid__c + ': ' + e.getMessage());
            }
            rows.add(cleared(s.Project_Gid__c)); // a webhook left behind gets 410 and is deleted by Asana
        }
        upsert rows Asana_Project_State__c.Project_Gid__c;
        AsanaSyncLogger.log(
            AsanaSyncLogger.CONFIG,
            failures.isEmpty() ? AsanaSyncLogger.SUCCESS : AsanaSyncLogger.ERROR,
            null,
            null,
            failures.isEmpty()
                ? 'Instant sync turned off: ' + rows.size() + ' webhook(s) removed.'
                : 'Instant sync turned off; Asana will drop these webhooks itself: ' + String.join(failures, '; ')
        );
    }

    // ------------------------------------------------------------------ helpers

    /** The webhook URL for a project. */
    public static String targetFor(String siteUrl, String projectGid) {
        return siteUrl.removeEnd('/') + RECEIVER_PATH + '?project=' + projectGid;
    }

    /** This org's webhooks on a project (those whose target is this Site's receiver). */
    private static List<Map<String, Object>> ours(AsanaClient client, AsanaSyncConfig cfg, String projectGid) {
        String receiver = cfg.instantSyncUrl.removeEnd('/') + RECEIVER_PATH;
        List<Map<String, Object>> result = new List<Map<String, Object>>();
        String offset;
        do {
            AsanaClient.ListPage page = client.getPage(
                '/webhooks' +
                AsanaClient.query(
                    new Map<String, String>{
                        'workspace' => cfg.workspaceGid,
                        'resource' => projectGid,
                        'opt_fields' => 'active,target',
                        'limit' => '100'
                    }
                ),
                offset
            );
            for (Object item : page.data) {
                Map<String, Object> hook = (Map<String, Object>) item;
                if (String.valueOf(hook.get('target')).startsWith(receiver)) {
                    result.add(hook);
                }
            }
            offset = page.nextOffset;
        } while (offset != null);
        return result;
    }

    private static void deleteHook(AsanaClient client, String hookGid) {
        try {
            client.send('DELETE', '/webhooks/' + hookGid, null);
        } catch (AsanaClient.AsanaException e) {
            if (e.statusCode != 404) {
                throw e;
            }
        }
    }

    private static Asana_Project_State__c cleared(String projectGid) {
        return new Asana_Project_State__c(
            Project_Gid__c = projectGid,
            Webhook_Gid__c = null,
            Webhook_Secret__c = null,
            Handshake_Open_Until__c = null,
            Webhook_Status__c = OFF
        );
    }

    private static Map<String, Asana_Project_State__c> states(Set<String> gids) {
        Map<String, Asana_Project_State__c> result = new Map<String, Asana_Project_State__c>();
        for (Asana_Project_State__c s : [
            SELECT Project_Gid__c, Handshake_Open_Until__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c IN :gids
        ]) {
            result.put(s.Project_Gid__c, s);
        }
        return result;
    }

    private static Id enqueue(AsanaWebhooks job) {
        queued.add(job);
        if (Test.isRunningTest() && (System.isQueueable() || !enqueueInTests)) {
            return null;
        }
        return System.enqueueJob(job);
    }
}
