/**
 * Shared test data: an injected AsanaSyncConfig (so tests never depend on the org's custom
 * metadata), Asana task payloads, and an HTTP mock that answers by method and path and records
 * what was sent. All gids and names are made up.
 */
@IsTest
public class AsanaTestFactory {
    public static final String WORKSPACE_GID = '9000000000000001';
    public static final String PROJECT_GID = '1000000000000001';
    public static final String INTAKE_GID = '1000000000000099';
    public static final String INTAKE_STORY_FIELD_GID = '3000000000000099';
    public static final String SECTION_TODO = '2000000000000001';
    public static final String SECTION_DOING = '2000000000000002';
    public static final String SECTION_DONE = '2000000000000003';
    public static final String STORY_FIELD_GID = '3000000000000001';
    public static final String TASK_GID = '4000000000000001';
    public static final String PROJECT_NAME = 'Asana Sync Test Project';
    public static final String MODIFIED_AT = '2026-10-02T12:00:00.000Z';

    /** Active values of the Copado status picklist, so tests work with any org's values. */
    public static List<String> statusValues(Integer needed) {
        List<String> values = new List<String>();
        for (Schema.PicklistEntry entry : copado__User_Story__c.copado__Status__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                values.add(entry.getValue());
            }
        }
        Assert.isTrue(
            values.size() >= needed,
            'This test needs ' +
                needed +
                ' active copado__User_Story__c.copado__Status__c values; the org has ' +
                values.size() +
                '.'
        );
        return values;
    }

    /**
     * statuses[0] <-> To do, statuses[1] <-> Doing, statuses[2] <-> Done (completes the task), and
     * statuses[3] is a finer Copado status that also sends the task to Doing.
     */
    public static AsanaSyncConfig config() {
        List<String> statuses = statusValues(4);
        AsanaSyncConfig cfg = new AsanaSyncConfig();
        cfg.syncEnabled = true;
        cfg.workspaceGid = WORKSPACE_GID;
        cfg.intakeProjectGid = INTAKE_GID;
        cfg.intakeStoryFieldGid = INTAKE_STORY_FIELD_GID;
        AsanaSyncConfig.ProjectMapping project = new AsanaSyncConfig.ProjectMapping(
            PROJECT_GID,
            'Acme Web',
            PROJECT_NAME
        );
        project.storyFieldGid = STORY_FIELD_GID;
        cfg.projects.add(project);
        cfg.statuses.add(new AsanaSyncConfig.StatusMapping(PROJECT_GID, SECTION_TODO, 'To do', statuses[0]).target());
        cfg.statuses.add(new AsanaSyncConfig.StatusMapping(PROJECT_GID, SECTION_DOING, 'Doing', statuses[1]).target());
        cfg.statuses.add(
            new AsanaSyncConfig.StatusMapping(PROJECT_GID, SECTION_DONE, 'Done', statuses[2]).target().completing()
        );
        cfg.statuses.add(
            new AsanaSyncConfig.StatusMapping(PROJECT_GID, SECTION_DOING, 'Doing', statuses[3]).target().onlyOutbound()
        );
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('name', 'copado__User_Story_Title__c', 'Bidirectional'));
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('notes', 'copado__Functional_Specifications__c', 'Inbound'));
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('status', 'copado__Status__c', 'Bidirectional'));
        cfg.fields.add(new AsanaSyncConfig.FieldMapping('assignee', 'copado__Developer__c', 'Bidirectional'));
        AsanaSyncConfig.instance = cfg;
        return cfg;
    }

    /** A Copado project to link stories to. Orgs that require more than Name fail readably. */
    public static copado__Project__c insertProject() {
        copado__Project__c project = new copado__Project__c(Name = PROJECT_NAME);
        try {
            insert project;
        } catch (DmlException e) {
            Assert.fail(
                'Could not insert a copado__Project__c with only Name set, which every test needs: ' +
                e.getDmlMessage(0)
            );
        }
        return project;
    }

    /** A story, inserted with outbound sync suppressed; linked when taskGid is not null. */
    public static copado__User_Story__c insertStory(Id projectId, String taskGid, String status) {
        copado__User_Story__c story = new copado__User_Story__c(
            copado__User_Story_Title__c = 'Checkout flow',
            copado__Project__c = projectId,
            copado__Status__c = status,
            Asana_Task_Gid__c = taskGid,
            Asana_Project_Gid__c = taskGid == null ? null : PROJECT_GID,
            Asana_Modified_At__c = taskGid == null ? null : '2026-01-01T00:00:00.000Z'
        );
        AsanaSyncContext.inboundInProgress = true;
        insert story;
        AsanaSyncContext.inboundInProgress = false;
        return [
            SELECT Id, Name, copado__Status__c, copado__User_Story_Title__c
            FROM copado__User_Story__c
            WHERE Id = :story.Id
        ];
    }

    public static Map<String, Object> taskNode(String gid, String sectionGid, Boolean completed) {
        return new Map<String, Object>{
            'gid' => gid,
            'resource_type' => 'task',
            'resource_subtype' => 'default_task',
            'name' => 'Checkout flow',
            'notes' => 'As a shopper I want to pay\n- card',
            'html_notes' => '<body>As a shopper <strong>I want</strong> to pay<ul><li>card</li></ul></body>',
            'completed' => completed,
            'completed_at' => completed ? '2026-10-02T11:00:00.000Z' : null,
            'created_at' => '2026-10-01T10:00:00.000Z',
            'due_on' => '2026-11-01',
            'modified_at' => MODIFIED_AT,
            'permalink_url' => 'https://app.asana.com/0/' +
            PROJECT_GID +
            '/' +
            gid,
            'assignee' => new Map<String, Object>{
                'gid' => '5000000000000001',
                'email' => UserInfo.getUserEmail(),
                'name' => 'Test User'
            },
            'parent' => null,
            'num_subtasks' => 0,
            'memberships' => new List<Object>{
                new Map<String, Object>{
                    'project' => new Map<String, Object>{ 'gid' => PROJECT_GID },
                    'section' => new Map<String, Object>{ 'gid' => sectionGid, 'name' => sectionName(sectionGid) }
                }
            },
            'custom_fields' => new List<Object>{ storyField(null) }
        };
    }

    public static Map<String, Object> storyField(String text) {
        return new Map<String, Object>{
            'gid' => STORY_FIELD_GID,
            'name' => AsanaSyncConfig.STORY_FIELD_NAME,
            'resource_subtype' => 'text',
            'text_value' => text,
            'display_value' => text
        };
    }

    /** A task in the intake project whose "Copado Story" field names a story. */
    public static Map<String, Object> intakeNode(String gid, String storyName) {
        Map<String, Object> node = taskNode(gid, null, false);
        node.put('name', storyName);
        node.put(
            'memberships',
            new List<Object>{
                new Map<String, Object>{
                    'project' => new Map<String, Object>{ 'gid' => INTAKE_GID },
                    'section' => null
                }
            }
        );
        Map<String, Object> field = storyField(storyName);
        field.put('gid', '3000000000000099'); // the intake project's own field: matched by name
        node.put('custom_fields', new List<Object>{ field });
        return node;
    }

    public static AsanaTask task(String gid, String sectionGid, Boolean completed) {
        return AsanaTask.fromNode(taskNode(gid, sectionGid, completed));
    }

    public static String sectionName(String sectionGid) {
        if (sectionGid == SECTION_TODO) {
            return 'To do';
        }
        if (sectionGid == SECTION_DOING) {
            return 'Doing';
        }
        return sectionGid == SECTION_DONE ? 'Done' : null;
    }

    // ---- subtask sync (Phase 2) ----

    public static final String SUBTASK_GID = '6000000000000001';
    public static final String SUBTASK_MODIFIED_AT = '2026-10-03T09:00:00.000Z';

    /** A first-level subtask as GET /tasks/{gid}/subtasks lists it. */
    public static Map<String, Object> subtaskNode(String gid, String name, Boolean completed) {
        return new Map<String, Object>{
            'gid' => gid,
            'resource_type' => 'task',
            'name' => name,
            'notes' => 'Check the totals',
            'completed' => completed,
            'modified_at' => SUBTASK_MODIFIED_AT,
            'permalink_url' => 'https://app.asana.com/0/0/' + gid,
            'parent' => new Map<String, Object>{ 'gid' => TASK_GID }
        };
    }

    /** A Copado task, inserted with the sync's triggers suppressed; linked when gid is not null. */
    public static copado__User_Story_Task__c insertTask(Id storyId, String subject, String status, String gid) {
        copado__User_Story_Task__c task = new copado__User_Story_Task__c(
            copado__User_Story__c = storyId,
            copado__Subject__c = subject,
            copado__Status__c = status,
            Asana_Task_Gid__c = gid,
            Asana_Modified_At__c = gid == null ? null : '2026-01-01T00:00:00.000Z',
            Asana_Last_Synced__c = gid == null ? null : Datetime.now()
        );
        AsanaSyncContext.inboundInProgress = true;
        insert task;
        AsanaSyncContext.inboundInProgress = false;
        return task;
    }

    /** One entry of an events feed: a task event, with an optional parent. */
    public static Map<String, Object> taskEvent(String action, String taskGid, String parentType, String parentGid) {
        return new Map<String, Object>{
            'action' => action,
            'resource' => new Map<String, Object>{ 'gid' => taskGid, 'resource_type' => 'task' },
            'parent' => parentGid == null
                ? null
                : new Map<String, Object>{ 'gid' => parentGid, 'resource_type' => parentType }
        };
    }

    public static String events(List<Object> events, String syncToken, Boolean hasMore) {
        return JSON.serialize(new Map<String, Object>{ 'data' => events, 'sync' => syncToken, 'has_more' => hasMore });
    }

    /** What Asana answers a read without a valid sync token. */
    public static String eventsRestart(String syncToken) {
        return JSON.serialize(
            new Map<String, Object>{
                'errors' => new List<Object>{
                    new Map<String, Object>{ 'message' => 'Sync token invalid or too old.' }
                },
                'sync' => syncToken
            }
        );
    }

    // ---- sprints and releases (AsanaPlanning) ----

    public static final String SPRINT_FIELD_GID = '3000000000000201';
    public static final String RELEASE_FIELD_GID = '3000000000000202';
    public static final String OPTION_GID = '6000000000000001';
    public static final String OTHER_OPTION_GID = '6000000000000002';

    /** config() plus single-select fields "Sprint" and "Release" mapped both ways to the story's lookups. */
    public static AsanaSyncConfig planningConfig() {
        AsanaSyncConfig cfg = config();
        cfg.fields.add(
            new AsanaSyncConfig.FieldMapping(AsanaFieldCatalog.CUSTOM_FIELD, 'copado__Sprint__c', 'Bidirectional')
                .customField(SPRINT_FIELD_GID, 'Sprint', 'enum')
        );
        cfg.fields.add(
            new AsanaSyncConfig.FieldMapping(AsanaFieldCatalog.CUSTOM_FIELD, 'copado__Release__c', 'Bidirectional')
                .customField(RELEASE_FIELD_GID, 'Release', 'enum')
        );
        return cfg;
    }

    /** A single-select custom field on a task; optionGid null for an empty field. */
    public static Map<String, Object> enumField(String fieldGid, String optionGid, String optionName) {
        return new Map<String, Object>{
            'gid' => fieldGid,
            'name' => fieldGid == SPRINT_FIELD_GID ? 'Sprint' : 'Release',
            'resource_subtype' => 'enum',
            'enum_value' => optionGid == null
                ? null
                : new Map<String, Object>{ 'gid' => optionGid, 'name' => optionName, 'enabled' => true },
            'display_value' => optionName
        };
    }

    /** taskNode() with a "Sprint" field showing the option (null for an empty field). */
    public static Map<String, Object> sprintTaskNode(String gid, String optionGid, String optionName) {
        Map<String, Object> node = taskNode(gid, SECTION_TODO, false);
        ((List<Object>) node.get('custom_fields')).add(enumField(SPRINT_FIELD_GID, optionGid, optionName));
        return node;
    }

    /** A sprint, inserted without queuing it for Asana. */
    public static copado__Sprint__c insertSprint(Id projectId, String name, String optionGid) {
        copado__Sprint__c sprint = new copado__Sprint__c(Name = name, Asana_Option_Gid__c = optionGid);
        sprint.put('copado__Project__c', projectId);
        AsanaSyncContext.inboundInProgress = true;
        insert sprint;
        AsanaSyncContext.inboundInProgress = false;
        return sprint;
    }

    /** A release, inserted without queuing it for Asana. */
    public static copado__Release__c insertRelease(Id projectId, String name, String optionGid) {
        copado__Release__c release = new copado__Release__c(Name = name, Asana_Option_Gid__c = optionGid);
        release.put('copado__Project__c', projectId);
        AsanaSyncContext.inboundInProgress = true;
        insert release;
        AsanaSyncContext.inboundInProgress = false;
        return release;
    }

    /** GET /custom_fields/{gid} answer listing options: each { gid, name, enabled }. */
    public static String fieldOptions(List<List<Object>> options) {
        List<Object> optionNodes = new List<Object>();
        for (List<Object> o : options) {
            optionNodes.add(new Map<String, Object>{ 'gid' => o[0], 'name' => o[1], 'enabled' => o[2] });
        }
        return data(new Map<String, Object>{ 'gid' => SPRINT_FIELD_GID, 'enum_options' => optionNodes });
    }

    public static String page(List<Object> nodes, String nextOffset) {
        return JSON.serialize(
            new Map<String, Object>{
                'data' => nodes,
                'next_page' => nextOffset == null
                    ? null
                    : new Map<String, Object>{
                          'offset' => nextOffset,
                          'path' => '/tasks',
                          'uri' => 'https://example.com'
                      }
            }
        );
    }

    public static String data(Object value) {
        return JSON.serialize(new Map<String, Object>{ 'data' => value });
    }

    public static String error(String message) {
        return JSON.serialize(
            new Map<String, Object>{ 'errors' => new List<Object>{ new Map<String, Object>{ 'message' => message } } }
        );
    }

    /** Answers the first route whose method matches and whose regex finds a match in the path. */
    public class AsanaMock implements HttpCalloutMock {
        private List<List<Object>> routes = new List<List<Object>>();
        public List<HttpRequest> requests = new List<HttpRequest>();

        public AsanaMock reply(String method, String pathPattern, Integer status, String body) {
            return replyIfBodyContains(method, pathPattern, null, status, body);
        }

        /** Like reply(), for requests whose body contains bodyPart. */
        public AsanaMock replyIfBodyContains(
            String method,
            String pathPattern,
            String bodyPart,
            Integer status,
            String body
        ) {
            routes.add(new List<Object>{ method, Pattern.compile(pathPattern), status, body, bodyPart });
            return this;
        }

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            String path = path(req);
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(200);
            res.setBody('{"data":{}}');
            for (List<Object> route : routes) {
                String bodyPart = (String) route[4];
                if (
                    (String) route[0] == req.getMethod() &&
                    ((Pattern) route[1]).matcher(path).find() &&
                    (bodyPart == null || (req.getBody() != null && req.getBody().contains(bodyPart)))
                ) {
                    res.setStatusCode((Integer) route[2]);
                    res.setBody((String) route[3]);
                    break;
                }
            }
            return res;
        }

        /** Requests sent with this method whose path contains the text. */
        public List<HttpRequest> sent(String method, String pathPart) {
            List<HttpRequest> result = new List<HttpRequest>();
            for (HttpRequest req : requests) {
                if (req.getMethod() == method && path(req).contains(pathPart)) {
                    result.add(req);
                }
            }
            return result;
        }
    }

    public static String path(HttpRequest req) {
        return req.getEndpoint().removeStart(AsanaClient.ENDPOINT);
    }

    /** The `data` object of a JSON request body. */
    public static Map<String, Object> bodyData(HttpRequest req) {
        return (Map<String, Object>) ((Map<String, Object>) JSON.deserializeUntyped(req.getBody())).get('data');
    }

    public static Integer logCount(String status) {
        return [SELECT COUNT() FROM Asana_Sync_Log__c WHERE Status__c = :status];
    }
}
