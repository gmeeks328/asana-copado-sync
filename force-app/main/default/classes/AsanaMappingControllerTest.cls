@IsTest
private class AsanaMappingControllerTest {
    private static final String PROJECT = AsanaTestFactory.PROJECT_GID;
    private static final String TODO = AsanaTestFactory.SECTION_TODO;
    private static final String DOING = AsanaTestFactory.SECTION_DOING;
    private static final String DONE = AsanaTestFactory.SECTION_DONE;
    private static final String PRIORITY_GID = '3000000000000002';
    private static final String RANK_GID = '3000000000000003';

    @TestSetup
    static void setup() {
        insert new Asana_Integration_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Workspace_Gid__c = AsanaTestFactory.WORKSPACE_GID
        );
    }

    // ------------------------------------------------------------------ read

    @IsTest
    static void freshOrgSuggestsTheBasicFields() {
        noSavedMappings();

        AsanaMappingController.MappingState state = AsanaMappingController.getState();

        Assert.areEqual(AsanaTestFactory.WORKSPACE_GID, state.workspaceGid);
        Assert.isTrue(state.projects.isEmpty());
        Assert.isTrue(state.fieldsSuggested);
        Set<String> suggested = new Set<String>();
        for (AsanaMappingController.FieldView f : state.fields) {
            suggested.add(f.asanaField + '>' + f.copadoField.toLowerCase());
            Assert.areEqual(AsanaSyncConfig.DIR_BIDIRECTIONAL, f.direction);
        }
        Assert.isTrue(suggested.contains('name>copado__user_story_title__c'), String.valueOf(suggested));
        Assert.isTrue(suggested.contains('status>copado__status__c'), String.valueOf(suggested));
        Assert.isFalse(state.catalog.isEmpty());
        Assert.isFalse(state.compatibleFields.get(AsanaFieldCatalog.NAME).isEmpty());
        Assert.isTrue(state.compatibleFields.containsKey(AsanaFieldCatalog.CUSTOM_FIELD + ':number'));
        Assert.isFalse(state.copadoStatuses.isEmpty());
        String sprintLabel;
        for (
            AsanaMappingController.OptionView o : state.compatibleFields.get(AsanaFieldCatalog.CUSTOM_FIELD + ':enum')
        ) {
            if (o.value == 'copado__Sprint__c') {
                sprintLabel = o.label;
            }
        }
        Assert.isTrue(sprintLabel.endsWith('each option is a Copado sprint'), sprintLabel);
    }

    @IsTest
    static void savedMappingsAreReadBackWithoutRemovedRows() {
        List<String> statuses = AsanaTestFactory.statusValues(3);
        AsanaMappingController.projectRecordsOverride = new List<Asana_Project_Mapping__mdt>{
            projectRecord(PROJECT, true),
            projectRecord('1000000000000002', false)
        };
        AsanaMappingController.statusRecordsOverride = new List<Asana_Status_Mapping__mdt>{
            statusRecord(PROJECT, TODO, statuses[0], false, true),
            statusRecord(PROJECT, DOING, statuses[1], true, true),
            statusRecord(PROJECT, DONE, statuses[2], true, false) // removed earlier: inert
        };
        AsanaMappingController.fieldRecordsOverride = new List<Asana_Field_Mapping__mdt>{
            new Asana_Field_Mapping__mdt(
                DeveloperName = 'F_1',
                Active__c = true,
                Asana_Field__c = 'name',
                Copado_Field__c = 'copado__User_Story_Title__c',
                Direction__c = 'Inbound',
                Target_Object__c = AsanaSyncConfig.TARGET_USER_STORY
            ),
            new Asana_Field_Mapping__mdt(
                DeveloperName = 'F_2',
                Active__c = false,
                Asana_Field__c = 'notes',
                Copado_Field__c = 'copado__Functional_Specifications__c',
                Direction__c = 'Inbound'
            )
        };

        AsanaMappingController.MappingState state = AsanaMappingController.getState();

        Assert.areEqual(1, state.projects.size(), 'the inactive project is left out');
        Assert.areEqual('Acme Web', state.projects[0].copadoProjectName);
        Assert.areEqual(2, state.projects[0].statuses.size(), 'the inert row is left out');
        Assert.isFalse(state.fieldsSuggested);
        Assert.areEqual(1, state.fields.size());
        Assert.areEqual('Inbound', state.fields[0].direction);
    }

    @IsTest
    static void listsTheWorkspaceProjectsByName() {
        AsanaTestFactory.config();
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply(
                    'GET',
                    '^/projects\\?workspace=' + AsanaTestFactory.WORKSPACE_GID,
                    200,
                    AsanaTestFactory.page(
                        new List<Object>{ named('1000000000000002', 'zebra'), named(PROJECT, 'Apollo') },
                        null
                    )
                )
        );

        Test.startTest();
        List<AsanaMappingController.OptionView> projects = AsanaMappingController.getAsanaProjects();
        Test.stopTest();

        Assert.areEqual(2, projects.size());
        Assert.areEqual('Apollo', projects[0].label);
        Assert.areEqual(PROJECT, projects[0].value);
    }

    @IsTest
    static void projectsNeedAWorkspace() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.workspaceGid = null;
        try {
            AsanaMappingController.getAsanaProjects();
            Assert.fail('listed projects without a workspace');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('workspace'), e.getMessage());
        }
    }

    @IsTest
    static void projectDetailsSuggestAStatusForEachSection() {
        List<String> statuses = AsanaTestFactory.statusValues(1);
        Test.setMock(HttpCalloutMock.class, projectMock(true));

        Test.startTest();
        AsanaMappingController.ProjectDetails details = AsanaMappingController.getProjectDetails(PROJECT);
        Test.stopTest();

        Assert.areEqual(3, details.sections.size());
        Assert.areEqual(AsanaTestFactory.STORY_FIELD_GID, details.storyFieldGid, 'found, and not offered as a field');
        Assert.areEqual(2, details.customFields.size());
        AsanaMappingController.CustomFieldView priority = details.customFields[0];
        Assert.areEqual('enum', priority.type);
        Assert.areEqual(1, priority.options.size(), 'disabled options are left out');
        // A section named exactly like a Copado status maps to it.
        AsanaMappingController.OptionView exact = AsanaMappingController.suggested(
            new AsanaMappingController.OptionView('1', statuses[0].toUpperCase()),
            statuses
        );
        Assert.areEqual(statuses[0], exact.suggestedStatus);
    }

    @IsTest
    static void keywordsSuggestStatuses() {
        List<String> statuses = new List<String>{ 'Backlog', 'In Progress', 'Completed', 'Cancelled' };
        Assert.areEqual('In Progress', suggestion('Doing', statuses));
        Assert.areEqual('In Progress', suggestion('WIP 🚧', statuses));
        Assert.areEqual('Backlog', suggestion('Icebox', statuses));
        Assert.areEqual('Cancelled', suggestion('Won\'t do', statuses));
        Assert.isNull(suggestion('Misc', statuses));
        AsanaMappingController.OptionView finished = AsanaMappingController.suggested(
            new AsanaMappingController.OptionView('1', 'Done ✅'),
            statuses
        );
        Assert.areEqual('Completed', finished.suggestedStatus);
        Assert.isTrue(finished.suggestCompletes);
        Assert.isNull(suggestion('Backlogged items', new List<String>{ 'Draft' }), 'no word boundary match');
    }

    @IsTest
    static void badProjectGidIsRefused() {
        try {
            AsanaMappingController.getProjectDetails('../users');
            Assert.fail('accepted a bad gid');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('not an Asana project gid'), e.getMessage());
        }
    }

    // ------------------------------------------------------------------ save

    @IsTest
    static void savePreparesNewProjectsAndBuildsRecords() {
        noSavedMappings();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        insert new copado__Project__c(Name = 'Acme Web');
        AsanaTestFactory.AsanaMock mock = projectMock(false);
        mock.reply(
            'POST',
            '/addCustomFieldSetting',
            200,
            AsanaTestFactory.data(
                new Map<String, Object>{
                    'custom_field' => new Map<String, Object>{ 'gid' => AsanaTestFactory.STORY_FIELD_GID }
                }
            )
        );
        Test.setMock(HttpCalloutMock.class, mock);

        Map<String, Object> payload = payload(statuses);
        Test.startTest();
        AsanaMappingController.SaveResult result = AsanaMappingController.save(JSON.serialize(payload));
        Test.stopTest();

        Assert.isTrue(result.errors.isEmpty(), String.valueOf(result.errors));
        Assert.areEqual('test-deployment', result.jobId);
        Assert.areEqual(new List<String>{ 'Apollo' }, result.prepared);
        Map<String, Metadata.CustomMetadata> records = byName(AsanaMappingController.lastContainer);
        Metadata.CustomMetadata projectRow = records.get(ns() + 'Asana_Project_Mapping.P_' + PROJECT);
        Assert.areEqual(AsanaTestFactory.STORY_FIELD_GID, value(projectRow, 'Story_Field_Gid__c'));
        Assert.areEqual(true, value(projectRow, 'Active__c'));

        // Two sections mean statuses[1]: only the first is where Copado sends the task.
        Metadata.CustomMetadata doingRow = records.get(
            ns() + 'Asana_Status_Mapping.' + AsanaMappingController.statusName(PROJECT, DOING, statuses[1])
        );
        Metadata.CustomMetadata doneRow = records.get(
            ns() + 'Asana_Status_Mapping.' + AsanaMappingController.statusName(PROJECT, DONE, statuses[2])
        );
        Metadata.CustomMetadata extraRow = records.get(
            ns() + 'Asana_Status_Mapping.' + AsanaMappingController.statusName(PROJECT, DOING, statuses[3])
        );
        Assert.areEqual(true, value(doingRow, 'Outbound_Target__c'));
        Assert.areEqual(true, value(doneRow, 'Completes_Task__c'));
        Assert.areEqual(true, value(extraRow, 'Outbound_Only__c'));
        Assert.areEqual(true, value(extraRow, 'Outbound_Target__c'));
        Integer fieldRecords = 0;
        for (String name : records.keySet()) {
            fieldRecords += name.startsWith(ns() + 'Asana_Field_Mapping.F_') ? 1 : 0;
        }
        Assert.areEqual(2, fieldRecords);
    }

    @IsTest
    static void saveDeactivatesWhatWasRemoved() {
        List<String> statuses = AsanaTestFactory.statusValues(4);
        insert new copado__Project__c(Name = 'Acme Web');
        AsanaMappingController.projectRecordsOverride = new List<Asana_Project_Mapping__mdt>{
            projectRecord(PROJECT, true),
            projectRecord('1000000000000002', true)
        };
        AsanaMappingController.statusRecordsOverride = new List<Asana_Status_Mapping__mdt>{
            statusRecord(PROJECT, '2000000000000009', statuses[0], false, true)
        };
        AsanaMappingController.fieldRecordsOverride = new List<Asana_Field_Mapping__mdt>{
            new Asana_Field_Mapping__mdt(
                DeveloperName = 'F_old',
                Label = 'Old',
                Active__c = true,
                Asana_Field__c = 'due_on',
                Copado_Field__c = 'copado__Status__c',
                Direction__c = 'Inbound'
            )
        };
        Map<String, Object> payload = payload(statuses);
        ((Map<String, Object>) ((List<Object>) payload.get('projects'))[0])
            .put('storyFieldGid', AsanaTestFactory.STORY_FIELD_GID);

        AsanaMappingController.SaveResult result = AsanaMappingController.save(JSON.serialize(payload));

        Assert.isTrue(result.errors.isEmpty(), String.valueOf(result.errors));
        Assert.isTrue(result.prepared.isEmpty(), 'the project already has its field');
        Map<String, Metadata.CustomMetadata> records = byName(AsanaMappingController.lastContainer);
        Assert.areEqual(false, value(records.get(ns() + 'Asana_Project_Mapping.P_1000000000000002'), 'Active__c'));
        Metadata.CustomMetadata removedStatus = records.get(ns() + 'Asana_Status_Mapping.S_old');
        Assert.areEqual(true, value(removedStatus, 'Outbound_Only__c'));
        Assert.areEqual(false, value(removedStatus, 'Outbound_Target__c'));
        Assert.areEqual(false, value(records.get(ns() + 'Asana_Field_Mapping.F_old'), 'Active__c'));
    }

    @IsTest
    static void saveRefusesBrokenMappings() {
        noSavedMappings();
        List<String> statuses = AsanaTestFactory.statusValues(1);
        Map<String, Object> brokenProject = new Map<String, Object>{
            'projectGid' => PROJECT,
            'projectName' => 'Apollo',
            'copadoProjectName' => 'Nope',
            'statusSource' => AsanaSyncConfig.STATUS_FROM_FIELD,
            'sections' => new List<Object>{
                new Map<String, Object>{ 'valueGid' => TODO, 'valueName' => 'To do', 'copadoStatus' => 'Not a status' }
            },
            'extras' => new List<Object>{ new Map<String, Object>{ 'copadoStatus' => 'Also not', 'valueGid' => TODO } }
        };
        Map<String, Object> payload = new Map<String, Object>{
            'projects' => new List<Object>{
                brokenProject,
                new Map<String, Object>{ 'projectGid' => 'x', 'projectName' => 'Broken' },
                new Map<String, Object>{
                    'projectGid' => PROJECT,
                    'copadoProjectName' => null,
                    'statusSource' => 'Tea leaves'
                }
            },
            'fields' => new List<Object>{
                field('status', 'copado__Status__c', 'Bidirectional'),
                field('status', 'copado__Status__c', 'Bidirectional'),
                field('completed', 'copado__Status__c', 'Bidirectional'),
                field('mystery', 'copado__Status__c', 'Inbound'),
                field('custom_field', 'copado__Status__c', 'Inbound'),
                field('name', 'Nope__c', 'Sideways'),
                field('due_on', 'copado__User_Story_Title__c', 'Inbound')
            }
        };

        AsanaMappingController.SaveResult result = AsanaMappingController.save(JSON.serialize(payload));
        String all = String.join(result.errors, '\n');

        Assert.isNull(result.jobId);
        for (
            String expected : new List<String>{
                'does not exist',
                'single-select field',
                'is not an active Copado status',
                'choose a project',
                'is mapped twice',
                'choose its Copado project',
                'unknown status source',
                'map at least one',
                'another mapping already writes',
                'can only be copied from Asana',
                'unknown Asana field',
                'choose the Asana custom field',
                'choose a direction',
                'choose a Copado field',
                'cannot hold this Asana field',
                'Map Status only once'
            }
        ) {
            Assert.isTrue(all.contains(expected), 'missing "' + expected + '" in:\n' + all);
        }
        Assert.isTrue(statuses.size() > 0);
    }

    @IsTest
    static void saveReportsAProjectThatCannotBePrepared() {
        noSavedMappings();
        List<String> statuses = AsanaTestFactory.statusValues(4);
        insert new copado__Project__c(Name = 'Acme Web');
        Test.setMock(
            HttpCalloutMock.class,
            projectMock(false).reply('POST', '/addCustomFieldSetting', 403, AsanaTestFactory.error('Forbidden'))
        );

        Test.startTest();
        AsanaMappingController.SaveResult result = AsanaMappingController.save(JSON.serialize(payload(statuses)));
        Test.stopTest();

        Assert.areEqual(1, result.errors.size(), String.valueOf(result.errors));
        Assert.isTrue(result.errors[0].contains('Could not add the "Copado Story" field'), result.errors[0]);
        Assert.isTrue(result.errors[0].contains('Forbidden'), result.errors[0]);
        Assert.isNull(result.jobId);
    }

    @IsTest
    static void unreadablePayloadIsReported() {
        AsanaMappingController.SaveResult result = AsanaMappingController.save('{not json');
        Assert.isTrue(result.errors[0].startsWith('Could not read the changes'), result.errors[0]);
    }

    // ------------------------------------------------------------------ save status

    @IsTest
    static void saveStatusReadsTheCallbackLog() {
        Assert.isFalse(AsanaMappingController.getSaveStatus('0Af000000000001').done);
        Assert.isFalse(AsanaMappingController.getSaveStatus('not-an-id').done);

        Metadata.DeployResult ok = new Metadata.DeployResult();
        ok.id = '0Af000000000001';
        ok.status = Metadata.DeployStatus.Succeeded;
        new AsanaMappingDeployCallback('Mappings saved by tester.').handleResult(ok, null);

        AsanaMappingController.SaveStatus status = AsanaMappingController.getSaveStatus('0Af000000000001');
        Assert.isTrue(status.done);
        Assert.isTrue(status.success);
        Assert.areEqual('Mappings saved by tester.', status.message);
    }

    @IsTest
    static void failedDeploymentIsLoggedWithReasons() {
        Metadata.DeployMessage failure = new Metadata.DeployMessage();
        failure.fullName = 'Asana_Field_Mapping.F_1';
        failure.problem = 'Bad value';
        Metadata.DeployResult failed = new Metadata.DeployResult();
        failed.id = '0Af000000000002';
        failed.status = Metadata.DeployStatus.Failed;
        failed.details = new Metadata.DeployDetails();
        failed.details.componentFailures = new List<Metadata.DeployMessage>{ failure };

        new AsanaMappingDeployCallback('summary').handleResult(failed, null);

        AsanaMappingController.SaveStatus status = AsanaMappingController.getSaveStatus('0Af000000000002');
        Assert.isTrue(status.done);
        Assert.isFalse(status.success);
        Assert.isTrue(status.message.contains('Asana_Field_Mapping.F_1: Bad value'), status.message);

        Metadata.DeployResult errored = new Metadata.DeployResult();
        errored.id = '0Af000000000003';
        errored.status = Metadata.DeployStatus.Failed;
        errored.errorMessage = 'Deployment canceled';
        new AsanaMappingDeployCallback('summary').handleResult(errored, null);
        Assert.isTrue(AsanaMappingController.getSaveStatus('0Af000000000003').message.contains('Deployment canceled'));
    }

    // ------------------------------------------------------------------ helpers

    private static void noSavedMappings() {
        AsanaMappingController.projectRecordsOverride = new List<Asana_Project_Mapping__mdt>();
        AsanaMappingController.statusRecordsOverride = new List<Asana_Status_Mapping__mdt>();
        AsanaMappingController.fieldRecordsOverride = new List<Asana_Field_Mapping__mdt>();
    }

    /** One project, To do -> s0, Doing -> s1, Done -> s1 (completes), plus s3 sent to Doing. */
    private static Map<String, Object> payload(List<String> statuses) {
        return new Map<String, Object>{
            'projects' => new List<Object>{
                new Map<String, Object>{
                    'projectGid' => PROJECT,
                    'projectName' => 'Apollo',
                    'copadoProjectName' => 'Acme Web',
                    'statusSource' => AsanaSyncConfig.STATUS_FROM_SECTION,
                    'sections' => new List<Object>{
                        section(TODO, 'To do', statuses[0], false),
                        section(DOING, 'Doing', statuses[1], false),
                        section(DONE, 'Done', statuses[2], true),
                        section('2000000000000004', 'Parked', null, false)
                    },
                    'extras' => new List<Object>{
                        new Map<String, Object>{
                            'copadoStatus' => statuses[3],
                            'valueGid' => DOING,
                            'valueName' => 'Doing'
                        }
                    }
                }
            },
            'fields' => new List<Object>{
                field('name', 'copado__User_Story_Title__c', 'Bidirectional'),
                new Map<String, Object>{
                    'asanaField' => 'custom_field',
                    'customFieldGid' => RANK_GID,
                    'customFieldName' => 'Rank',
                    'customFieldType' => 'number',
                    'copadoField' => 'copado__Priority__c',
                    'direction' => 'Inbound'
                }
            }
        };
    }

    private static Map<String, Object> section(String gid, String name, String status, Boolean completes) {
        return new Map<String, Object>{
            'valueGid' => gid,
            'valueName' => name,
            'copadoStatus' => status,
            'completesTask' => completes
        };
    }

    private static Map<String, Object> field(String asanaField, String copadoField, String direction) {
        return new Map<String, Object>{
            'asanaField' => asanaField,
            'copadoField' => copadoField,
            'direction' => direction
        };
    }

    private static Map<String, Object> named(String gid, String name) {
        return new Map<String, Object>{ 'gid' => gid, 'name' => name };
    }

    /** Sections To do, Doing, Done; custom fields Priority (enum), Rank (number) and, if asked, Copado Story. */
    private static AsanaTestFactory.AsanaMock projectMock(Boolean withStoryField) {
        List<Object> settings = new List<Object>{
            new Map<String, Object>{
                'custom_field' => new Map<String, Object>{
                    'gid' => PRIORITY_GID,
                    'name' => 'Priority',
                    'resource_subtype' => 'enum',
                    'enum_options' => new List<Object>{
                        new Map<String, Object>{ 'gid' => '1', 'name' => 'High', 'enabled' => true },
                        new Map<String, Object>{ 'gid' => '2', 'name' => 'Old', 'enabled' => false }
                    }
                }
            },
            new Map<String, Object>{
                'custom_field' => new Map<String, Object>{
                    'gid' => RANK_GID,
                    'name' => 'Rank',
                    'resource_subtype' => 'number'
                }
            }
        };
        if (withStoryField) {
            settings.add(
                new Map<String, Object>{
                    'custom_field' => new Map<String, Object>{
                        'gid' => AsanaTestFactory.STORY_FIELD_GID,
                        'name' => AsanaSyncConfig.STORY_FIELD_NAME,
                        'resource_subtype' => 'text'
                    }
                }
            );
        }
        return new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '/sections',
                200,
                AsanaTestFactory.page(
                    new List<Object>{ named(TODO, 'To do'), named(DOING, 'Doing'), named(DONE, 'Done') },
                    null
                )
            )
            .reply('GET', '/custom_field_settings', 200, AsanaTestFactory.page(settings, null));
    }

    private static Asana_Project_Mapping__mdt projectRecord(String gid, Boolean active) {
        return new Asana_Project_Mapping__mdt(
            DeveloperName = 'P_' + gid,
            Label = 'Project ' + gid,
            Active__c = active,
            Project_Gid__c = gid,
            Project_Name__c = 'Apollo',
            Copado_Project_Name__c = 'Acme Web',
            Status_Source__c = AsanaSyncConfig.STATUS_FROM_SECTION,
            Story_Field_Gid__c = AsanaTestFactory.STORY_FIELD_GID
        );
    }

    private static Asana_Status_Mapping__mdt statusRecord(
        String projectGid,
        String valueGid,
        String status,
        Boolean outboundOnly,
        Boolean target
    ) {
        return new Asana_Status_Mapping__mdt(
            DeveloperName = outboundOnly && !target ? 'S_inert' : 'S_old',
            Label = 'Status',
            Project_Gid__c = projectGid,
            Asana_Value_Gid__c = valueGid,
            Asana_Value_Name__c = 'Section',
            Copado_Status__c = status,
            Outbound_Only__c = outboundOnly,
            Outbound_Target__c = target,
            Completes_Task__c = false
        );
    }

    private static String suggestion(String name, List<String> statuses) {
        return AsanaMappingController.suggested(new AsanaMappingController.OptionView('1', name), statuses)
            .suggestedStatus;
    }

    private static Map<String, Metadata.CustomMetadata> byName(Metadata.DeployContainer container) {
        Map<String, Metadata.CustomMetadata> result = new Map<String, Metadata.CustomMetadata>();
        for (Metadata.Metadata md : container.getMetadata()) {
            result.put(md.fullName, (Metadata.CustomMetadata) md);
        }
        return result;
    }

    private static Object value(Metadata.CustomMetadata record, String field) {
        Assert.isNotNull(record, 'record missing');
        for (Metadata.CustomMetadataValue v : record.values) {
            if (v.field == ns() + field) {
                return v.value;
            }
        }
        return null;
    }

    private static String ns() {
        return AsanaSetup.namespacePrefix();
    }
}
