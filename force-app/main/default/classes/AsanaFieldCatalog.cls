/**
 * The Asana task fields that can be mapped to Copado user story fields. Each entry's kind decides
 * which Copado field types it fits and how its value is converted; `outbound` says whether Copado
 * changes can be sent back to Asana.
 *
 * "custom_field" stands for any Asana custom field: each mapping names the field's gid and type
 * (text, number, enum, multi_enum, date or people), read live from Asana by the setup tab.
 */
public inherited sharing class AsanaFieldCatalog {
    public static final String NAME = 'name';
    public static final String NOTES = 'notes';
    public static final String STATUS = 'status';
    public static final String ASSIGNEE = 'assignee';
    public static final String DUE_ON = 'due_on';
    public static final String CUSTOM_FIELD = 'custom_field';

    public enum ValueKind {
        TEXT,
        RICH_TEXT,
        STATUS,
        USER,
        DATE_ONLY,
        DATE_TIME,
        CHECKBOX,
        CUSTOM_FIELD
    }

    public class Entry {
        public String key;
        public String label;
        public String help;
        public ValueKind kind;
        public Boolean outbound;

        public Entry(String key, String label, String help, ValueKind kind, Boolean outbound) {
            this.key = key;
            this.label = label;
            this.help = help;
            this.kind = kind;
            this.outbound = outbound;
        }
    }

    private static final Set<Schema.DisplayType> TEXT_TYPES = new Set<Schema.DisplayType>{
        Schema.DisplayType.STRING,
        Schema.DisplayType.TEXTAREA,
        Schema.DisplayType.URL,
        Schema.DisplayType.EMAIL,
        Schema.DisplayType.PHONE
    };
    private static final Set<Schema.DisplayType> NUMERIC_TYPES = new Set<Schema.DisplayType>{
        Schema.DisplayType.DOUBLE,
        Schema.DisplayType.INTEGER,
        Schema.DisplayType.LONG,
        Schema.DisplayType.PERCENT,
        Schema.DisplayType.CURRENCY
    };
    /** Asana custom field types the sync can write. */
    private static final Set<String> WRITABLE_TYPES = new Set<String>{
        'text',
        'number',
        'enum',
        'multi_enum',
        'date',
        'people'
    };
    /** Asana's documented limit for a text custom field. */
    public static final Integer TEXT_FIELD_MAX = 1024;

    /** In display order. Keys are stored in Asana_Field_Mapping__mdt.Asana_Field__c. */
    public static final List<Entry> ENTRIES = new List<Entry>{
        new Entry(NAME, 'Task name', 'Title of the task.', ValueKind.TEXT, true),
        new Entry(
            NOTES,
            'Description',
            'Task description. Rich text fields keep bold, italics, lists, headings and links; plain text fields get the text.',
            ValueKind.RICH_TEXT,
            true
        ),
        new Entry(
            STATUS,
            'Status',
            'The section the task is in (or the project\'s status field), and whether it is complete, translated with the status table.',
            ValueKind.STATUS,
            true
        ),
        new Entry(
            ASSIGNEE,
            'Assignee',
            'Matched to an active Salesforce user with the same email.',
            ValueKind.USER,
            true
        ),
        new Entry(DUE_ON, 'Due date', 'Due date of the task.', ValueKind.DATE_ONLY, true),
        new Entry('completed', 'Completed', 'Whether the task is complete.', ValueKind.CHECKBOX, false),
        new Entry('completed_at', 'Completed at', 'When the task was completed.', ValueKind.DATE_TIME, false),
        new Entry('created_at', 'Created at', 'When the task was created.', ValueKind.DATE_TIME, false),
        new Entry('section', 'Section', 'Name of the section the task is in.', ValueKind.TEXT, false),
        new Entry(
            'permalink_url',
            'Task URL',
            'Link to the task (always stored in Asana URL as well).',
            ValueKind.TEXT,
            false
        ),
        new Entry(
            CUSTOM_FIELD,
            'Custom field',
            'Any Asana custom field: text, number, single-select, multi-select, date or people.',
            ValueKind.CUSTOM_FIELD,
            true
        )
    };

    public static Entry get(String key) {
        for (Entry e : ENTRIES) {
            if (e.key == key) {
                return e;
            }
        }
        return null;
    }

    public static Boolean isWritableCustomFieldType(String type) {
        return type != null && WRITABLE_TYPES.contains(type);
    }

    /** Whether a Copado field can receive this Asana field (customFieldType only for custom fields). */
    public static Boolean isCompatible(Entry entry, String customFieldType, Schema.DescribeFieldResult d) {
        if (!d.isUpdateable() || !d.isCreateable() || d.isCalculated() || d.getLocalName().startsWith('Asana_')) {
            return false;
        }
        Schema.DisplayType type = d.getType();
        switch on entry.kind {
            when TEXT, RICH_TEXT {
                return TEXT_TYPES.contains(type);
            }
            when STATUS {
                return type == Schema.DisplayType.PICKLIST;
            }
            when USER {
                return isUserLookup(d);
            }
            when DATE_ONLY {
                return type == Schema.DisplayType.DATE || type == Schema.DisplayType.STRING;
            }
            when DATE_TIME {
                return type == Schema.DisplayType.DATETIME ||
                    type == Schema.DisplayType.DATE ||
                    type == Schema.DisplayType.STRING;
            }
            when CHECKBOX {
                return type == Schema.DisplayType.BOOLEAN;
            }
            when CUSTOM_FIELD {
                return isCompatibleCustomField(customFieldType, d);
            }
        }
        return false;
    }

    private static Boolean isCompatibleCustomField(String customFieldType, Schema.DescribeFieldResult d) {
        Schema.DisplayType type = d.getType();
        switch on customFieldType {
            when 'text' {
                return TEXT_TYPES.contains(type) || type == Schema.DisplayType.PICKLIST;
            }
            when 'number' {
                return NUMERIC_TYPES.contains(type) || type == Schema.DisplayType.STRING;
            }
            when 'enum' {
                // A Sprint or Release lookup: each option stands for a record (AsanaPlanning).
                return type == Schema.DisplayType.PICKLIST ||
                    type == Schema.DisplayType.STRING ||
                    AsanaPlanning.isPlanningField(d);
            }
            when 'multi_enum' {
                return type == Schema.DisplayType.MULTIPICKLIST ||
                    type == Schema.DisplayType.STRING ||
                    type == Schema.DisplayType.TEXTAREA;
            }
            when 'date' {
                return type == Schema.DisplayType.DATE ||
                    type == Schema.DisplayType.DATETIME ||
                    type == Schema.DisplayType.STRING;
            }
            when 'people' {
                return isUserLookup(d) || type == Schema.DisplayType.STRING;
            }
        }
        return false;
    }

    public static Boolean isUserLookup(Schema.DescribeFieldResult d) {
        if (d.getType() != Schema.DisplayType.REFERENCE) {
            return false;
        }
        for (Schema.SObjectType target : d.getReferenceTo()) {
            if (String.valueOf(target) == 'User') {
                return true;
            }
        }
        return false;
    }

    /**
     * Whether the mapping's Copado field takes a user that has to be matched by email (assignee,
     * or a people custom field mapped to a user lookup).
     */
    public static Boolean needsUserMatch(AsanaSyncConfig.FieldMapping m, Schema.DescribeFieldResult d) {
        return m.asanaField == ASSIGNEE || (m.isCustomField() && m.customFieldType == 'people' && isUserLookup(d));
    }

    /**
     * The field's value on a task, as Asana sends it: users as email addresses, dates as
     * yyyy-MM-dd strings, custom fields by type. Status needs the project's mappings and comes
     * from AsanaTaskSync instead.
     */
    public static Object rawValue(AsanaTask task, AsanaSyncConfig.FieldMapping m, String projectGid, Boolean richText) {
        switch on m.asanaField {
            when 'name' {
                return task.name;
            }
            when 'notes' {
                return richText ? task.htmlNotes : task.notes;
            }
            when 'assignee' {
                return task.assigneeEmail;
            }
            when 'due_on' {
                return task.dueOn;
            }
            when 'completed' {
                return task.completed;
            }
            when 'completed_at' {
                return task.completedAt;
            }
            when 'created_at' {
                return task.createdAt;
            }
            when 'section' {
                AsanaTask.Membership membership = task.membership(projectGid);
                return membership == null ? null : membership.sectionName;
            }
            when 'permalink_url' {
                return task.url;
            }
            when 'custom_field' {
                return customRawValue(task.customFields.get(m.customFieldGid));
            }
        }
        return null;
    }

    private static Object customRawValue(AsanaTask.CustomFieldValue value) {
        if (value == null) {
            return null;
        }
        switch on value.type {
            when 'text' {
                return value.textValue;
            }
            when 'number' {
                return value.numberValue;
            }
            when 'enum' {
                return value.enumName;
            }
            when 'multi_enum' {
                return value.multiEnumNames.isEmpty() ? null : value.multiEnumNames;
            }
            when 'date' {
                return value.dateValue;
            }
            when 'people' {
                return value.peopleEmails.isEmpty() ? null : value.peopleEmails;
            }
        }
        return value.displayValue;
    }

    /**
     * Converts a raw value for a Copado field. Covers everything except STATUS and user matches,
     * which need the status mappings and a user lookup (see AsanaTaskSync).
     */
    public static Object convert(
        Entry entry,
        AsanaSyncConfig.FieldMapping m,
        Object raw,
        Schema.DescribeFieldResult d
    ) {
        if (raw == null) {
            return null;
        }
        Schema.DisplayType type = d.getType();
        if (raw instanceof List<String>) {
            List<String> values = (List<String>) raw;
            return truncate(String.join(values, type == Schema.DisplayType.MULTIPICKLIST ? ';' : ', '), d);
        }
        if (entry.kind == ValueKind.RICH_TEXT) {
            String text = (String) raw;
            return truncate(d.isHtmlFormatted() ? AsanaRichText.fromAsana(text) : text, d);
        }
        if (entry.kind == ValueKind.CHECKBOX) {
            return raw == true;
        }
        if (raw instanceof Decimal) {
            Decimal value = (Decimal) raw;
            if (type == Schema.DisplayType.STRING || type == Schema.DisplayType.TEXTAREA) {
                return truncate(value.stripTrailingZeros().toPlainString(), d);
            }
            return type == Schema.DisplayType.INTEGER ? (Object) value.intValue() : (Object) value;
        }
        String text = String.valueOf(raw);
        if (type == Schema.DisplayType.DATE) {
            return text.length() >= 10 ? Date.valueOf(text.left(10)) : null;
        }
        if (type == Schema.DisplayType.DATETIME) {
            return text.length() == 10
                ? (Object) Datetime.newInstanceGmt(Date.valueOf(text), Time.newInstance(0, 0, 0, 0))
                : (Object) JSON.deserialize('"' + text + '"', Datetime.class);
        }
        return truncate(text, d);
    }

    private static String truncate(String value, Schema.DescribeFieldResult d) {
        Integer max = d.getLength();
        return value != null && max > 0 && value.length() > max ? value.left(max) : value;
    }
}
