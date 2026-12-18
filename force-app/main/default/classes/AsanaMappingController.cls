/**
 * Controller of the Mappings section of the Asana Sync Setup tab. Reads the current mappings and
 * the Asana projects, sections and custom fields to choose from, and saves mappings as
 * Asana_Project_Mapping__mdt, Asana_Status_Mapping__mdt and Asana_Field_Mapping__mdt records
 * through a metadata deployment, so they can be promoted between orgs like any other metadata.
 *
 * Custom metadata records cannot be deleted from Apex: a removed project or field mapping is saved
 * inactive, and a removed status row inert (used in neither direction).
 */
public with sharing class AsanaMappingController {
    private static final Set<String> DIRECTIONS = new Set<String>{
        AsanaSyncConfig.DIR_INBOUND,
        AsanaSyncConfig.DIR_OUTBOUND,
        AsanaSyncConfig.DIR_BIDIRECTIONAL
    };
    private static final Integer MAX_PAGES = 20;

    /** Groups of section-name keywords, each with the Copado statuses it suggests (first present wins). */
    private static final List<List<String>> SUGGESTIONS = new List<List<String>>{
        new List<String>{ 'done|complete|completed|finished|closed|shipped|released|live', 'Completed|Done' },
        new List<String>{ 'cancel|cancelled|canceled|rejected|won\'t|wontfix|declined', 'Cancelled|Rejected' },
        new List<String>{
            'review|qa|test|testing|verify|uat|validation',
            'Ready for Testing|Testing In Progress|In Review'
        },
        new List<String>{ 'progress|doing|wip|working|development|building|active|started', 'In Progress' },
        new List<String>{
            'to do|todo|ready|next|selected|planned|up next|sprint',
            'Ready for Development|To Do|Approved'
        },
        new List<String>{ 'backlog|icebox|later|ideas|untitled|inbox|new|triage|draft', 'Backlog|Draft' }
    };

    @TestVisible
    private static Metadata.DeployContainer lastContainer;
    @TestVisible
    private static List<Asana_Project_Mapping__mdt> projectRecordsOverride;
    @TestVisible
    private static List<Asana_Status_Mapping__mdt> statusRecordsOverride;
    @TestVisible
    private static List<Asana_Field_Mapping__mdt> fieldRecordsOverride;

    // ------------------------------------------------------------------ read

    @AuraEnabled
    public static MappingState getState() {
        AsanaSyncConfig.reload();
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        MappingState state = new MappingState();
        state.canEdit = canEdit();
        state.workspaceGid = cfg.workspaceGid;

        Map<String, ProjectView> projects = new Map<String, ProjectView>();
        for (Asana_Project_Mapping__mdt m : projectRecords()) {
            if (m.Active__c && String.isNotBlank(m.Project_Gid__c)) {
                ProjectView p = new ProjectView();
                p.projectGid = m.Project_Gid__c;
                p.projectName = m.Project_Name__c;
                p.copadoProjectName = m.Copado_Project_Name__c;
                p.statusSource = String.isBlank(m.Status_Source__c)
                    ? AsanaSyncConfig.STATUS_FROM_SECTION
                    : m.Status_Source__c;
                p.statusFieldGid = m.Status_Field_Gid__c;
                p.storyFieldGid = m.Story_Field_Gid__c;
                projects.put(p.projectGid, p);
            }
        }
        for (Asana_Status_Mapping__mdt m : statusRecords()) {
            ProjectView p = projects.get(m.Project_Gid__c);
            if (p == null || (m.Outbound_Only__c && !m.Outbound_Target__c)) {
                continue; // inactive project, or a removed (inert) row
            }
            StatusView s = new StatusView();
            s.valueGid = m.Asana_Value_Gid__c;
            s.valueName = m.Asana_Value_Name__c;
            s.copadoStatus = m.Copado_Status__c;
            s.completesTask = m.Completes_Task__c;
            s.outboundTarget = m.Outbound_Target__c;
            s.outboundOnly = m.Outbound_Only__c;
            p.statuses.add(s);
        }
        state.projects = projects.values();

        for (Asana_Field_Mapping__mdt m : fieldRecords()) {
            if (
                m.Active__c &&
                (String.isBlank(m.Target_Object__c) || m.Target_Object__c == AsanaSyncConfig.TARGET_USER_STORY)
            ) {
                state.fields.add(
                    fieldView(
                        m.Asana_Field__c,
                        m.Copado_Field__c,
                        m.Direction__c,
                        m.Custom_Field_Gid__c,
                        m.Custom_Field_Name__c,
                        m.Custom_Field_Type__c
                    )
                );
            }
        }
        if (state.fields.isEmpty()) {
            state.fields = suggestedFields();
            state.fieldsSuggested = !state.fields.isEmpty();
        }

        for (AsanaFieldCatalog.Entry e : AsanaFieldCatalog.ENTRIES) {
            CatalogEntryView v = new CatalogEntryView();
            v.key = e.key;
            v.label = e.label;
            v.help = e.help;
            v.outbound = e.outbound;
            state.catalog.add(v);
        }
        state.compatibleFields = compatibleFields();
        for (copado__Project__c p : [SELECT Name FROM copado__Project__c ORDER BY Name LIMIT 2000]) {
            state.copadoProjects.add(p.Name);
        }
        state.copadoStatuses = statusValues();
        return state;
    }

    /** The workspace's active projects, by name. */
    @AuraEnabled
    public static List<OptionView> getAsanaProjects() {
        String workspaceGid = AsanaSyncConfig.get().workspaceGid;
        if (workspaceGid == null) {
            throw readable('Choose the Asana workspace first.');
        }
        List<OptionView> result = new List<OptionView>();
        try {
            for (
                Object item : all('/projects?workspace=' + workspaceGid + '&archived=false&opt_fields=name&limit=100')
            ) {
                Map<String, Object> node = (Map<String, Object>) item;
                result.add(new OptionView((String) node.get('gid'), (String) node.get('name')));
            }
        } catch (Exception e) {
            throw readable('Could not read the Asana projects: ' + e.getMessage());
        }
        result.sort();
        return result;
    }

    /** A project's sections and custom fields, with a suggested Copado status for each section and option. */
    @AuraEnabled
    public static ProjectDetails getProjectDetails(String projectGid) {
        if (String.isBlank(projectGid) || !projectGid.isNumeric()) {
            throw readable('That is not an Asana project gid.');
        }
        List<String> statuses = statusValues();
        ProjectDetails details = new ProjectDetails();
        try {
            for (Object item : all('/projects/' + projectGid + '/sections?opt_fields=name&limit=100')) {
                Map<String, Object> node = (Map<String, Object>) item;
                details.sections.add(
                    suggested(new OptionView((String) node.get('gid'), (String) node.get('name')), statuses)
                );
            }
            for (
                Object item : all(
                    '/projects/' +
                        projectGid +
                        '/custom_field_settings?limit=100&opt_fields=' +
                        AsanaClient.encode(
                            'custom_field.name,custom_field.resource_subtype,custom_field.enum_options.name,custom_field.enum_options.enabled'
                        )
                )
            ) {
                Map<String, Object> field = (Map<String, Object>) ((Map<String, Object>) item).get('custom_field');
                if (field == null) {
                    continue;
                }
                CustomFieldView v = new CustomFieldView();
                v.gid = (String) field.get('gid');
                v.name = (String) field.get('name');
                v.type = (String) field.get('resource_subtype');
                if (field.get('enum_options') instanceof List<Object>) {
                    for (Object o : (List<Object>) field.get('enum_options')) {
                        Map<String, Object> option = (Map<String, Object>) o;
                        if (option.get('enabled') != false) {
                            v.options.add(
                                suggested(
                                    new OptionView((String) option.get('gid'), (String) option.get('name')),
                                    statuses
                                )
                            );
                        }
                    }
                }
                if (v.name == AsanaSyncConfig.STORY_FIELD_NAME && v.type == 'text') {
                    details.storyFieldGid = details.storyFieldGid == null ? v.gid : details.storyFieldGid;
                } else {
                    details.customFields.add(v);
                }
            }
        } catch (Exception e) {
            throw readable('Could not read the Asana project: ' + e.getMessage());
        }
        return details;
    }

    // ------------------------------------------------------------------ save

    @AuraEnabled
    public static SaveResult save(String payloadJson) {
        SaveResult result = new SaveResult();
        if (!canEdit()) {
            result.errors.add('Changing mappings needs the "Customize Application" permission.');
            return result;
        }
        Payload payload;
        try {
            payload = (Payload) JSON.deserialize(payloadJson, Payload.class);
        } catch (Exception e) {
            result.errors.add('Could not read the changes: ' + e.getMessage());
            return result;
        }
        if (payload.projects == null) {
            payload.projects = new List<ProjectInput>();
        }
        if (payload.fields == null) {
            payload.fields = new List<FieldInput>();
        }
        result.errors.addAll(validate(payload));
        if (!result.errors.isEmpty()) {
            return result;
        }

        // "Prepare Asana": every mapped project gets its "Copado Story" field. Callouts come before
        // the deployment is enqueued.
        for (ProjectInput p : payload.projects) {
            if (String.isBlank(p.storyFieldGid)) {
                try {
                    p.storyFieldGid = AsanaSetup.prepareProject(p.projectGid);
                    result.prepared.add(p.projectName == null ? p.projectGid : p.projectName);
                } catch (Exception e) {
                    result.errors.add(
                        'Could not add the "' +
                            AsanaSyncConfig.STORY_FIELD_NAME +
                            '" field to Asana project ' +
                            label(p) +
                            ': ' +
                            e.getMessage()
                    );
                }
            }
        }
        if (!result.errors.isEmpty()) {
            return result;
        }

        Metadata.DeployContainer container = new Metadata.DeployContainer();
        for (Metadata.CustomMetadata record : buildRecords(payload)) {
            container.addMetadata(record);
        }
        if (Test.isRunningTest()) {
            lastContainer = container;
            result.jobId = 'test-deployment';
        } else {
            result.jobId = Metadata.Operations.enqueueDeployment(
                container,
                new AsanaMappingDeployCallback(summarize(payload))
            );
        }
        return result;
    }

    /** Whether the save started by save() has finished: reads the log row its callback writes. */
    @AuraEnabled
    public static SaveStatus getSaveStatus(String jobId) {
        SaveStatus status = new SaveStatus();
        try {
            jobId = String.valueOf(Id.valueOf(jobId)); // stored in the 18-character form
        } catch (Exception e) {
            return status;
        }
        for (Asana_Sync_Log__c log : [
            SELECT Status__c, Message__c
            FROM Asana_Sync_Log__c
            WHERE Job_Id__c = :jobId AND Direction__c = :AsanaSyncLogger.CONFIG
            ORDER BY CreatedDate DESC
            LIMIT 1
        ]) {
            status.done = true;
            status.success = log.Status__c == AsanaSyncLogger.SUCCESS;
            status.message = log.Message__c;
        }
        return status;
    }

    // ------------------------------------------------------------------ validation

    @TestVisible
    private static List<String> validate(Payload payload) {
        List<String> errors = new List<String>();
        Set<String> copadoProjects = new Set<String>();
        for (ProjectInput p : payload.projects) {
            if (String.isNotBlank(p.copadoProjectName)) {
                copadoProjects.add(p.copadoProjectName);
            }
        }
        Set<String> existingProjects = new Set<String>();
        for (copado__Project__c p : [SELECT Name FROM copado__Project__c WHERE Name IN :copadoProjects]) {
            existingProjects.add(p.Name.toLowerCase());
        }
        Set<String> activeStatuses = new Set<String>(statusValues());
        Set<String> seenProjects = new Set<String>();
        for (ProjectInput p : payload.projects) {
            String subject = 'Asana project ' + label(p) + ': ';
            if (String.isBlank(p.projectGid) || !p.projectGid.isNumeric()) {
                errors.add(subject + 'choose a project.');
                continue;
            }
            if (!seenProjects.add(p.projectGid)) {
                errors.add(subject + 'is mapped twice.');
            }
            if (String.isBlank(p.copadoProjectName)) {
                errors.add(subject + 'choose its Copado project.');
            } else if (!existingProjects.contains(p.copadoProjectName.toLowerCase())) {
                errors.add(subject + 'Copado project "' + p.copadoProjectName + '" does not exist.');
            }
            if (p.statusSource == AsanaSyncConfig.STATUS_FROM_FIELD) {
                if (String.isBlank(p.statusFieldGid)) {
                    errors.add(subject + 'choose the single-select field that holds the status.');
                }
            } else if (p.statusSource != null && p.statusSource != AsanaSyncConfig.STATUS_FROM_SECTION) {
                errors.add(subject + 'unknown status source "' + p.statusSource + '".');
            }
            Map<String, String> sectionOf = new Map<String, String>();
            Integer mapped = 0;
            for (SectionInput s : p.sections == null ? new List<SectionInput>() : p.sections) {
                if (String.isBlank(s.copadoStatus)) {
                    continue;
                }
                mapped++;
                if (!activeStatuses.contains(s.copadoStatus)) {
                    errors.add(subject + '"' + s.copadoStatus + '" is not an active Copado status.');
                }
                if (!sectionOf.containsKey(s.copadoStatus)) {
                    sectionOf.put(s.copadoStatus, s.valueName);
                }
            }
            if (mapped == 0) {
                errors.add(
                    subject +
                        'map at least one ' +
                        (p.statusSource == AsanaSyncConfig.STATUS_FROM_FIELD ? 'option' : 'section') +
                        ' to a Copado status.'
                );
            }
            for (ExtraInput x : p.extras == null ? new List<ExtraInput>() : p.extras) {
                if (String.isBlank(x.copadoStatus) || String.isBlank(x.valueGid)) {
                    continue;
                }
                if (!activeStatuses.contains(x.copadoStatus)) {
                    errors.add(subject + '"' + x.copadoStatus + '" is not an active Copado status.');
                } else if (sectionOf.containsKey(x.copadoStatus)) {
                    errors.add(
                        subject + '"' + x.copadoStatus + '" already goes to "' + sectionOf.get(x.copadoStatus) + '".'
                    );
                }
            }
        }

        Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        Set<String> inboundTargets = new Set<String>();
        Integer statusMappings = 0;
        for (FieldInput f : payload.fields) {
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(f.asanaField);
            String subject =
                'Field mapping ' +
                (entry == null ? f.asanaField : entry.label) +
                ' -> ' +
                f.copadoField +
                ': ';
            if (entry == null) {
                errors.add(subject + 'unknown Asana field.');
                continue;
            }
            if (
                entry.key == AsanaFieldCatalog.CUSTOM_FIELD &&
                (String.isBlank(f.customFieldGid) || String.isBlank(f.customFieldType))
            ) {
                errors.add(subject + 'choose the Asana custom field.');
                continue;
            }
            if (!DIRECTIONS.contains(f.direction)) {
                errors.add(subject + 'choose a direction.');
            } else if (!entry.outbound && f.direction != AsanaSyncConfig.DIR_INBOUND) {
                errors.add(subject + entry.label + ' can only be copied from Asana to Copado.');
            }
            Schema.SObjectField token = String.isBlank(f.copadoField)
                ? null
                : storyFields.get(f.copadoField.toLowerCase());
            if (token == null) {
                errors.add(subject + 'choose a Copado field.');
                continue;
            }
            if (!AsanaFieldCatalog.isCompatible(entry, f.customFieldType, token.getDescribe())) {
                errors.add(subject + 'the Copado field cannot hold this Asana field.');
            }
            if (f.direction != AsanaSyncConfig.DIR_OUTBOUND && !inboundTargets.add(f.copadoField.toLowerCase())) {
                errors.add(subject + 'another mapping already writes this Copado field.');
            }
            if (entry.key == AsanaFieldCatalog.STATUS) {
                statusMappings++;
            }
        }
        if (statusMappings > 1) {
            errors.add('Map Status only once.');
        }
        return errors;
    }

    // ------------------------------------------------------------------ records

    @TestVisible
    private static List<Metadata.CustomMetadata> buildRecords(Payload payload) {
        String ns = AsanaSetup.namespacePrefix();
        List<Metadata.CustomMetadata> records = new List<Metadata.CustomMetadata>();

        Set<String> keptProjects = new Set<String>();
        for (ProjectInput p : payload.projects) {
            keptProjects.add(p.projectGid);
            records.add(
                record(
                    ns + 'Asana_Project_Mapping',
                    'P_' + p.projectGid,
                    p.projectName,
                    new Map<String, Object>{
                        ns + 'Project_Gid__c' => p.projectGid,
                        ns + 'Project_Name__c' => p.projectName == null ? null : p.projectName.abbreviate(255),
                        ns + 'Copado_Project_Name__c' => p.copadoProjectName,
                        ns + 'Status_Source__c' => p.statusSource == AsanaSyncConfig.STATUS_FROM_FIELD
                            ? AsanaSyncConfig.STATUS_FROM_FIELD
                            : AsanaSyncConfig.STATUS_FROM_SECTION,
                        ns + 'Status_Field_Gid__c' => p.statusSource == AsanaSyncConfig.STATUS_FROM_FIELD
                            ? p.statusFieldGid
                            : null,
                        ns + 'Story_Field_Gid__c' => p.storyFieldGid,
                        ns + 'Active__c' => true
                    }
                )
            );
        }
        for (Asana_Project_Mapping__mdt m : projectRecords()) {
            if (m.Active__c && !keptProjects.contains(m.Project_Gid__c)) {
                records.add(
                    record(
                        ns + 'Asana_Project_Mapping',
                        m.DeveloperName,
                        m.Label,
                        new Map<String, Object>{ ns + 'Active__c' => false }
                    )
                );
            }
        }

        Set<String> keptStatuses = new Set<String>();
        for (ProjectInput p : payload.projects) {
            Map<String, Boolean> completes = new Map<String, Boolean>();
            Set<String> targets = new Set<String>();
            for (SectionInput s : p.sections == null ? new List<SectionInput>() : p.sections) {
                completes.put(s.valueGid, s.completesTask == true);
                if (String.isBlank(s.copadoStatus)) {
                    continue;
                }
                String name = statusName(p.projectGid, s.valueGid, s.copadoStatus);
                keptStatuses.add(name);
                records.add(
                    statusRecord(
                        ns,
                        name,
                        p.projectGid,
                        s.valueGid,
                        s.valueName,
                        s.copadoStatus,
                        targets.add(s.copadoStatus),
                        false,
                        s.completesTask == true
                    )
                );
            }
            for (ExtraInput x : p.extras == null ? new List<ExtraInput>() : p.extras) {
                if (String.isBlank(x.copadoStatus) || String.isBlank(x.valueGid)) {
                    continue;
                }
                String name = statusName(p.projectGid, x.valueGid, x.copadoStatus);
                keptStatuses.add(name);
                records.add(
                    statusRecord(
                        ns,
                        name,
                        p.projectGid,
                        x.valueGid,
                        x.valueName,
                        x.copadoStatus,
                        true,
                        true,
                        completes.get(x.valueGid) == true
                    )
                );
            }
        }
        for (Asana_Status_Mapping__mdt m : statusRecords()) {
            Boolean inert = m.Outbound_Only__c && !m.Outbound_Target__c;
            if (!inert && keptProjects.contains(m.Project_Gid__c) && !keptStatuses.contains(m.DeveloperName)) {
                records.add(
                    record(
                        ns + 'Asana_Status_Mapping',
                        m.DeveloperName,
                        m.Label,
                        new Map<String, Object>{
                            ns + 'Outbound_Only__c' => true,
                            ns + 'Outbound_Target__c' => false,
                            ns + 'Completes_Task__c' => false
                        }
                    )
                );
            }
        }

        Set<String> keptFields = new Set<String>();
        for (FieldInput f : payload.fields) {
            String name =
                'F_' +
                digest(
                    AsanaSyncConfig.TARGET_USER_STORY +
                        '|' +
                        f.asanaField +
                        '|' +
                        f.customFieldGid +
                        '|' +
                        f.copadoField.toLowerCase()
                );
            keptFields.add(name);
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(f.asanaField);
            Boolean custom = entry.key == AsanaFieldCatalog.CUSTOM_FIELD;
            records.add(
                record(
                    ns + 'Asana_Field_Mapping',
                    name,
                    (custom ? f.customFieldName : entry.label) + ' - ' + f.copadoField,
                    new Map<String, Object>{
                        ns + 'Target_Object__c' => AsanaSyncConfig.TARGET_USER_STORY,
                        ns + 'Asana_Field__c' => f.asanaField,
                        ns + 'Custom_Field_Gid__c' => custom ? f.customFieldGid : null,
                        ns + 'Custom_Field_Name__c' => custom && f.customFieldName != null
                            ? f.customFieldName.abbreviate(255)
                            : null,
                        ns + 'Custom_Field_Type__c' => custom ? f.customFieldType : null,
                        ns + 'Copado_Field__c' => f.copadoField,
                        ns + 'Direction__c' => f.direction,
                        ns + 'Active__c' => true
                    }
                )
            );
        }
        for (Asana_Field_Mapping__mdt m : fieldRecords()) {
            Boolean userStory =
                String.isBlank(m.Target_Object__c) || m.Target_Object__c == AsanaSyncConfig.TARGET_USER_STORY;
            if (m.Active__c && userStory && !keptFields.contains(m.DeveloperName)) {
                records.add(
                    record(
                        ns + 'Asana_Field_Mapping',
                        m.DeveloperName,
                        m.Label,
                        new Map<String, Object>{ ns + 'Active__c' => false }
                    )
                );
            }
        }
        return records;
    }

    private static Metadata.CustomMetadata statusRecord(
        String ns,
        String name,
        String projectGid,
        String valueGid,
        String valueName,
        String copadoStatus,
        Boolean target,
        Boolean outboundOnly,
        Boolean completes
    ) {
        return record(
            ns + 'Asana_Status_Mapping',
            name,
            (valueName == null ? valueGid : valueName) + ' - ' + copadoStatus,
            new Map<String, Object>{
                ns + 'Project_Gid__c' => projectGid,
                ns + 'Asana_Value_Gid__c' => valueGid,
                ns + 'Asana_Value_Name__c' => valueName == null ? null : valueName.abbreviate(255),
                ns + 'Copado_Status__c' => copadoStatus,
                ns + 'Outbound_Target__c' => target,
                ns + 'Outbound_Only__c' => outboundOnly,
                ns + 'Completes_Task__c' => completes
            }
        );
    }

    /** Stable developer name of a status row, so saving again updates the same record. */
    @TestVisible
    private static String statusName(String projectGid, String valueGid, String copadoStatus) {
        return 'S_' + digest(projectGid + '|' + valueGid + '|' + copadoStatus);
    }

    private static String digest(String key) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('MD5', Blob.valueOf(key)));
    }

    private static Metadata.CustomMetadata record(
        String type,
        String developerName,
        String label,
        Map<String, Object> values
    ) {
        Metadata.CustomMetadata md = new Metadata.CustomMetadata();
        md.fullName = type + '.' + developerName;
        md.label = String.isBlank(label) ? developerName : label.abbreviate(40);
        for (String field : values.keySet()) {
            Metadata.CustomMetadataValue value = new Metadata.CustomMetadataValue();
            value.field = field;
            value.value = values.get(field);
            md.values.add(value);
        }
        return md;
    }

    private static String summarize(Payload payload) {
        List<String> parts = new List<String>();
        for (ProjectInput p : payload.projects) {
            parts.add('Asana project ' + label(p) + ' -> Copado project "' + p.copadoProjectName + '"');
        }
        List<String> fields = new List<String>();
        for (FieldInput f : payload.fields) {
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(f.asanaField);
            String source = entry.key == AsanaFieldCatalog.CUSTOM_FIELD ? '"' + f.customFieldName + '"' : entry.label;
            fields.add(source + ' -> ' + f.copadoField + ' (' + f.direction + ')');
        }
        return 'Mappings saved by ' +
            UserInfo.getName() +
            '. ' +
            String.join(parts, '; ') +
            '. Fields: ' +
            String.join(fields, '; ') +
            '.';
    }

    // ------------------------------------------------------------------ helpers

    private static List<FieldView> suggestedFields() {
        List<FieldView> result = new List<FieldView>();
        Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        List<List<String>> defaults = new List<List<String>>{
            new List<String>{ AsanaFieldCatalog.NAME, 'copado__User_Story_Title__c' },
            new List<String>{ AsanaFieldCatalog.NOTES, 'copado__Functional_Specifications__c' },
            new List<String>{ AsanaFieldCatalog.STATUS, 'copado__Status__c' },
            new List<String>{ AsanaFieldCatalog.ASSIGNEE, 'copado__Developer__c' }
        };
        for (List<String> d : defaults) {
            Schema.SObjectField token = storyFields.get(d[1].toLowerCase());
            if (
                token != null && AsanaFieldCatalog.isCompatible(AsanaFieldCatalog.get(d[0]), null, token.getDescribe())
            ) {
                result.add(
                    fieldView(d[0], token.getDescribe().getName(), AsanaSyncConfig.DIR_BIDIRECTIONAL, null, null, null)
                );
            }
        }
        return result;
    }

    private static FieldView fieldView(
        String asanaField,
        String copadoField,
        String direction,
        String gid,
        String name,
        String type
    ) {
        FieldView v = new FieldView();
        v.asanaField = asanaField;
        v.copadoField = copadoField;
        v.direction = direction;
        v.customFieldGid = gid;
        v.customFieldName = name;
        v.customFieldType = type;
        return v;
    }

    /** Copado fields each Asana field can map to, keyed by catalog key, or "custom_field:<type>". */
    private static Map<String, List<OptionView>> compatibleFields() {
        Map<String, List<OptionView>> result = new Map<String, List<OptionView>>();
        List<Schema.DescribeFieldResult> fields = new List<Schema.DescribeFieldResult>();
        for (Schema.SObjectField token : Schema.SObjectType.copado__User_Story__c.fields.getMap().values()) {
            fields.add(token.getDescribe());
        }
        for (AsanaFieldCatalog.Entry entry : AsanaFieldCatalog.ENTRIES) {
            List<String> keys = new List<String>();
            if (entry.key == AsanaFieldCatalog.CUSTOM_FIELD) {
                for (String type : new List<String>{ 'text', 'number', 'enum', 'multi_enum', 'date', 'people' }) {
                    keys.add(type);
                }
            } else {
                keys.add(null);
            }
            for (String type : keys) {
                List<OptionView> options = new List<OptionView>();
                for (Schema.DescribeFieldResult d : fields) {
                    if (AsanaFieldCatalog.isCompatible(entry, type, d)) {
                        String label = d.getLabel() + ' (' + d.getName() + ')';
                        String target = type == 'enum' ? AsanaPlanning.targetOf(d) : null;
                        if (target != null) {
                            // Options and records are created both ways (AsanaPlanning).
                            label += ' · each option is a Copado ' + AsanaPlanning.noun(target);
                        }
                        options.add(new OptionView(d.getName(), label));
                    }
                }
                options.sort();
                result.put(type == null ? entry.key : entry.key + ':' + type, options);
            }
        }
        return result;
    }

    @TestVisible
    private static OptionView suggested(OptionView option, List<String> statuses) {
        String name = option.label == null ? '' : option.label.toLowerCase().trim();
        Map<String, String> byLower = new Map<String, String>();
        for (String s : statuses) {
            byLower.put(s.toLowerCase(), s);
        }
        if (byLower.containsKey(name)) {
            option.suggestedStatus = byLower.get(name);
            option.suggestCompletes = SUGGESTIONS[0][1].toLowerCase().split('\\|').contains(name);
            return option;
        }
        for (Integer i = 0; i < SUGGESTIONS.size(); i++) {
            Boolean matches = false;
            for (String keyword : SUGGESTIONS[i][0].split('\\|')) {
                matches |= Pattern.compile('(^|[^a-z])' + Pattern.quote(keyword) + '([^a-z]|$)').matcher(name).find();
            }
            if (!matches) {
                continue;
            }
            for (String candidate : SUGGESTIONS[i][1].split('\\|')) {
                if (byLower.containsKey(candidate.toLowerCase())) {
                    option.suggestedStatus = byLower.get(candidate.toLowerCase());
                    option.suggestCompletes = i == 0;
                    return option;
                }
            }
        }
        return option;
    }

    private static List<Object> all(String path) {
        AsanaClient client = new AsanaClient();
        List<Object> items = new List<Object>();
        String offset;
        Integer pages = 0;
        do {
            AsanaClient.ListPage page = client.getPage(path, offset);
            items.addAll(page.data);
            offset = page.nextOffset;
        } while (offset != null && ++pages < MAX_PAGES);
        return items;
    }

    private static List<String> statusValues() {
        List<String> values = new List<String>();
        for (Schema.PicklistEntry entry : copado__User_Story__c.copado__Status__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                values.add(entry.getValue());
            }
        }
        return values;
    }

    private static List<Asana_Project_Mapping__mdt> projectRecords() {
        return projectRecordsOverride != null ? projectRecordsOverride : Asana_Project_Mapping__mdt.getAll().values();
    }

    private static List<Asana_Status_Mapping__mdt> statusRecords() {
        return statusRecordsOverride != null ? statusRecordsOverride : Asana_Status_Mapping__mdt.getAll().values();
    }

    private static List<Asana_Field_Mapping__mdt> fieldRecords() {
        return fieldRecordsOverride != null ? fieldRecordsOverride : Asana_Field_Mapping__mdt.getAll().values();
    }

    private static String label(ProjectInput p) {
        return String.isBlank(p.projectName) ? p.projectGid : '"' + p.projectName + '"';
    }

    private static Boolean canEdit() {
        try {
            return [SELECT PermissionsCustomizeApplication FROM UserPermissionAccess LIMIT 1]
            .PermissionsCustomizeApplication;
        } catch (Exception e) {
            return false;
        }
    }

    private static AuraHandledException readable(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    // ------------------------------------------------------------------ views and input

    public class MappingState {
        @AuraEnabled
        public Boolean canEdit = false;
        @AuraEnabled
        public String workspaceGid;
        @AuraEnabled
        public List<ProjectView> projects = new List<ProjectView>();
        @AuraEnabled
        public List<FieldView> fields = new List<FieldView>();
        /** No field mapping is saved yet; `fields` holds suggestions. */
        @AuraEnabled
        public Boolean fieldsSuggested = false;
        @AuraEnabled
        public List<CatalogEntryView> catalog = new List<CatalogEntryView>();
        @AuraEnabled
        public Map<String, List<OptionView>> compatibleFields = new Map<String, List<OptionView>>();
        @AuraEnabled
        public List<String> copadoProjects = new List<String>();
        @AuraEnabled
        public List<String> copadoStatuses = new List<String>();
    }

    public class ProjectView {
        @AuraEnabled
        public String projectGid;
        @AuraEnabled
        public String projectName;
        @AuraEnabled
        public String copadoProjectName;
        @AuraEnabled
        public String statusSource;
        @AuraEnabled
        public String statusFieldGid;
        @AuraEnabled
        public String storyFieldGid;
        @AuraEnabled
        public List<StatusView> statuses = new List<StatusView>();
    }

    public class StatusView {
        @AuraEnabled
        public String valueGid;
        @AuraEnabled
        public String valueName;
        @AuraEnabled
        public String copadoStatus;
        @AuraEnabled
        public Boolean completesTask;
        @AuraEnabled
        public Boolean outboundTarget;
        @AuraEnabled
        public Boolean outboundOnly;
    }

    public class FieldView {
        @AuraEnabled
        public String asanaField;
        @AuraEnabled
        public String customFieldGid;
        @AuraEnabled
        public String customFieldName;
        @AuraEnabled
        public String customFieldType;
        @AuraEnabled
        public String copadoField;
        @AuraEnabled
        public String direction;
    }

    public class CatalogEntryView {
        @AuraEnabled
        public String key;
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String help;
        @AuraEnabled
        public Boolean outbound;
    }

    public class OptionView implements Comparable {
        @AuraEnabled
        public String value;
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String suggestedStatus;
        @AuraEnabled
        public Boolean suggestCompletes = false;

        public OptionView(String value, String label) {
            this.value = value;
            this.label = label == null ? value : label;
        }

        public Integer compareTo(Object other) {
            return label.toLowerCase().compareTo(((OptionView) other).label.toLowerCase());
        }
    }

    public class ProjectDetails {
        @AuraEnabled
        public List<OptionView> sections = new List<OptionView>();
        @AuraEnabled
        public List<CustomFieldView> customFields = new List<CustomFieldView>();
        /** The project's "Copado Story" field, when "Prepare Asana" already ran. */
        @AuraEnabled
        public String storyFieldGid;
    }

    public class CustomFieldView {
        @AuraEnabled
        public String gid;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String type;
        @AuraEnabled
        public List<OptionView> options = new List<OptionView>();
    }

    public class SaveResult {
        @AuraEnabled
        public String jobId;
        @AuraEnabled
        public List<String> errors = new List<String>();
        /** Projects that just got their "Copado Story" field. */
        @AuraEnabled
        public List<String> prepared = new List<String>();
    }

    public class SaveStatus {
        @AuraEnabled
        public Boolean done = false;
        @AuraEnabled
        public Boolean success = false;
        @AuraEnabled
        public String message;
    }

    public class Payload {
        public List<ProjectInput> projects;
        public List<FieldInput> fields;
    }

    public class ProjectInput {
        public String projectGid;
        public String projectName;
        public String copadoProjectName;
        public String statusSource;
        public String statusFieldGid;
        public String storyFieldGid;
        /** One row per section (or single-select option): the Copado status it means. */
        public List<SectionInput> sections;
        /** Other Copado statuses and the section (or option) they send the task to. */
        public List<ExtraInput> extras;
    }

    public class SectionInput {
        public String valueGid;
        public String valueName;
        public String copadoStatus;
        public Boolean completesTask;
    }

    public class ExtraInput {
        public String copadoStatus;
        public String valueGid;
        public String valueName;
    }

    public class FieldInput {
        public String asanaField;
        public String customFieldGid;
        public String customFieldName;
        public String customFieldType;
        public String copadoField;
        public String direction;
    }
}
