@IsTest
private class AsanaSyncConfigTest {
    @IsTest
    static void mapsAsanaStatusesToCopado() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        String project = AsanaTestFactory.PROJECT_GID;

        Assert.areEqual(
            statuses[1],
            cfg.copadoStatusFor(project, AsanaTestFactory.SECTION_DOING, 'Doing', false),
            'outbound-only rows are never read'
        );
        Assert.areEqual(
            statuses[2],
            cfg.copadoStatusFor(project, 'renamed section', 'Done', false),
            'falls back to the name'
        );
        Assert.areEqual(
            statuses[2],
            cfg.copadoStatusFor(project, AsanaTestFactory.SECTION_TODO, 'To do', true),
            'a completed task is done'
        );
        Assert.isNull(cfg.copadoStatusFor(project, 'unknown', 'Backlog', false));
        Assert.isNull(cfg.copadoStatusFor('another project', AsanaTestFactory.SECTION_TODO, 'To do', false));
    }

    @IsTest
    static void completedTaskWithoutCompletingRowUsesItsSection() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        cfg.statuses[2].completesTask = false;

        Assert.areEqual(
            statuses[0],
            cfg.copadoStatusFor(AsanaTestFactory.PROJECT_GID, AsanaTestFactory.SECTION_TODO, 'To do', true)
        );
    }

    @IsTest
    static void mapsCopadoStatusesToAsana() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        List<String> statuses = AsanaTestFactory.statusValues(4);

        Assert.areEqual(
            AsanaTestFactory.SECTION_DOING,
            cfg.outboundStatusFor(AsanaTestFactory.PROJECT_GID, statuses[3]).valueGid
        );
        Assert.isTrue(cfg.outboundStatusFor(AsanaTestFactory.PROJECT_GID, statuses[2]).completesTask);
        Assert.isNull(cfg.outboundStatusFor(AsanaTestFactory.PROJECT_GID, null));
        Assert.isNull(cfg.outboundStatusFor(AsanaTestFactory.PROJECT_GID, 'Not A Status'));
        Assert.isNull(cfg.outboundStatusFor('another project', statuses[0]));
    }

    @IsTest
    static void answersFieldAndProjectQuestions() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();

        Assert.areEqual(
            new List<String>{ AsanaTestFactory.PROJECT_GID, AsanaTestFactory.INTAKE_GID },
            cfg.pollProjectGids(),
            'intake last'
        );
        Assert.areEqual(
            new Set<String>{ 'copado__User_Story_Title__c', 'copado__Status__c', 'copado__Developer__c' },
            new Set<String>(cfg.outboundCopadoFields()),
            'inbound-only fields are not sent'
        );
        Assert.areEqual(4, cfg.inboundFields().size());
        Assert.areEqual('copado__Status__c', cfg.statusField());
        Assert.areEqual('assignee', cfg.fieldForCopado('copado__Developer__c').asanaField);
        Assert.isNull(cfg.fieldFor('due_on'));
        Assert.isNotNull(
            cfg.projectForCopado(AsanaTestFactory.PROJECT_NAME.toUpperCase()),
            'Copado project names match in any case'
        );
        Assert.isNull(cfg.projectForCopado(null));
        Assert.isNull(cfg.projectFor('another project'));
        Assert.areEqual('"Acme Web"', cfg.projectFor(AsanaTestFactory.PROJECT_GID).label());
        Assert.areEqual('project 77', new AsanaSyncConfig.ProjectMapping('77', null, null).label());

        cfg.intakeProjectGid = AsanaTestFactory.PROJECT_GID;
        Assert.areEqual(new List<String>{ AsanaTestFactory.PROJECT_GID }, cfg.pollProjectGids(), 'never polled twice');
        cfg.fields.clear();
        Assert.isNull(cfg.statusField());
    }

    @IsTest
    static void describesMappings() {
        AsanaSyncConfig.FieldMapping custom = new AsanaSyncConfig.FieldMapping(
                'custom_field',
                'copado__Priority__c',
                'Outbound'
            )
            .customField('6000000000000001', 'Points', 'number');
        Assert.isTrue(custom.isOutbound());
        Assert.isFalse(custom.isInbound());
        Assert.areEqual('"Points"', custom.label());
        Assert.isFalse(
            custom.customField('6000000000000001', null, 'formula').isOutbound(),
            'formula fields cannot be written'
        );
        Assert.areEqual('"6000000000000001"', custom.label());
        Assert.areEqual(
            'task name',
            new AsanaSyncConfig.FieldMapping('name', 'copado__User_Story_Title__c', 'Inbound').label()
        );
        Assert.isFalse(
            new AsanaSyncConfig.FieldMapping('created_at', 'copado__User_Story_Title__c', 'Bidirectional').isOutbound(),
            'read-only in Asana'
        );

        AsanaSyncConfig.ProjectMapping project = new AsanaSyncConfig.ProjectMapping('1', 'P', 'C');
        Assert.isFalse(project.statusFromField());
        project.statusSource = AsanaSyncConfig.STATUS_FROM_FIELD;
        Assert.isFalse(project.statusFromField(), 'needs a field');
        project.statusFieldGid = '2';
        Assert.isTrue(project.statusFromField());

        Assert.isTrue(new AsanaSyncConfig.StatusMapping('1', '2', 'x', 'y').onlyOutbound().isInert());
        Assert.isFalse(new AsanaSyncConfig.StatusMapping('1', '2', 'x', 'y').onlyOutbound().target().isInert());
    }

    @IsTest
    static void dropsMappingsThatCannotWork() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        Integer valid = cfg.fields.size();
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('no_such_field', 'copado__User_Story_Title__c', 'Inbound'));
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('custom_field', 'copado__Priority__c', 'Inbound'));
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('due_on', 'No_Such_Field__c', 'Inbound'));
        AsanaSyncConfig.FieldMapping later = new AsanaSyncConfig.FieldMapping('name', 'copado__Subject__c', 'Inbound');
        later.targetObject = 'User Story Task';
        cfg.fields.add(later);

        cfg.validateFields();

        Assert.areEqual(valid, cfg.fields.size());
        Assert.areEqual(3, cfg.problems.size(), String.join(cfg.problems, '\n'));
        Assert.isTrue(cfg.problems[2].contains('No_Such_Field__c'), cfg.problems[2]);
    }

    @IsTest
    static void loadsTheOrgSettings() {
        insert new Asana_Integration_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Sync_Enabled__c = true,
            Workspace_Gid__c = ' ' + AsanaTestFactory.WORKSPACE_GID + ' ',
            Intake_Project_Gid__c = '',
            Intake_Story_Field_Gid__c = ' ' + AsanaTestFactory.STORY_FIELD_GID,
            Log_Retention_Days__c = 7,
            Last_Polled_At__c = Datetime.newInstanceGmt(2026, 10, 1, 12, 0, 0)
        );
        AsanaSyncConfig.reload();

        AsanaSyncConfig cfg = AsanaSyncConfig.get();

        Assert.isTrue(cfg.syncEnabled);
        Assert.areEqual(AsanaTestFactory.WORKSPACE_GID, cfg.workspaceGid, 'trimmed');
        Assert.isNull(cfg.intakeProjectGid);
        Assert.areEqual(AsanaTestFactory.STORY_FIELD_GID, cfg.intakeStoryFieldGid);
        Assert.areEqual(7, cfg.logRetentionDays);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 10, 1, 12, 0, 0), cfg.lastPolledAt);
        Assert.isTrue(cfg === AsanaSyncConfig.get(), 'loaded once per transaction');
    }

    @IsTest
    static void defaultsWithoutSettings() {
        AsanaSyncConfig.reload();
        AsanaSyncConfig cfg = AsanaSyncConfig.get();
        Assert.isFalse(cfg.syncEnabled);
        Assert.areEqual(AsanaSyncConfig.DEFAULT_LOG_RETENTION_DAYS, cfg.logRetentionDays);
    }
}
