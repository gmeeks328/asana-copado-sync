/**
 * Everything the sync needs to know about the org: the Asana_Integration_Settings__c org defaults
 * plus the Asana_Project_Mapping__mdt, Asana_Status_Mapping__mdt and Asana_Field_Mapping__mdt
 * records the Asana Sync Setup tab saves. Loaded once per transaction; tests inject their own.
 */
public inherited sharing class AsanaSyncConfig {
    public static final String DIR_INBOUND = 'Inbound';
    public static final String DIR_OUTBOUND = 'Outbound';
    public static final String DIR_BIDIRECTIONAL = 'Bidirectional';
    public static final String STATUS_FROM_SECTION = 'Section';
    public static final String STATUS_FROM_FIELD = 'Field';
    public static final String TARGET_USER_STORY = 'User Story';
    /** Name of the text field "Prepare Asana" adds to each mapped project. */
    public static final String STORY_FIELD_NAME = 'Copado Story';
    public static final Integer DEFAULT_LOG_RETENTION_DAYS = 30;

    public class ProjectMapping {
        public String projectGid;
        public String projectName;
        public String copadoProjectName;
        public String statusSource = STATUS_FROM_SECTION;
        public String statusFieldGid;
        public String storyFieldGid;

        public ProjectMapping(String projectGid, String projectName, String copadoProjectName) {
            this.projectGid = projectGid;
            this.projectName = projectName;
            this.copadoProjectName = copadoProjectName;
        }

        /** Whether the status is a single-select field rather than the section. */
        public Boolean statusFromField() {
            return statusSource == STATUS_FROM_FIELD && String.isNotBlank(statusFieldGid);
        }

        public String label() {
            return String.isBlank(projectName) ? 'project ' + projectGid : '"' + projectName + '"';
        }
    }

    public class StatusMapping {
        public String projectGid;
        /** Section gid, or single-select option gid. Blank on a row that only completes the task. */
        public String valueGid;
        public String valueName;
        public String copadoStatus;
        public Boolean outboundTarget = false;
        /** Used only Copado -> Asana; never chosen when reading an Asana status. */
        public Boolean outboundOnly = false;
        public Boolean completesTask = false;

        public StatusMapping(String projectGid, String valueGid, String valueName, String copadoStatus) {
            this.projectGid = projectGid;
            this.valueGid = valueGid;
            this.valueName = valueName;
            this.copadoStatus = copadoStatus;
        }

        public StatusMapping target() {
            outboundTarget = true;
            return this;
        }

        public StatusMapping onlyOutbound() {
            outboundOnly = true;
            return this;
        }

        public StatusMapping completing() {
            completesTask = true;
            return this;
        }

        /** Switched off in the mapping editor: used in neither direction (records can't be deleted from Apex). */
        public Boolean isInert() {
            return outboundOnly && !outboundTarget;
        }
    }

    public class FieldMapping {
        public String asanaField;
        public String customFieldGid;
        public String customFieldName;
        public String customFieldType;
        public String copadoField;
        public String direction;
        public String targetObject = TARGET_USER_STORY;

        public FieldMapping(String asanaField, String copadoField, String direction) {
            this.asanaField = asanaField;
            this.copadoField = copadoField;
            this.direction = direction;
        }

        public FieldMapping customField(String gid, String name, String type) {
            this.customFieldGid = gid;
            this.customFieldName = name;
            this.customFieldType = type;
            return this;
        }

        public Boolean isCustomField() {
            return asanaField == AsanaFieldCatalog.CUSTOM_FIELD;
        }

        public Boolean isInbound() {
            return direction == DIR_INBOUND || direction == DIR_BIDIRECTIONAL;
        }

        public Boolean isOutbound() {
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(asanaField);
            return (direction == DIR_OUTBOUND ||
                direction == DIR_BIDIRECTIONAL) &&
                entry != null &&
                entry.outbound &&
                (!isCustomField() || AsanaFieldCatalog.isWritableCustomFieldType(customFieldType));
        }

        /** How the field is named in log messages. */
        public String label() {
            if (isCustomField()) {
                return '"' + (String.isBlank(customFieldName) ? customFieldGid : customFieldName) + '"';
            }
            AsanaFieldCatalog.Entry entry = AsanaFieldCatalog.get(asanaField);
            return entry == null ? asanaField : entry.label.toLowerCase();
        }
    }

    public Boolean syncEnabled = false;
    /** First-level Asana subtasks <-> Copado user story tasks (AsanaSubtaskSync). */
    public Boolean syncSubtasks = false;
    public String workspaceGid;
    public String intakeProjectGid;
    /** The intake project's own "Copado Story" field, emptied when a task leaves the project. */
    public String intakeStoryFieldGid;
    public Datetime lastPolledAt;
    /** Site whose public URL receives Asana webhooks; blank when instant sync is off. */
    public String instantSyncSite;
    /** That Site's secure base URL. */
    public String instantSyncUrl;
    public Integer logRetentionDays = DEFAULT_LOG_RETENTION_DAYS;
    public List<ProjectMapping> projects = new List<ProjectMapping>();
    public List<StatusMapping> statuses = new List<StatusMapping>();
    public List<FieldMapping> fields = new List<FieldMapping>();
    /** Configuration problems found while loading (e.g. a mapped field that does not exist). */
    public List<String> problems = new List<String>();

    @TestVisible
    private static AsanaSyncConfig instance;

    public static AsanaSyncConfig get() {
        if (instance == null) {
            instance = load();
        }
        return instance;
    }

    /** Drops the cached instance, so the next get() reads the settings again. */
    public static void reload() {
        instance = null;
    }

    /**
     * What a story remembers of the Asana status it last agreed with (Asana_Status_Key__c): the
     * section or status option gid, and whether the task is complete.
     */
    public static String statusKey(String valueGid, Boolean completed) {
        return (valueGid == null ? '' : valueGid) + (completed == true ? ':done' : '');
    }

    private static AsanaSyncConfig load() {
        AsanaSyncConfig cfg = new AsanaSyncConfig();
        Asana_Integration_Settings__c settings = Asana_Integration_Settings__c.getOrgDefaults();
        cfg.syncEnabled = settings.Sync_Enabled__c == true;
        cfg.syncSubtasks = settings.Sync_Subtasks__c == true;
        cfg.workspaceGid = blankToNull(settings.Workspace_Gid__c);
        cfg.intakeProjectGid = blankToNull(settings.Intake_Project_Gid__c);
        cfg.intakeStoryFieldGid = blankToNull(settings.Intake_Story_Field_Gid__c);
        cfg.lastPolledAt = settings.Last_Polled_At__c;
        cfg.instantSyncSite = blankToNull(settings.Instant_Sync_Site__c);
        cfg.instantSyncUrl = blankToNull(settings.Instant_Sync_Url__c);
        if (settings.Log_Retention_Days__c != null && settings.Log_Retention_Days__c > 0) {
            cfg.logRetentionDays = settings.Log_Retention_Days__c.intValue();
        }
        for (Asana_Project_Mapping__mdt m : Asana_Project_Mapping__mdt.getAll().values()) {
            if (m.Active__c && String.isNotBlank(m.Project_Gid__c)) {
                ProjectMapping p = new ProjectMapping(m.Project_Gid__c, m.Project_Name__c, m.Copado_Project_Name__c);
                p.statusSource = String.isBlank(m.Status_Source__c) ? STATUS_FROM_SECTION : m.Status_Source__c;
                p.statusFieldGid = blankToNull(m.Status_Field_Gid__c);
                p.storyFieldGid = blankToNull(m.Story_Field_Gid__c);
                cfg.projects.add(p);
            }
        }
        for (Asana_Status_Mapping__mdt m : Asana_Status_Mapping__mdt.getAll().values()) {
            StatusMapping s = new StatusMapping(
                m.Project_Gid__c,
                blankToNull(m.Asana_Value_Gid__c),
                m.Asana_Value_Name__c,
                m.Copado_Status__c
            );
            s.outboundTarget = m.Outbound_Target__c;
            s.outboundOnly = m.Outbound_Only__c;
            s.completesTask = m.Completes_Task__c;
            cfg.statuses.add(s);
        }
        for (Asana_Field_Mapping__mdt m : Asana_Field_Mapping__mdt.getAll().values()) {
            if (m.Active__c) {
                FieldMapping f = new FieldMapping(m.Asana_Field__c, m.Copado_Field__c, m.Direction__c)
                    .customField(blankToNull(m.Custom_Field_Gid__c), m.Custom_Field_Name__c, m.Custom_Field_Type__c);
                f.targetObject = String.isBlank(m.Target_Object__c) ? TARGET_USER_STORY : m.Target_Object__c;
                cfg.fields.add(f);
            }
        }
        cfg.validateFields();
        return cfg;
    }

    /**
     * Drops field mappings that cannot work: the Copado field does not exist on the user story, the
     * Asana field is unknown, or a custom field mapping names no custom field. Mappings for other
     * Copado objects are kept for the phases that use them and ignored here.
     */
    public void validateFields() {
        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        List<FieldMapping> valid = new List<FieldMapping>();
        for (FieldMapping m : fields) {
            if (m.targetObject != TARGET_USER_STORY) {
                continue;
            }
            if (AsanaFieldCatalog.get(m.asanaField) == null) {
                problems.add(
                    'Field mapping to ' +
                        m.copadoField +
                        ' names an unknown Asana field "' +
                        m.asanaField +
                        '". The mapping is ignored.'
                );
            } else if (m.isCustomField() && String.isBlank(m.customFieldGid)) {
                problems.add(
                    'Custom field mapping to ' +
                        m.copadoField +
                        ' does not name an Asana custom field. The mapping is ignored.'
                );
            } else if (String.isBlank(m.copadoField) || !fieldMap.containsKey(m.copadoField.toLowerCase())) {
                problems.add(
                    'Field mapping for Asana ' +
                        m.label() +
                        ' points to ' +
                        m.copadoField +
                        ', which does not exist on the user story. The mapping is ignored.'
                );
            } else {
                valid.add(m);
            }
        }
        fields = valid;
    }

    public ProjectMapping projectFor(String projectGid) {
        for (ProjectMapping p : projects) {
            if (p.projectGid == projectGid) {
                return p;
            }
        }
        return null;
    }

    /** The mapping whose Copado project has this name (case-insensitive), or null. */
    public ProjectMapping projectForCopado(String copadoProjectName) {
        if (copadoProjectName == null) {
            return null;
        }
        for (ProjectMapping p : projects) {
            if (p.copadoProjectName != null && p.copadoProjectName.equalsIgnoreCase(copadoProjectName)) {
                return p;
            }
        }
        return null;
    }

    /** Projects the poll reads: every mapped project, then the intake project. */
    /** Whether Asana webhooks ring the sync (instant sync is on). */
    public Boolean instantSyncOn() {
        return instantSyncSite != null && instantSyncUrl != null;
    }

    public List<String> pollProjectGids() {
        List<String> result = new List<String>();
        for (ProjectMapping p : projects) {
            if (!result.contains(p.projectGid)) {
                result.add(p.projectGid);
            }
        }
        if (intakeProjectGid != null && !result.contains(intakeProjectGid)) {
            result.add(intakeProjectGid);
        }
        return result;
    }

    public FieldMapping fieldFor(String asanaField) {
        for (FieldMapping m : fields) {
            if (m.asanaField == asanaField) {
                return m;
            }
        }
        return null;
    }

    public FieldMapping fieldForCopado(String copadoField) {
        for (FieldMapping m : fields) {
            if (m.copadoField == copadoField) {
                return m;
            }
        }
        return null;
    }

    public List<FieldMapping> inboundFields() {
        List<FieldMapping> result = new List<FieldMapping>();
        for (FieldMapping m : fields) {
            if (m.isInbound()) {
                result.add(m);
            }
        }
        return result;
    }

    /** API names of the Copado fields whose changes are sent to Asana. */
    public List<String> outboundCopadoFields() {
        List<String> result = new List<String>();
        for (FieldMapping m : fields) {
            if (m.isOutbound() && !result.contains(m.copadoField)) {
                result.add(m.copadoField);
            }
        }
        return result;
    }

    /** The Copado field that holds the story status, or null when status is not mapped. */
    public String statusField() {
        FieldMapping m = fieldFor(AsanaFieldCatalog.STATUS);
        return m == null ? null : m.copadoField;
    }

    /**
     * Copado status for an Asana task's status in a project. A completed task takes the
     * project's completing status when there is one; otherwise the section (or option) decides,
     * matched by gid, falling back to name.
     */
    public String copadoStatusFor(String projectGid, String valueGid, String valueName, Boolean completed) {
        if (completed == true) {
            for (StatusMapping s : statuses) {
                if (s.projectGid == projectGid && !s.outboundOnly && s.completesTask) {
                    return s.copadoStatus;
                }
            }
        }
        StatusMapping byName;
        for (StatusMapping s : statuses) {
            if (s.projectGid != projectGid || s.outboundOnly || s.valueGid == null) {
                continue;
            }
            if (valueGid != null && s.valueGid == valueGid) {
                return s.copadoStatus;
            }
            if (byName == null && valueName != null && s.valueName == valueName) {
                byName = s;
            }
        }
        return byName == null ? null : byName.copadoStatus;
    }

    /** Where a Copado status sends the Asana task, or null when it is not sent to Asana. */
    public StatusMapping outboundStatusFor(String projectGid, String copadoStatus) {
        if (copadoStatus == null) {
            return null;
        }
        for (StatusMapping s : statuses) {
            if (s.projectGid == projectGid && s.outboundTarget && s.copadoStatus == copadoStatus) {
                return s;
            }
        }
        return null;
    }

    private static String blankToNull(String value) {
        return String.isBlank(value) ? null : value.trim();
    }
}
