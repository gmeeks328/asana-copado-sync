@IsTest
private class AsanaFieldCatalogTest {
    private static final Schema.DescribeFieldResult TITLE = copado__User_Story__c.copado__User_Story_Title__c.getDescribe();
    private static final Schema.DescribeFieldResult STATUS = copado__User_Story__c.copado__Status__c.getDescribe();
    private static final Schema.DescribeFieldResult DEVELOPER = copado__User_Story__c.copado__Developer__c.getDescribe();
    private static final Schema.DescribeFieldResult PRIORITY = copado__User_Story__c.copado__Priority__c.getDescribe();
    private static final Schema.DescribeFieldResult SPECS = copado__User_Story__c.copado__Functional_Specifications__c.getDescribe();
    private static final Schema.DescribeFieldResult CRITERIA = copado__User_Story__c.copado__Acceptance_Criteria__c.getDescribe();

    @IsTest
    static void matchesAsanaFieldsToCompatibleCopadoFields() {
        Assert.isTrue(compatible('name', null, TITLE));
        Assert.isTrue(compatible('notes', null, SPECS));
        Assert.isTrue(compatible('status', null, STATUS));
        Assert.isFalse(compatible('status', null, TITLE));
        Assert.isTrue(compatible('assignee', null, DEVELOPER));
        Assert.isFalse(compatible('assignee', null, TITLE));
        Assert.isTrue(compatible('due_on', null, TITLE));
        Assert.isTrue(compatible('created_at', null, TITLE));
        Assert.isFalse(compatible('completed', null, TITLE));
        Assert.isFalse(
            compatible('name', null, copado__User_Story__c.Asana_Task_Gid__c.getDescribe()),
            'never the sync\'s own fields'
        );

        Assert.isTrue(compatible('custom_field', 'text', TITLE));
        Assert.isTrue(compatible('custom_field', 'number', PRIORITY));
        Assert.isFalse(compatible('custom_field', 'enum', PRIORITY));
        Assert.isTrue(compatible('custom_field', 'enum', STATUS));
        Assert.isTrue(compatible('custom_field', 'multi_enum', CRITERIA));
        Assert.isTrue(compatible('custom_field', 'date', TITLE));
        Assert.isTrue(compatible('custom_field', 'people', DEVELOPER));
        Assert.isFalse(compatible('custom_field', 'formula', TITLE));

        Assert.isTrue(AsanaFieldCatalog.isWritableCustomFieldType('people'));
        Assert.isFalse(AsanaFieldCatalog.isWritableCustomFieldType(null));
        Assert.isTrue(AsanaFieldCatalog.isUserLookup(DEVELOPER));
        Assert.isFalse(AsanaFieldCatalog.isUserLookup(copado__User_Story__c.copado__Project__c.getDescribe()));
        Assert.isNull(AsanaFieldCatalog.get('no_such_field'));
    }

    @IsTest
    static void readsRawValues() {
        AsanaTask task = taskWithCustomFields();

        Assert.areEqual('Checkout flow', raw(task, 'name'));
        Assert.areEqual('As a shopper I want to pay\n- card', raw(task, 'notes'));
        Assert.isTrue(
            ((String) AsanaFieldCatalog.rawValue(task, mapping('notes'), AsanaTestFactory.PROJECT_GID, true))
                .startsWith('<body>')
        );
        Assert.areEqual(UserInfo.getUserEmail(), raw(task, 'assignee'));
        Assert.areEqual('2026-11-01', raw(task, 'due_on'));
        Assert.areEqual(false, raw(task, 'completed'));
        Assert.isNull(raw(task, 'completed_at'));
        Assert.areEqual('2026-10-01T10:00:00.000Z', raw(task, 'created_at'));
        Assert.areEqual('To do', raw(task, 'section'));
        Assert.isNull(AsanaFieldCatalog.rawValue(task, mapping('section'), 'another project', false));
        Assert.areEqual(task.url, raw(task, 'permalink_url'));

        Assert.areEqual('Fast', custom(task, 'f-text', 'text'));
        Assert.areEqual(Decimal.valueOf(3), custom(task, 'f-number', 'number'));
        Assert.areEqual('High', custom(task, 'f-enum', 'enum'));
        Assert.areEqual(new List<String>{ 'UI', 'API' }, custom(task, 'f-multi', 'multi_enum'));
        Assert.areEqual('2026-12-01', custom(task, 'f-date', 'date'));
        Assert.areEqual(new List<String>{ 'reviewer@example.com' }, custom(task, 'f-people', 'people'));
        Assert.areEqual('42%', custom(task, 'f-formula', 'formula'), 'other types read their display value');
        Assert.isNull(custom(task, 'missing', 'text'));
    }

