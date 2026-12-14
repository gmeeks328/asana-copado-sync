@IsTest
private class AsanaTaskTest {
    @IsTest
    static void parsesEveryFieldTheSyncReads() {
        Map<String, Object> node = AsanaTestFactory.taskNode(
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.SECTION_DOING,
            true
        );
        node.put('parent', new Map<String, Object>{ 'gid' => '4000000000000002' });
        node.put('num_subtasks', 3);
        List<Object> fields = (List<Object>) node.get('custom_fields');
        fields.add(customField('f-number', 'Points', 'number', 'number_value', 5.5));
        fields.add(
            customField(
                'f-enum',
                'Priority',
                'enum',
                'enum_value',
                new Map<String, Object>{ 'gid' => 'o1', 'name' => 'High' }
            )
        );
        fields.add(
            customField(
                'f-multi',
                'Tags',
                'multi_enum',
                'multi_enum_values',
                new List<Object>{
                    new Map<String, Object>{ 'gid' => 'o2', 'name' => 'UI' },
                    new Map<String, Object>{ 'gid' => 'o3', 'name' => 'API' }
                }
            )
        );
        fields.add(
            customField('f-date', 'Start', 'date', 'date_value', new Map<String, Object>{ 'date' => '2026-12-01' })
        );
        fields.add(
            customField(
                'f-people',
                'Reviewer',
                'people',
                'people_value',
                new List<Object>{ new Map<String, Object>{ 'gid' => 'u1', 'email' => 'reviewer@example.com' } }
            )
        );
        fields.add(new Map<String, Object>{ 'name' => 'no gid, ignored' });

        List<AsanaTask> tasks = AsanaTask.fromList(new List<Object>{ node, 'not a task' });

        Assert.areEqual(1, tasks.size());
        AsanaTask task = tasks[0];
        Assert.areEqual(AsanaTestFactory.TASK_GID, task.gid);
        Assert.areEqual('Checkout flow', task.name);
        Assert.isTrue(task.completed);
        Assert.areEqual('2026-11-01', task.dueOn);
        Assert.areEqual(AsanaTestFactory.MODIFIED_AT, task.modifiedAt);
        Assert.areEqual(UserInfo.getUserEmail(), task.assigneeEmail);
        Assert.areEqual('4000000000000002', task.parentGid);
        Assert.areEqual(3, task.numSubtasks);
        Assert.areEqual(AsanaTestFactory.SECTION_DOING, task.membership(AsanaTestFactory.PROJECT_GID).sectionGid);
        Assert.areEqual('Doing', task.membership(AsanaTestFactory.PROJECT_GID).sectionName);
        Assert.isNull(task.membership(null));
        Assert.areEqual(6, task.customFields.size());
        Assert.areEqual(5.5, task.customFields.get('f-number').numberValue);
        Assert.areEqual('o1', task.customFields.get('f-enum').enumGid);
        Assert.areEqual('High', task.customFields.get('f-enum').enumName);
        Assert.areEqual(new List<String>{ 'UI', 'API' }, task.customFields.get('f-multi').multiEnumNames);
        Assert.areEqual('2026-12-01', task.customFields.get('f-date').dateValue);
        Assert.areEqual(new List<String>{ 'reviewer@example.com' }, task.customFields.get('f-people').peopleEmails);
        Assert.areEqual('f-enum', task.customFieldNamed('Priority').gid);
        Assert.isNull(task.customFieldNamed('Missing'));
    }

    @IsTest
    static void toleratesMissingParts() {
        AsanaTask task = AsanaTask.fromNode(
            new Map<String, Object>{ 'gid' => '1', 'memberships' => new List<Object>{ new Map<String, Object>() } }
        );
        Assert.isFalse(task.completed);
        Assert.isNull(task.assigneeEmail);
        Assert.isTrue(task.memberships.isEmpty());
        Assert.isTrue(task.customFields.isEmpty());
        Assert.isNull(task.storyReference(null, AsanaSyncConfig.STORY_FIELD_NAME));
        Assert.isTrue(AsanaTask.fromList(null).isEmpty());
    }

    @IsTest
    static void findsTheStoryReferenceByGidThenByName() {
        Map<String, Object> node = AsanaTestFactory.taskNode(
            AsanaTestFactory.TASK_GID,
            AsanaTestFactory.SECTION_TODO,
            false
        );
        node.put('custom_fields', new List<Object>{ AsanaTestFactory.storyField('US-0001234 · In Progress') });
        AsanaTask task = AsanaTask.fromNode(node);

        Assert.areEqual('US-0001234', task.storyReference(AsanaTestFactory.STORY_FIELD_GID, null));
        Assert.areEqual(
            'US-0001234',
            task.storyReference('another gid', AsanaSyncConfig.STORY_FIELD_NAME),
            'falls back to the name'
        );
        Assert.isNull(task.storyReference('another gid', 'Another field'));
    }

    @IsTest
    static void parsesStoryReferences() {
        Assert.areEqual('US-0001234', AsanaTask.parseStoryReference('US-0001234'));
        Assert.areEqual('us-12', AsanaTask.parseStoryReference('  see us-12 please'));
        Assert.areEqual('Checkout', AsanaTask.parseStoryReference('Checkout story'), 'no number: the first word');
        Assert.isNull(AsanaTask.parseStoryReference(' '));
        Assert.isNull(AsanaTask.parseStoryReference('x'.repeat(81)), 'too long to be a story name');
    }

    @IsTest
    static void findsAStoryNumberAtTheStartOfAName() {
        Assert.areEqual('US-0001234', AsanaTask.leadingStoryReference('US-0001234 Checkout flow'));
        Assert.areEqual('US-0001234', AsanaTask.leadingStoryReference('  [US-0001234] Checkout flow'));
        Assert.areEqual('US-0001234', AsanaTask.leadingStoryReference('US-0001234: Checkout flow'));
        Assert.isNull(AsanaTask.leadingStoryReference('Checkout flow US-0001234'), 'only at the start');
        Assert.isNull(AsanaTask.leadingStoryReference('US-0001234a'), 'not part of a longer word');
        Assert.isNull(AsanaTask.leadingStoryReference(null));
    }

    private static Map<String, Object> customField(
        String gid,
        String name,
        String type,
        String valueKey,
        Object value
    ) {
        return new Map<String, Object>{ 'gid' => gid, 'name' => name, 'resource_subtype' => type, valueKey => value };
    }
}
