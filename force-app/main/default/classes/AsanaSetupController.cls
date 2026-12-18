/**
 * Controller of the Get started panel on the Asana Sync Setup tab: an ordered checklist of what is
 * still missing, and the actions that complete it, so an install needs no Anonymous Apex and no
 * trip into Setup.
 *
 * Reads are open to anyone who can see the tab; every action needs "Customize Application".
 */
public with sharing class AsanaSetupController {
    public static final String ADMIN_PERMISSION_SET = 'Asana_Sync_Admin';
    public static final String USER_PERMISSION_SET = 'Asana_User';
    /** Intervals AsanaSetup.schedulePolling accepts, for the panel's picklist. */
    public static final List<Integer> POLLING_INTERVALS = new List<Integer>{ 5, 10, 15, 20, 30, 60 };
    private static final Integer RECENT_LOGS = 15;

    // CronTrigger holds the org's real schedules, which a test cannot create or clear, so tests
    // inject what the panel should see instead.
    @TestVisible
    private static List<Integer> pollingMinutesOverride;
    @TestVisible
    private static String nightlyCheckTimeOverride;

    // ------------------------------------------------------------------ read

    @AuraEnabled
    public static SetupStatus getStatus() {
        AsanaSyncConfig.reload();
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        SetupStatus status = new SetupStatus();
        status.canEdit = canEdit();
        status.hasAdminAccess = assignedCount(ADMIN_PERMISSION_SET, new List<Id>{ UserInfo.getUserId() }) > 0;
        status.connectedAs = settings.Connected_As__c;
        status.workspaceGid = cfg.workspaceGid;
        status.workspaceName = settings.Workspace_Name__c;
        status.intakeProjectGid = cfg.intakeProjectGid;
        status.intakeProjectName = settings.Intake_Project_Name__c;
        status.syncEnabled = cfg.syncEnabled;
        status.subtasksEnabled = cfg.syncSubtasks;
        status.lastPoll = cfg.lastPolledAt == null ? null : cfg.lastPolledAt.format();
        status.pollingIntervals = POLLING_INTERVALS;
        List<Integer> minutes = pollingMinutes();
        // One hourly job per slot, so the interval is the gap between slots; a single job is hourly.
        if (minutes.size() == 1) {
            status.pollingIntervalMinutes = 60;
        } else if (minutes.size() > 1) {
            status.pollingIntervalMinutes = minutes[1] - minutes[0];
        }
        status.nightlyCheckTime = nightlyCheckTime();
        status.projectCount = cfg.projects.size();
        status.fieldMappingCount = cfg.fields.size();
        status.usersWithAccess = usersWithAccess();
        status.outboxPending = [SELECT COUNT() FROM Asana_Outbox__c WHERE Status__c = :AsanaOutbox.PENDING];
        status.outboxFailed = [SELECT COUNT() FROM Asana_Outbox__c WHERE Status__c = :AsanaOutbox.FAILED];
        status.problems = AsanaSetup.checkConfig();
        addInstantSync(cfg, status);
        status.steps = steps(cfg, status);
        status.recentLogs = recentLogs();
        return status;
    }

    // ------------------------------------------------------------------ connect

    /** Step 1: the running admin gets Asana Sync Admin, which carries access to the Asana credential. */
    @AuraEnabled
    public static SetupStatus grantAdminAccessToMe() {
        requireEdit();
        try {
            AsanaSetup.assignPermissionSet(ADMIN_PERMISSION_SET, new List<Id>{ UserInfo.getUserId() });
        } catch (Exception e) {
            throw readable('Could not assign the Asana Sync Admin permission set: ' + e.getMessage());
        }
        return getStatus();
    }

    /** Stores the Asana token in the Asana external credential. The panel then calls connect(). */
    @AuraEnabled
    public static void saveToken(String token) {
        requireEdit();
        try {
            AsanaSetup.storeToken(token);
        } catch (AsanaSetup.SetupException e) {
            throw readable(e.getMessage());
        } catch (Exception e) {
            throw readable(
                'Could not store the token in the Asana external credential: ' +
                    e.getMessage() +
                    ' You can also enter it in Setup -> Named Credentials -> External Credentials -> Asana -> Principals.'
            );
        }
    }

    /**
     * Tests the stored token and remembers whom it belongs to. With a single workspace and none
     * chosen yet, that workspace is chosen.
     */
    @AuraEnabled
    public static ConnectionView connect() {
        requireEdit();
        ConnectionView view = new ConnectionView();
        Map<String, Object> me;
        try {
            me = new AsanaClient().getObject('/users/me?opt_fields=name,workspaces.name');
        } catch (AsanaClient.AsanaException e) {
            if (e.statusCode != 401) {
                throw readable('Could not reach Asana. ' + e.getMessage());
            }
            String credential = AsanaSetup.credentialProblem();
            throw readable(
                credential != null
                    ? credential
                    : 'Asana did not accept the token. Check that it was copied whole and has not been revoked ' +
                      'in Asana, then save it again. ' +
                      e.getMessage()
            );
        } catch (Exception e) {
            throw readable(
                'Could not call Asana: ' +
                    e.getMessage() +
                    ' If the message mentions the credential, give yourself Asana Sync Admin (step 1) and save the token again.'
            );
        }
        view.name = (String) me.get('name');
        view.workspaces = options(me.get('workspaces'));
        Asana_Integration_Settings__c settings = orgDefaults();
        settings.Connected_As__c = view.name == null ? null : view.name.abbreviate(255);
        if (String.isBlank(settings.Workspace_Gid__c) && view.workspaces.size() == 1) {
            settings.Workspace_Gid__c = view.workspaces[0].value;
            settings.Workspace_Name__c = view.workspaces[0].label.abbreviate(255);
        }
        save(settings);
        return view;
    }

    /** The workspaces the stored token reaches, for the workspace picker. */
    @AuraEnabled
    public static List<Option> getWorkspaces() {
        requireEdit();
        try {
            return options(new AsanaClient().getObject('/users/me?opt_fields=workspaces.name').get('workspaces'));
        } catch (Exception e) {
            throw readable('Could not read the Asana workspaces: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static SetupStatus setWorkspace(String workspaceGid, String workspaceName) {
        requireEdit();
        Asana_Integration_Settings__c settings = orgDefaults();
        settings.Workspace_Gid__c = gidOrNull(workspaceGid, 'workspace');
        settings.Workspace_Name__c = workspaceName == null ? null : workspaceName.abbreviate(255);
        save(settings);
        return getStatus();
    }

    /**
     * The Asana project the intake rule creates tasks in; blank removes it. The project gets the
     * "Copado Story" field, which the rule can fill with the story number.
     */
    @AuraEnabled
    public static SetupStatus setIntakeProject(String projectGid, String projectName) {
        requireEdit();
        String gid = gidOrNull(projectGid, 'project');
        String storyFieldGid;
        if (gid != null) {
            try {
                storyFieldGid = AsanaSetup.prepareProject(gid);
            } catch (Exception e) {
                throw readable(
                    'Could not add the "' +
                        AsanaSyncConfig.STORY_FIELD_NAME +
                        '" field to the intake project: ' +
                        e.getMessage()
                );
            }
        }
        Asana_Integration_Settings__c settings = orgDefaults();
        settings.Intake_Project_Gid__c = gid;
        settings.Intake_Story_Field_Gid__c = storyFieldGid;
        settings.Intake_Project_Name__c = String.isBlank(settings.Intake_Project_Gid__c) || projectName == null
            ? null
            : projectName.abbreviate(255);
        save(settings);
        return getStatus();
    }

    // ------------------------------------------------------------------ access

    /** Active users matching a name or email, with whether they can already send to Asana. */
    @AuraEnabled
    public static List<UserView> searchUsers(String term) {
        requireEdit();
        String pattern = '%' + (term == null ? '' : term.trim()) + '%';
        List<User> users = [
            SELECT Id, Name, Email
            FROM User
            WHERE IsActive = TRUE AND UserType = 'Standard' AND (Name LIKE :pattern OR Email LIKE :pattern)
            ORDER BY Name
            LIMIT 50
        ];
        List<Id> ids = new List<Id>(new Map<Id, User>(users).keySet());
        Set<Id> withAccess = assignees(new List<String>{ ADMIN_PERMISSION_SET, USER_PERMISSION_SET }, ids);
        List<UserView> result = new List<UserView>();
        for (User u : users) {
            UserView v = new UserView();
            v.id = u.Id;
            v.name = u.Name;
            v.email = u.Email;
            v.hasAccess = withAccess.contains(u.Id);
            result.add(v);
        }
        return result;
    }

    /** Assigns Asana User to the given users. Returns how many were newly assigned. */
    @AuraEnabled
    public static Integer grantUserAccess(List<Id> userIds) {
        requireEdit();
        if (userIds == null || userIds.isEmpty()) {
            return 0;
        }
        try {
            return AsanaSetup.assignPermissionSet(USER_PERMISSION_SET, userIds);
        } catch (Exception e) {
            throw readable('Could not assign the Asana User permission set: ' + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ run

    @AuraEnabled
    public static SetupStatus setSyncEnabled(Boolean enabled) {
        requireEdit();
        Asana_Integration_Settings__c settings = orgDefaults();
        settings.Sync_Enabled__c = enabled == true;
        save(settings);
        return getStatus();
    }

    /** Subtask sync (Sync_Subtasks__c): first-level Asana subtasks <-> Copado user story tasks. */
    @AuraEnabled
    public static SetupStatus setSubtaskSync(Boolean enabled) {
        requireEdit();
        Asana_Integration_Settings__c settings = orgDefaults();
        settings.Sync_Subtasks__c = enabled == true;
        save(settings);
        return getStatus();
    }

    /** A null or zero interval removes polling; otherwise one of POLLING_INTERVALS. */
    @AuraEnabled
    public static SetupStatus setPolling(Integer intervalMinutes) {
        requireEdit();
        try {
            if (intervalMinutes == null || intervalMinutes == 0) {
                AsanaSetup.unschedulePolling();
            } else {
                AsanaSetup.schedulePolling(intervalMinutes);
            }
        } catch (Exception e) {
            throw readable('Could not change polling: ' + e.getMessage());
        }
        return getStatus();
    }

    /** Null hour or minute removes the nightly check. */
    @AuraEnabled
    public static SetupStatus setNightlyCheck(Integer hour, Integer minute) {
        requireEdit();
        try {
            if (hour == null || minute == null) {
                AsanaSetup.unscheduleNightlyCheck();
            } else {
                AsanaSetup.scheduleNightlyCheck(hour, minute);
            }
        } catch (Exception e) {
            throw readable('Could not change the nightly check: ' + e.getMessage());
        }
        return getStatus();
    }

    @AuraEnabled
    public static Id runPollNow() {
        requireEdit();
        requireSyncOn();
        return AsanaSetup.runPollNow();
    }

    @AuraEnabled
    public static Id runNightlyCheckNow() {
        requireEdit();
        requireSyncOn();
        return AsanaSetup.runNightlyCheckNow();
    }

    // ------------------------------------------------------------------ instant sync

    /** Active Sites with a guest user: any of them can receive the Asana webhooks. */
    @AuraEnabled
    public static List<Option> getSites() {
        requireEdit();
        List<Site> sites = [
            SELECT Id, Name, MasterLabel, SiteType
            FROM Site
            WHERE Status = 'Active' AND GuestUserId != NULL
            ORDER BY MasterLabel
        ];
        Map<String, String> urls = siteUrls(sites);
        List<Option> result = new List<Option>();
        for (Site site : sites) {
            String url = urls.get(shortId(site.Id));
            if (url != null) {
                result.add(new Option(site.Name, site.MasterLabel + ' (' + url + ')'));
            }
        }
        return result;
    }

    /**
     * Turns instant sync on with a Site: its guest user may call the webhook receiver (nothing
     * else), the Automated Process user may use the Asana credential (the poll a webhook starts
     * runs as that user), and the webhooks are registered in the background within seconds.
     */
    @AuraEnabled
    public static SetupStatus enableInstantSync(String siteName) {
        requireEdit();
        requireSyncOn();
        List<Site> sites = [
            SELECT Id, Name, GuestUserId
            FROM Site
            WHERE Name = :siteName AND Status = 'Active'
            LIMIT 1
        ];
        String url = sites.isEmpty() ? null : siteUrls(sites).get(shortId(sites[0].Id));
        if (url == null || sites[0].GuestUserId == null) {
            throw readable('Site "' + siteName + '" was not found, is not active, or has no public URL.');
        }
        List<User> automation = [SELECT Id FROM User WHERE UserType = 'AutomatedProcess' LIMIT 1];
        if (automation.isEmpty()) {
            throw readable('The Automated Process user was not found.');
        }
        try {
            AsanaSetup.assignPermissionSet(AsanaWebhooks.GUEST_PERMISSION_SET, new List<Id>{ sites[0].GuestUserId });
            AsanaSetup.assignPermissionSet(AsanaWebhooks.AUTOMATION_PERMISSION_SET, new List<Id>{ automation[0].Id });
            AsanaWebhooks.enable(sites[0].Name, url);
        } catch (Exception e) {
            throw readable('Could not turn instant sync on: ' + e.getMessage());
        }
        return getStatus();
    }

    /** Turns instant sync off; the scheduled poll goes on as before. */
    @AuraEnabled
    public static SetupStatus disableInstantSync() {
        requireEdit();
        try {
            AsanaWebhooks.disable();
        } catch (Exception e) {
            throw readable('Could not turn instant sync off: ' + e.getMessage());
        }
        return getStatus();
    }

    // SiteDetail.DurableId is the Site's 15-character Id, so both sides are matched on that.
    @TestVisible
    private static String shortId(Id recordId) {
        return String.valueOf(recordId).left(15);
    }

    private static Map<String, String> siteUrls(List<Site> sites) {
        Set<String> ids = new Set<String>();
        for (Site site : sites) {
            ids.add(shortId(site.Id));
        }
        Map<String, String> result = new Map<String, String>();
        for (SiteDetail detail : [SELECT DurableId, SecureUrl FROM SiteDetail WHERE DurableId IN :ids]) {
            if (String.isNotBlank(detail.SecureUrl)) {
                result.put(detail.DurableId.left(15), detail.SecureUrl.removeEnd('/'));
            }
        }
        return result;
    }

    @TestVisible
    private static void addInstantSync(AsanaSyncConfig cfg, SetupStatus status) {
        status.instantSyncSite = cfg.instantSyncSite;
        status.instantSyncUrl = cfg.instantSyncUrl;
        if (!cfg.instantSyncOn()) {
            return;
        }
        List<String> polled = cfg.pollProjectGids();
        status.webhooksTotal = polled.size();
        Map<String, Asana_Project_State__c> byGid = new Map<String, Asana_Project_State__c>();
        for (Asana_Project_State__c s : [
            SELECT Project_Gid__c, Webhook_Status__c, Last_Ring_At__c
            FROM Asana_Project_State__c
            WHERE Project_Gid__c IN :polled
        ]) {
            byGid.put(s.Project_Gid__c, s);
        }
        Datetime lastRing;
        for (String gid : polled) {
            Asana_Project_State__c s = byGid.get(gid);
            String webhookStatus = s == null ? null : s.Webhook_Status__c;
            if (webhookStatus == AsanaWebhooks.ACTIVE) {
                status.webhooksActive++;
            } else {
                status.webhookIssues.add(
                    'Project ' + gid + ': ' + (webhookStatus == null ? 'no webhook yet' : webhookStatus)
                );
            }
            if (s != null && s.Last_Ring_At__c != null && (lastRing == null || s.Last_Ring_At__c > lastRing)) {
                lastRing = s.Last_Ring_At__c;
            }
        }
        status.lastRing = lastRing == null ? null : lastRing.format();
    }

    // ------------------------------------------------------------------ the checklist

    @TestVisible
    private static List<Step> steps(AsanaSyncConfig cfg, SetupStatus status) {
        List<Step> result = new List<Step>();
        result.add(
            step(
                'admin',
                'Give yourself Asana Sync Admin',
                status.hasAdminAccess,
                'It lets your session use the Asana credential (to test it, read projects and run the sync), and it ' +
                'carries the sync log and outbox permissions.',
                false
            )
        );
        result.add(
            step(
                'connect',
                'Connect Asana',
                String.isNotBlank(status.connectedAs),
                'Create a personal access token in Asana (profile picture -> Settings -> Apps -> Developer apps), ideally ' +
                    'for a dedicated Asana user that is a member of the projects to sync, and paste it here. It is stored ' +
                    'encrypted in the Asana external credential and never shown again.',
                false
            )
        );
        result.add(
            step(
                'workspace',
                'Choose the Asana workspace',
                cfg.workspaceGid != null,
                'The workspace or organization whose projects you sync.',
                false
            )
        );
        Boolean projectsReady = !cfg.projects.isEmpty();
        for (AsanaSyncConfig.ProjectMapping p : cfg.projects) {
            projectsReady &= p.storyFieldGid != null && hasStatuses(cfg, p.projectGid);
        }
        result.add(
            step(
                'projects',
                'Map Asana projects to Copado projects',
                projectsReady,
                'In Mappings below: pick each Asana project, its Copado project, and which Copado status each section ' +
                'means. Saving also adds the "Copado Story" field to the Asana project.',
                false
            )
        );
        result.add(
            step(
                'fields',
                'Choose the fields to sync',
                cfg.fields.size() > 0,
                'In Mappings below. Task name, description, status and assignee are suggested; add any Asana custom field.',
                false
            )
        );
        result.add(
            step(
                'polling',
                'Poll Asana on a schedule',
                status.pollingIntervalMinutes != null,
                'Brings Asana changes into Copado, and sends Copado changes of users without Asana User. Polling runs as you.',
                false
            )
        );
        result.add(
            step(
                'nightly',
                'Schedule the nightly check',
                status.nightlyCheckTime != null,
                'Repairs anything the regular sync missed, in both directions, and clears old sync log rows.',
                false
            )
        );
        result.add(
            step(
                'syncOn',
                'Turn the sync on',
                cfg.syncEnabled,
                'Nothing is read from or written to Asana while this is off.',
                false
            )
        );
        result.add(
            step(
                'access',
                'Give Copado users Asana User',
                status.usersWithAccess > 1,
                'Recommended: their Copado changes then reach Asana within seconds instead of at the next poll, and they ' +
                'see the Asana panel on user stories. Asana Viewer gives the panel only.',
                true
            )
        );
        result.add(
            step(
                'intake',
                'Create Asana tasks from Copado (intake)',
                cfg.intakeProjectGid != null,
                'Optional: pick the Asana project your Asana rule creates tasks in when a story\'s Asana Intake is set to ' +
                    '"Send to Asana". The rule names the story in the task\'s "Copado Story" field or at the start of its ' +
                    'name; the sync then links the task and moves it to the story\'s project. The admin guide walks ' +
                    'through the rule.',
                true
            )
        );
        result.add(
            step(
                'instant',
                'Instant sync (optional)',
                status.instantSyncSite != null &&
                    status.webhooksTotal > 0 &&
                    status.webhooksActive == status.webhooksTotal,
                'Asana changes reach Copado within seconds instead of at the next poll. Needs a Salesforce Site (Setup -> ' +
                    'Sites): Asana calls its public URL, which can only ring the sync. The scheduled poll stays as the ' +
                    'safety net. The admin guide explains what the Site\'s guest user can and cannot do.',
                true
            )
        );
        return result;
    }

    private static Boolean hasStatuses(AsanaSyncConfig cfg, String projectGid) {
        for (AsanaSyncConfig.StatusMapping s : cfg.statuses) {
            if (s.projectGid == projectGid && !s.isInert()) {
                return true;
            }
        }
        return false;
    }

    // ------------------------------------------------------------------ helpers

    private static List<LogView> recentLogs() {
        List<LogView> result = new List<LogView>();
        for (Asana_Sync_Log__c log : [
            SELECT CreatedDate, Direction__c, Status__c, Message__c, User_Story__c, User_Story__r.Name
            FROM Asana_Sync_Log__c
            ORDER BY CreatedDate DESC, Name DESC
            LIMIT :RECENT_LOGS
        ]) {
            LogView v = new LogView();
            v.id = log.Id;
            v.happenedAt = log.CreatedDate.format();
            v.direction = log.Direction__c;
            v.status = log.Status__c;
            v.message = log.Message__c == null ? null : log.Message__c.abbreviate(400);
            v.storyId = log.User_Story__c;
            v.storyName = log.User_Story__r?.Name;
            result.add(v);
        }
        return result;
    }

    /** Users who can send to Asana themselves (Asana User or Asana Sync Admin). */
    private static Integer usersWithAccess() {
        Set<Id> ids = new Set<Id>();
        for (String name : new List<String>{ ADMIN_PERMISSION_SET, USER_PERMISSION_SET }) {
            Id permissionSetId = AsanaSetup.permissionSetId(name);
            if (permissionSetId != null) {
                for (PermissionSetAssignment a : [
                    SELECT AssigneeId
                    FROM PermissionSetAssignment
                    WHERE PermissionSetId = :permissionSetId AND Assignee.IsActive = TRUE
                    LIMIT 10000
                ]) {
                    ids.add(a.AssigneeId);
                }
            }
        }
        return ids.size();
    }

    private static Integer assignedCount(String permissionSetName, List<Id> userIds) {
        return assignees(new List<String>{ permissionSetName }, userIds).size();
    }

    private static Set<Id> assignees(List<String> permissionSetNames, List<Id> userIds) {
        Set<Id> result = new Set<Id>();
        for (String name : permissionSetNames) {
            Id permissionSetId = AsanaSetup.permissionSetId(name);
            if (permissionSetId == null) {
                continue;
            }
            for (PermissionSetAssignment a : [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE PermissionSetId = :permissionSetId AND AssigneeId IN :userIds
            ]) {
                result.add(a.AssigneeId);
            }
        }
        return result;
    }

    /** Minutes past the hour that polling runs, ascending. Empty when polling is not scheduled. */
    private static List<Integer> pollingMinutes() {
        if (pollingMinutesOverride != null) {
            return pollingMinutesOverride;
        }
        List<Integer> minutes = new List<Integer>();
        String pattern = AsanaSetup.POLL_SCHEDULE_NAME + ' :%';
        for (CronTrigger job : [SELECT CronExpression FROM CronTrigger WHERE CronJobDetail.Name LIKE :pattern]) {
            List<String> parts = job.CronExpression.split(' ');
            if (parts.size() > 1 && parts[1].isNumeric()) {
                minutes.add(Integer.valueOf(parts[1]));
            }
        }
        minutes.sort();
        return minutes;
    }

    /** "02:25" when the nightly check is scheduled, else null. */
    private static String nightlyCheckTime() {
        if (nightlyCheckTimeOverride != null) {
            return nightlyCheckTimeOverride == '' ? null : nightlyCheckTimeOverride;
        }
        for (CronTrigger job : [
            SELECT CronExpression
            FROM CronTrigger
            WHERE CronJobDetail.Name = :AsanaSetup.NIGHTLY_CHECK_NAME
            LIMIT 1
        ]) {
            List<String> parts = job.CronExpression.split(' ');
            if (parts.size() > 2 && parts[1].isNumeric() && parts[2].isNumeric()) {
                return parts[2].leftPad(2, '0') + ':' + parts[1].leftPad(2, '0');
            }
        }
        return null;
    }

    private static List<Option> options(Object items) {
        List<Option> result = new List<Option>();
        if (items instanceof List<Object>) {
            for (Object item : (List<Object>) items) {
                Map<String, Object> node = (Map<String, Object>) item;
                result.add(new Option((String) node.get('gid'), (String) node.get('name')));
            }
        }
        return result;
    }

    private static String gidOrNull(String gid, String what) {
        if (String.isBlank(gid)) {
            return null;
        }
        if (!gid.trim().isNumeric()) {
            throw readable('That is not an Asana ' + what + ' gid: gids are numbers.');
        }
        return gid.trim();
    }

    private static Asana_Integration_Settings__c orgDefaults() {
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        if (settings.Id == null) {
            settings.SetupOwnerId = UserInfo.getOrganizationId();
        }
        return settings;
    }

    private static void save(Asana_Integration_Settings__c settings) {
        try {
            upsert settings;
        } catch (DmlException e) {
            throw readable('Could not save Asana Integration Settings: ' + e.getDmlMessage(0));
        }
        AsanaSyncConfig.reload();
    }

    private static Step step(String key, String label, Boolean done, String detail, Boolean optional) {
        Step s = new Step();
        s.key = key;
        s.label = label;
        s.done = done == true;
        s.detail = detail;
        s.optional = optional;
        return s;
    }

    private static void requireSyncOn() {
        if (!AsanaSyncConfig.get().syncEnabled) {
            throw readable('The sync is off. Turn it on first.');
        }
    }

    private static void requireEdit() {
        if (!canEdit()) {
            throw readable('Changing the Asana sync needs the "Customize Application" permission.');
        }
    }

    @TestVisible
    private static Boolean canEdit() {
        try {
            return [SELECT PermissionsCustomizeApplication FROM UserPermissionAccess LIMIT 1]
            .PermissionsCustomizeApplication;
        } catch (Exception e) {
            return false;
        }
    }

    /** AuraHandledException hides its message unless setMessage is called. */
    @TestVisible
    private static AuraHandledException readable(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    // ------------------------------------------------------------------ views

    public class SetupStatus {
        @AuraEnabled
        public Boolean canEdit = false;
        @AuraEnabled
        public Boolean hasAdminAccess = false;
        @AuraEnabled
        public String connectedAs;
        @AuraEnabled
        public String workspaceGid;
        @AuraEnabled
        public String workspaceName;
        @AuraEnabled
        public String intakeProjectGid;
        @AuraEnabled
        public String intakeProjectName;
        @AuraEnabled
        public Boolean syncEnabled = false;
        @AuraEnabled
        public Boolean subtasksEnabled = false;
        @AuraEnabled
        public String lastPoll;
        @AuraEnabled
        public Integer pollingIntervalMinutes;
        @AuraEnabled
        public List<Integer> pollingIntervals = new List<Integer>();
        @AuraEnabled
        public String nightlyCheckTime;
        @AuraEnabled
        public Integer projectCount = 0;
        @AuraEnabled
        public Integer fieldMappingCount = 0;
        @AuraEnabled
        public Integer usersWithAccess = 0;
        @AuraEnabled
        public Integer outboxPending = 0;
        @AuraEnabled
        public Integer outboxFailed = 0;
        @AuraEnabled
        public List<String> problems = new List<String>();
        @AuraEnabled
        public List<Step> steps = new List<Step>();
        @AuraEnabled
        public List<LogView> recentLogs = new List<LogView>();
        /** Instant sync: the Site receiving Asana webhooks, or null when it is off. */
        @AuraEnabled
        public String instantSyncSite;
        @AuraEnabled
        public String instantSyncUrl;
        @AuraEnabled
        public Integer webhooksActive = 0;
        @AuraEnabled
        public Integer webhooksTotal = 0;
        @AuraEnabled
        public List<String> webhookIssues = new List<String>();
        @AuraEnabled
        public String lastRing;
    }

    public class Step {
        @AuraEnabled
        public String key;
        @AuraEnabled
        public String label;
        @AuraEnabled
        public Boolean done;
        @AuraEnabled
        public String detail;
        /** Recommended, not required: it does not hold the setup back from being complete. */
        @AuraEnabled
        public Boolean optional;
    }

    public class ConnectionView {
        @AuraEnabled
        public String name;
        @AuraEnabled
        public List<Option> workspaces = new List<Option>();
    }

    public class Option {
        @AuraEnabled
        public String value;
        @AuraEnabled
        public String label;

        public Option(String value, String label) {
            this.value = value;
            this.label = label == null ? value : label;
        }
    }

    public class UserView {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String email;
        @AuraEnabled
        public Boolean hasAccess;
    }

    public class LogView {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String happenedAt;
        @AuraEnabled
        public String direction;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public String message;
        @AuraEnabled
        public Id storyId;
        @AuraEnabled
        public String storyName;
    }
}