    @IsTest
    static void convertsValuesForCopadoFieldTypes() {
        AsanaFieldCatalog.Entry name = AsanaFieldCatalog.get('name');
        AsanaFieldCatalog.Entry notes = AsanaFieldCatalog.get('notes');
        AsanaFieldCatalog.Entry completed = AsanaFieldCatalog.get('completed');
        AsanaFieldCatalog.Entry customField = AsanaFieldCatalog.get('custom_field');

        Assert.isNull(AsanaFieldCatalog.convert(name, mapping('name'), null, TITLE));
        Assert.areEqual(
            255,
            ((String) AsanaFieldCatalog.convert(name, mapping('name'), 'x'.repeat(300), TITLE)).length(),
            'truncated'
        );
        Assert.areEqual(
            '<b>Hi</b>',
            AsanaFieldCatalog.convert(notes, mapping('notes'), '<body><strong>Hi</strong></body>', SPECS)
        );
        Assert.areEqual('plain', AsanaFieldCatalog.convert(notes, mapping('notes'), 'plain', TITLE));
        Assert.areEqual(true, AsanaFieldCatalog.convert(completed, mapping('completed'), true, TITLE));
        Assert.areEqual(
            'UI, API',
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), new List<String>{ 'UI', 'API' }, CRITERIA)
        );
        Assert.areEqual(
            '5.5',
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), Decimal.valueOf('5.50'), TITLE)
        );
        Assert.areEqual(
            Decimal.valueOf('5.5'),
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), Decimal.valueOf('5.5'), PRIORITY)
        );

        Schema.DescribeFieldResult dateField = Contact.Birthdate.getDescribe();
        Assert.areEqual(
            Date.newInstance(2026, 12, 1),
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), '2026-12-01T10:00:00.000Z', dateField)
        );
        Assert.isNull(AsanaFieldCatalog.convert(customField, mapping('custom_field'), 'soon', dateField));

        Schema.DescribeFieldResult datetimeField = User.LastLoginDate.getDescribe();
        Assert.areEqual(
            Datetime.newInstanceGmt(2026, 12, 1, 0, 0, 0),
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), '2026-12-01', datetimeField)
        );
        Assert.areEqual(
            Datetime.newInstanceGmt(2026, 10, 2, 12, 0, 0),
            AsanaFieldCatalog.convert(customField, mapping('custom_field'), AsanaTestFactory.MODIFIED_AT, datetimeField)
        );
    }

    @IsTest
    static void knowsWhichFieldsNeedAUserMatch() {
        Assert.isTrue(AsanaFieldCatalog.needsUserMatch(mapping('assignee'), DEVELOPER));
        AsanaSyncConfig.FieldMapping people = mapping('custom_field').customField('f-people', 'Reviewer', 'people');
        Assert.isTrue(AsanaFieldCatalog.needsUserMatch(people, DEVELOPER));
        Assert.isFalse(
            AsanaFieldCatalog.needsUserMatch(people, TITLE),
            'people into a text field are written as emails'
        );
    }

    private static Boolean compatible(String key, String customType, Schema.DescribeFieldResult d) {
        return AsanaFieldCatalog.isCompatible(AsanaFieldCatalog.get(key), customType, d);
    }

    private static AsanaSyncConfig.FieldMapping mapping(String key) {
        return new AsanaSyncConfig.FieldMapping(key, 'copado__User_Story_Title__c', AsanaSyncConfig.DIR_INBOUND);
    }

    private static Object raw(AsanaTask task, String key) {
        return AsanaFieldCatalog.rawValue(task, mapping(key), AsanaTestFactory.PROJECT_GID, false);
    }

    private static Object custom(AsanaTask task, String gid, String type) {
        return AsanaFieldCatalog.rawValue(
            task,
            mapping('custom_field').customField(gid, 'Field', type),
            AsanaTestFactory.PROJECT_GID,
            false
        );
    }

    private static AsanaTask taskWithCustomFields() {
        Map<String, Object> node = AsanaTestFactory.taskNode(
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.SECTION_TODO,
            false
        );
        node.put(
            'custom_fields',
            new List<Object>{
                new Map<String, Object>{ 'gid' => 'f-text', 'resource_subtype' => 'text', 'text_value' => 'Fast' },
                new Map<String, Object>{ 'gid' => 'f-number', 'resource_subtype' => 'number', 'number_value' => 3 },
                new Map<String, Object>{
                    'gid' => 'f-enum',
                    'resource_subtype' => 'enum',
                    'enum_value' => new Map<String, Object>{ 'gid' => 'o1', 'name' => 'High' }
                },
                new Map<String, Object>{
                    'gid' => 'f-multi',
                    'resource_subtype' => 'multi_enum',
                    'multi_enum_values' => new List<Object>{
                        new Map<String, Object>{ 'name' => 'UI' },
                        new Map<String, Object>{ 'name' => 'API' }
                    }
                },
                new Map<String, Object>{
                    'gid' => 'f-date',
                    'resource_subtype' => 'date',
                    'date_value' => new Map<String, Object>{ 'date' => '2026-12-01' }
                },
                new Map<String, Object>{
                    'gid' => 'f-people',
                    'resource_subtype' => 'people',
                    'people_value' => new List<Object>{ new Map<String, Object>{ 'email' => 'reviewer@example.com' } }
                },
                new Map<String, Object>{
                    'gid' => 'f-formula',
                    'resource_subtype' => 'formula',
                    'display_value' => '42%'
                }
            }
        );
        return AsanaTask.fromNode(node);
    }
}
