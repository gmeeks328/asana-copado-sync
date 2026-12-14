/**
 * An Asana task as the sync reads it (AsanaClient.TASK_FIELDS), parsed from the REST payload.
 */
public inherited sharing class AsanaTask {
    public class Membership {
        public String projectGid;
        public String sectionGid;
        public String sectionName;
    }

    public class CustomFieldValue {
        public String gid;
        public String name;
        /** text, number, enum, multi_enum, date or people. */
        public String type;
        public String displayValue;
        public String textValue;
        public Decimal numberValue;
        public String enumGid;
        public String enumName;
        public List<String> multiEnumNames = new List<String>();
        public String dateValue;
        public List<String> peopleEmails = new List<String>();
    }

    public String gid;
    public String name;
    public String notes;
    public String htmlNotes;
    public Boolean completed = false;
    public String completedAt;
    public String createdAt;
    public String dueOn;
    public String modifiedAt;
    public String url;
    public String resourceSubtype;
    public String assigneeGid;
    public String assigneeEmail;
    public String assigneeName;
    public String parentGid;
    public Integer numSubtasks = 0;
    /** project gid -> membership */
    public Map<String, Membership> memberships = new Map<String, Membership>();
    /** custom field gid -> value */
    public Map<String, CustomFieldValue> customFields = new Map<String, CustomFieldValue>();

    public static List<AsanaTask> fromList(List<Object> nodes) {
        List<AsanaTask> result = new List<AsanaTask>();
        if (nodes == null) {
            return result;
        }
        for (Object node : nodes) {
            if (node instanceof Map<String, Object>) {
                result.add(fromNode((Map<String, Object>) node));
            }
        }
        return result;
    }

    public static AsanaTask fromNode(Map<String, Object> node) {
        AsanaTask task = new AsanaTask();
        task.gid = (String) node.get('gid');
        task.name = (String) node.get('name');
        task.notes = (String) node.get('notes');
        task.htmlNotes = (String) node.get('html_notes');
        task.completed = node.get('completed') == true;
        task.completedAt = (String) node.get('completed_at');
        task.createdAt = (String) node.get('created_at');
        task.dueOn = (String) node.get('due_on');
        task.modifiedAt = (String) node.get('modified_at');
        task.url = (String) node.get('permalink_url');
        task.resourceSubtype = (String) node.get('resource_subtype');
        Map<String, Object> assignee = asMap(node.get('assignee'));
        if (assignee != null) {
            task.assigneeGid = (String) assignee.get('gid');
            task.assigneeEmail = (String) assignee.get('email');
            task.assigneeName = (String) assignee.get('name');
        }
        Map<String, Object> parent = asMap(node.get('parent'));
        task.parentGid = parent == null ? null : (String) parent.get('gid');
        if (node.get('num_subtasks') instanceof Integer) {
            task.numSubtasks = (Integer) node.get('num_subtasks');
        }
        for (Object item : asList(node.get('memberships'))) {
            Map<String, Object> m = asMap(item);
            Map<String, Object> project = m == null ? null : asMap(m.get('project'));
            if (project == null) {
                continue;
            }
            Membership membership = new Membership();
            membership.projectGid = (String) project.get('gid');
            Map<String, Object> section = asMap(m.get('section'));
            if (section != null) {
                membership.sectionGid = (String) section.get('gid');
                membership.sectionName = (String) section.get('name');
            }
            task.memberships.put(membership.projectGid, membership);
        }
        for (Object item : asList(node.get('custom_fields'))) {
            Map<String, Object> f = asMap(item);
            if (f == null || f.get('gid') == null) {
                continue;
            }
            CustomFieldValue value = new CustomFieldValue();
            value.gid = (String) f.get('gid');
            value.name = (String) f.get('name');
            value.type = (String) f.get('resource_subtype');
            value.displayValue = (String) f.get('display_value');
            value.textValue = (String) f.get('text_value');
            if (f.get('number_value') != null) {
                value.numberValue = Decimal.valueOf(String.valueOf(f.get('number_value')));
            }
            Map<String, Object> enumValue = asMap(f.get('enum_value'));
            if (enumValue != null) {
                value.enumGid = (String) enumValue.get('gid');
                value.enumName = (String) enumValue.get('name');
            }
            for (Object option : asList(f.get('multi_enum_values'))) {
                Map<String, Object> o = asMap(option);
                if (o != null && o.get('name') != null) {
                    value.multiEnumNames.add((String) o.get('name'));
                }
            }
            Map<String, Object> dateValue = asMap(f.get('date_value'));
            if (dateValue != null) {
                value.dateValue = (String) dateValue.get('date');
            }
            for (Object person : asList(f.get('people_value'))) {
                Map<String, Object> p = asMap(person);
                if (p != null && p.get('email') != null) {
                    value.peopleEmails.add((String) p.get('email'));
                }
            }
            task.customFields.put(value.gid, value);
        }
        return task;
    }

    public Membership membership(String projectGid) {
        return projectGid == null ? null : memberships.get(projectGid);
    }

    /** The first custom field with this name, or null. */
    public CustomFieldValue customFieldNamed(String fieldName) {
        for (CustomFieldValue value : customFields.values()) {
            if (value.name == fieldName) {
                return value;
            }
        }
        return null;
    }

    /**
     * The Copado story this task names in its "Copado Story" field (e.g. "US-0001234" from
     * "US-0001234 · In Progress"), found by field gid when known, else by field name.
     */
    public String storyReference(String fieldGid, String fieldName) {
        CustomFieldValue value = fieldGid == null ? null : customFields.get(fieldGid);
        if (value == null && fieldName != null) {
            value = customFieldNamed(fieldName);
        }
        String text = value == null ? null : (value.textValue != null ? value.textValue : value.displayValue);
        return parseStoryReference(text);
    }

    /**
     * A story number at the very start of a text, e.g. "US-0001234" from "US-0001234 Checkout flow"
     * or "[US-0001234] Checkout flow". Intake tasks may name their story this way, for Asana rules
     * that can set the task name but not a custom field.
     */
    public static String leadingStoryReference(String text) {
        if (String.isBlank(text)) {
            return null;
        }
        Matcher m = Pattern.compile('^\\s*\\[?([A-Za-z][A-Za-z0-9]*-[0-9]+)(?![A-Za-z0-9-])').matcher(text);
        return m.find() ? m.group(1) : null;
    }

    @TestVisible
    private static String parseStoryReference(String text) {
        if (String.isBlank(text)) {
            return null;
        }
        Matcher m = Pattern.compile('([A-Za-z][A-Za-z0-9]*-[0-9]+)').matcher(text);
        if (m.find()) {
            return m.group(1);
        }
        String first = text.trim().split('\\s+')[0];
        return first.length() > 80 ? null : first;
    }

    private static Map<String, Object> asMap(Object value) {
        return value instanceof Map<String, Object> ? (Map<String, Object>) value : null;
    }

    private static List<Object> asList(Object value) {
        return value instanceof List<Object> ? (List<Object>) value : new List<Object>();
    }
}
