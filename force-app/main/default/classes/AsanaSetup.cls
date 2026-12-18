/**
 * Admin helpers. The Get started panel on the Asana Sync Setup tab calls these, so a normal setup
 * needs no Anonymous Apex. They stay public for scripting and support:
 *
 *   System.debug(AsanaSetup.testConnection());
 *   for (String p : AsanaSetup.checkConfig()) System.debug(p);
 *   AsanaSetup.runPollNow();
 *   AsanaSetup.schedulePolling(15);         // Asana -> Copado every 15 minutes
 *   AsanaSetup.scheduleNightlyCheck(2, 25); // drift check and repair every night at 02:25
 */
public with sharing class AsanaSetup {
    /** Every poll schedule's name starts with this, so they can be found and removed together. */
    public static final String POLL_SCHEDULE_NAME = 'Asana poll';
    public static final String NIGHTLY_CHECK_NAME = 'Asana nightly check';
    /** Developer name of the external credential and its named principal. */
    public static final String CREDENTIAL = 'Asana';
    /** Developer name of the named credential every callout goes through. */
    public static final String NAMED_CREDENTIAL = 'Asana_API';
    /** First poll minute, kept off the top of the hour when many jobs start. */
    private static final Integer FIRST_MINUTE = 4;

    @TestVisible
    private static Integer pollScheduleCountOverride;
    @TestVisible
    private static Boolean nightlyCheckScheduledOverride;
    /** Tests cannot store credentials; they check what would have been stored here instead. */
    @TestVisible
    private static String storedTokenForTest;
    /** Tests cannot read named credentials; they set the callout options to check here. */
    @TestVisible
    private static CalloutOptions calloutOptionsOverride;

    public class SetupException extends Exception {
    }

    /** The two named-credential options that decide whether the token reaches Asana. */
    @TestVisible
    private class CalloutOptions {
        Boolean generateAuthorizationHeader;
        Boolean allowFormulasInHeader;

        @TestVisible
        CalloutOptions(Boolean generateAuthorizationHeader, Boolean allowFormulasInHeader) {
            this.generateAuthorizationHeader = generateAuthorizationHeader;
            this.allowFormulasInHeader = allowFormulasInHeader;
        }
    }

    /**
     * The token reaches Asana through the external credential's formula header
     * (Authorization: Bearer {token}). Salesforce only evaluates that formula when the Asana API
     * named credential has "Allow Formulas in HTTP Header" on and "Generate Authorization Header"
     * off; otherwise every call reaches Asana without the token and fails with 401. Returns what
     * to change in Setup, or null when the options are right or cannot be read.
     */
    public static String credentialProblem() {
        CalloutOptions options = calloutOptionsOverride;
        if (options == null && !Test.isRunningTest()) {
            try {
                ConnectApi.NamedCredential named = ConnectApi.NamedCredentials.getNamedCredential(
                    namespacePrefix() + NAMED_CREDENTIAL
                );
                if (named != null && named.calloutOptions != null) {
                    options = new CalloutOptions(
                        named.calloutOptions.generateAuthorizationHeader,
                        named.calloutOptions.allowMergeFieldsInHeader
                    );
                }
            } catch (Exception e) {
                options = null; // no access to Setup data: say nothing rather than guess
            }
        }
        if (options == null) {
            return null;
        }
        List<String> fixes = new List<String>();
        if (options.generateAuthorizationHeader == true) {
            fixes.add('turn off "Generate Authorization Header"');
        }
        if (options.allowFormulasInHeader == false) {
            fixes.add('turn on "Allow Formulas in HTTP Header"');
        }
        if (fixes.isEmpty()) {
            return null;
        }
        return 'The "Asana API" named credential does not send the Asana token, so Asana refuses every call. ' +
            'In Setup, open Named Credentials > Asana API > Edit, ' +
            String.join(fixes, ' and ') +
            ', then save. The stored token stays as it is.';
    }

    /** Who the stored token belongs to, and the workspaces it reaches. Never shows the token. */
    public static String testConnection() {
        Map<String, Object> me = new AsanaClient().getObject('/users/me?opt_fields=name,workspaces.name');
        List<Object> workspaces = me.get('workspaces') instanceof List<Object>
            ? (List<Object>) me.get('workspaces')
            : new List<Object>();
        return 'Connected to Asana as ' +
            me.get('name') +
            ' (' +
            workspaces.size() +
            ' workspace' +
            (workspaces.size() == 1 ? '' : 's') +
            ').';
    }

    /**
     * Stores an Asana personal access token (or service account token) in the Asana external
     * credential's named principal, creating or replacing it. The token is encrypted by Salesforce
     * and never readable again; callouts use it through the Asana_API named credential.
     */
    public static void storeToken(String token) {
        if (String.isBlank(token) || token.trim().containsWhitespace()) {
            throw new SetupException('Paste the Asana token exactly as Asana showed it, without spaces.');
        }
        if (Test.isRunningTest()) {
            storedTokenForTest = token.trim();
            return;
        }
        ConnectApi.CredentialInput input = new ConnectApi.CredentialInput();
        input.externalCredential = namespacePrefix() + CREDENTIAL;
        input.principalName = CREDENTIAL;
        input.principalType = ConnectApi.CredentialPrincipalType.NamedPrincipal;
        input.authenticationProtocol = ConnectApi.CredentialAuthenticationProtocol.Custom;
        ConnectApi.CredentialValueInput value = new ConnectApi.CredentialValueInput();
        value.value = token.trim();
        value.encrypted = true;
        input.credentials = new Map<String, ConnectApi.CredentialValueInput>{ 'Token' => value };
        Boolean exists = false;
        try {
            ConnectApi.Credential current = ConnectApi.NamedCredentials.getCredential(
                input.externalCredential,
                CREDENTIAL,
                ConnectApi.CredentialPrincipalType.NamedPrincipal
            );
            exists = current != null && current.credentials != null && current.credentials.containsKey('Token');
        } catch (Exception e) {
            exists = false;
        }
        if (exists) {
            ConnectApi.NamedCredentials.updateCredential(input);
        } else {
            ConnectApi.NamedCredentials.createCredential(input);
        }
    }

    /**
     * Makes sure the project has the "Copado Story" text field, where the sync writes the story
     * number and status. It is created on the project only (not in the workspace's field library).
     * Asana allows two fields with the same name on a project, so an existing one is reused.
     * Returns the field's gid.
     */
    public static String prepareProject(String projectGid) {
        AsanaClient client = new AsanaClient();
        String path =
            '/projects/' +
            projectGid +
            '/custom_field_settings?opt_fields=custom_field.name,custom_field.resource_subtype&limit=100';
        String offset;
        do {
            AsanaClient.ListPage page = client.getPage(path, offset);
            for (Object item : page.data) {
                Map<String, Object> field = (Map<String, Object>) ((Map<String, Object>) item).get('custom_field');
                if (
                    field != null &&
                    field.get('name') == AsanaSyncConfig.STORY_FIELD_NAME &&
                    field.get('resource_subtype') == 'text'
                ) {
                    return (String) field.get('gid');
                }
            }
            offset = page.nextOffset;
        } while (offset != null);
        Map<String, Object> created = (Map<String, Object>) client.send(
            'POST',
            '/projects/' + projectGid + '/addCustomFieldSetting?opt_fields=custom_field.name',
            new Map<String, Object>{
                'custom_field' => new Map<String, Object>{
                    'name' => AsanaSyncConfig.STORY_FIELD_NAME,
                    'resource_subtype' => 'text',
                    'description' => 'Copado user story linked to this task. Written by the Asana Copado Sync.'
                },
                'is_important' => true
            }
        );
        Map<String, Object> field = created == null ? null : (Map<String, Object>) created.get('custom_field');
        if (field == null || field.get('gid') == null) {
            throw new SetupException('Asana did not return the new "' + AsanaSyncConfig.STORY_FIELD_NAME + '" field.');
        }
        return (String) field.get('gid');
    }

    /** Starts a poll now, or returns null when one is already queued or running. */
    public static Id runPollNow() {
        return AsanaPollGate.start();
    }

    public static Id runNightlyCheckNow() {
        return System.enqueueJob(new AsanaNightlyCheck());
    }

    /**
     * Polls Asana every `intervalMinutes` (5, 10, 15, 20, 30 or 60) by scheduling one hourly job
     * per slot, e.g. 15 -> :04, :19, :34, :49. Replaces any existing poll schedules.
     */
    public static List<Id> schedulePolling(Integer intervalMinutes) {
        if (intervalMinutes == null || intervalMinutes < 5 || Math.mod(60, intervalMinutes) != 0) {
            throw new IllegalArgumentException('intervalMinutes must be 5, 10, 15, 20, 30 or 60.');
        }
        unschedulePolling();
        List<Id> jobIds = new List<Id>();
        for (Integer minute = Math.mod(FIRST_MINUTE, intervalMinutes); minute < 60; minute += intervalMinutes) {
            jobIds.add(
                System.schedule(
                    POLL_SCHEDULE_NAME + ' :' + String.valueOf(minute).leftPad(2, '0'),
                    '0 ' + minute + ' * * * ?',
                    new AsanaPollSchedule()
                )
            );
        }
        return jobIds;
    }

    /** Removes every poll schedule. Returns how many were removed. */
    public static Integer unschedulePolling() {
        String pattern = POLL_SCHEDULE_NAME + ' :%';
        Integer removed = 0;
        for (CronTrigger job : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name LIKE :pattern]) {
            System.abortJob(job.Id);
            removed++;
        }
        return removed;
    }

    /** Runs AsanaNightlyCheck every day at hour:minute in the org's time zone. Replaces an existing one. */
    public static Id scheduleNightlyCheck(Integer hour, Integer minute) {
        if (hour == null || hour < 0 || hour > 23 || minute == null || minute < 0 || minute > 59) {
            throw new IllegalArgumentException('hour must be 0-23 and minute 0-59.');
        }
        unscheduleNightlyCheck();
        return System.schedule(
            NIGHTLY_CHECK_NAME,
            '0 ' + minute + ' ' + hour + ' * * ?',
            new AsanaNightlyCheckSchedule()
        );
    }

    public static Boolean unscheduleNightlyCheck() {
        Boolean removed = false;
        for (CronTrigger job : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :NIGHTLY_CHECK_NAME]) {
            System.abortJob(job.Id);
            removed = true;
        }
        return removed;
    }

    /**
     * Assigns a permission set of this package (e.g. Asana_User) to the given users, skipping
     * those who already have it. Returns how many were assigned.
     */
    public static Integer assignPermissionSet(String permissionSetName, List<Id> userIds) {
        Id permissionSetId = permissionSetId(permissionSetName);
        if (permissionSetId == null) {
            throw new SetupException('Permission set ' + permissionSetName + ' was not found.');
        }
        Set<Id> already = new Set<Id>();
        for (PermissionSetAssignment a : [
            SELECT AssigneeId
            FROM PermissionSetAssignment
            WHERE PermissionSetId = :permissionSetId AND AssigneeId IN :userIds
        ]) {
            already.add(a.AssigneeId);
        }
        List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
        for (Id userId : new Set<Id>(userIds)) {
            if (!already.contains(userId)) {
                assignments.add(new PermissionSetAssignment(PermissionSetId = permissionSetId, AssigneeId = userId));
            }
        }
        insert assignments;
        return assignments.size();
    }

    /** Id of a permission set of this package (e.g. Asana_User), or null when it is not installed. */
    public static Id permissionSetId(String permissionSetName) {
        String name = permissionSetName;
        String ns = namespace();
        for (PermissionSet p : [SELECT Id FROM PermissionSet WHERE Name = :name AND NamespacePrefix = :ns LIMIT 1]) {
            return p.Id;
        }
        return null;
    }

    /** Lists everything that would stop the sync from working. Empty list = ready. */
    public static List<String> checkConfig() {
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        List<String> problems = new List<String>(cfg.problems);
        String credential = credentialProblem();
        if (credential != null) {
            problems.add(credential);
        }
        if (!cfg.syncEnabled) {
            problems.add('The sync is switched off (Sync Enabled in Asana Integration Settings).');
        }
        if (cfg.workspaceGid == null) {
            problems.add('No Asana workspace is chosen. Pick one in the Get started panel.');
        }
        if (cfg.projects.isEmpty()) {
            problems.add('No Asana project is mapped to a Copado project.');
        }
        if (pollScheduleCount() == 0) {
            problems.add(
                'Polling is not scheduled, so Asana changes never reach Copado. Schedule it in the Get started panel.'
            );
        }
        if (!nightlyCheckScheduled()) {
            problems.add('The nightly check is not scheduled, so drift the regular sync misses is never repaired.');
        }
        Integer failed = [SELECT COUNT() FROM Asana_Outbox__c WHERE Status__c = :AsanaOutbox.FAILED];
        if (failed > 0) {
            problems.add(
                failed +
                    ' Copado change(s) could not be sent to Asana after every retry (Asana Outbox, Status Failed). ' +
                    'The next change to each story sends it again.'
            );
        }

        Set<String> projectNames = new Set<String>();
        for (AsanaSyncConfig.ProjectMapping p : cfg.projects) {
            if (String.isNotBlank(p.copadoProjectName)) {
                projectNames.add(p.copadoProjectName);
            }
        }
        Map<String, Integer> projectCounts = new Map<String, Integer>();
        for (copado__Project__c p : [SELECT Name FROM copado__Project__c WHERE Name IN :projectNames]) {
            String key = p.Name.toLowerCase();
            projectCounts.put(key, projectCounts.containsKey(key) ? projectCounts.get(key) + 1 : 1);
        }
        String statusField = cfg.statusField();
        Set<String> activeStatuses = new Set<String>();
        if (statusField != null) {
            for (
                Schema.PicklistEntry entry : Schema.SObjectType.copado__User_Story__c.fields.getMap()
                    .get(statusField.toLowerCase())
                    .getDescribe()
                    .getPicklistValues()
            ) {
                if (entry.isActive()) {
                    activeStatuses.add(entry.getValue().toLowerCase());
                }
            }
        }
        for (AsanaSyncConfig.ProjectMapping p : cfg.projects) {
            Integer count = p.copadoProjectName == null ? null : projectCounts.get(p.copadoProjectName.toLowerCase());
            if (count == null) {
                problems.add('Asana ' + p.label() + ': Copado project "' + p.copadoProjectName + '" does not exist.');
            } else if (count > 1) {
                problems.add(
                    'Asana ' + p.label() + ': more than one Copado project is named "' + p.copadoProjectName + '".'
                );
            }
            if (p.storyFieldGid == null) {
                problems.add(
                    'Asana ' +
                        p.label() +
                        ' has no "' +
                        AsanaSyncConfig.STORY_FIELD_NAME +
                        '" field yet, so tasks do not show their story. ' +
                        'Use Prepare Asana in the Get started panel.'
                );
            }
            if (p.statusSource == AsanaSyncConfig.STATUS_FROM_FIELD && p.statusFieldGid == null) {
                problems.add('Asana ' + p.label() + ' reads its status from a field, but no field is chosen.');
            }
            Boolean hasStatuses = false;
            for (AsanaSyncConfig.StatusMapping s : cfg.statuses) {
                if (s.projectGid != p.projectGid || s.isInert()) {
                    continue;
                }
                hasStatuses = true;
                if (
                    statusField != null &&
                    (s.copadoStatus == null || !activeStatuses.contains(s.copadoStatus.toLowerCase()))
                ) {
                    problems.add(
                        'Asana ' +
                            p.label() +
                            ': status mapping "' +
                            s.valueName +
                            '" -> "' +
                            s.copadoStatus +
                            '" is not an active value of ' +
                            statusField +
                            '.'
                    );
                }
            }
            if (statusField != null && !hasStatuses) {
                problems.add('Asana ' + p.label() + ' has no status mappings, so status does not sync for it.');
            }
        }
        return problems;
    }

    /** "ns__" inside a namespaced package, "" otherwise. */
    public static String namespacePrefix() {
        String ns = namespace();
        return ns == null ? '' : ns + '__';
    }

    private static String namespace() {
        String self = AsanaSetup.class.getName();
        return self.contains('.') ? self.substringBefore('.') : null;
    }

    private static Boolean nightlyCheckScheduled() {
        if (nightlyCheckScheduledOverride != null) {
            return nightlyCheckScheduledOverride;
        }
        return [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :NIGHTLY_CHECK_NAME] > 0;
    }

    private static Integer pollScheduleCount() {
        if (pollScheduleCountOverride != null) {
            return pollScheduleCountOverride;
        }
        String pattern = POLL_SCHEDULE_NAME + ' :%';
        return [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name LIKE :pattern];
    }
}
