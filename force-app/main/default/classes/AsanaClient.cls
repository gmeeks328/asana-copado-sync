/**
 * Minimal REST client for the Asana API. Authentication comes from the Asana_API named credential,
 * whose Asana external credential adds "Authorization: Bearer <token>" to every request.
 *
 * Asana answers errors with { "errors": [ { "message": ... } ] }. Rate limiting (429), server
 * errors and an unusable token (401) can succeed later; anything else Asana refuses (400, 402, 403,
 * 404, 410) is marked permanent, so the outbox parks it instead of retrying.
 */
public inherited sharing class AsanaClient {
    public static final String ENDPOINT = 'callout:Asana_API';
    /**
     * The opt_fields every task read asks for. scripts/asana/verify-api.mjs checks the same list
     * against the live API; keep the two in step.
     */
    public static final String TASK_FIELDS = String.join(
        new List<String>{
            'name',
            'notes',
            'html_notes',
            'completed',
            'completed_at',
            'created_at',
            'due_on',
            'modified_at',
            'permalink_url',
            'resource_subtype',
            'assignee.email',
            'assignee.name',
            'memberships.project.gid',
            'memberships.section.gid',
            'memberships.section.name',
            'custom_fields.gid',
            'custom_fields.name',
            'custom_fields.resource_subtype',
            'custom_fields.display_value',
            'custom_fields.text_value',
            'custom_fields.number_value',
            'custom_fields.enum_value.name',
            'custom_fields.multi_enum_values.name',
            'custom_fields.date_value.date',
            'custom_fields.people_value.email',
            'parent.gid',
            'num_subtasks'
        },
        ','
    );
    private static final Integer TIMEOUT_MS = 20000;
    private static final Set<Integer> RETRYABLE = new Set<Integer>{ 401, 408, 409, 412, 429 };

    public class AsanaException extends Exception {
        public Integer statusCode;
        /** Asana refused the request itself (e.g. the task was deleted): repeating it won't help. */
        public Boolean permanent = false;
    }

    /** One page of a list endpoint. */
    public class ListPage {
        public List<Object> data = new List<Object>();
        /** Offset of the next page, or null on the last page. */
        public String nextOffset;
    }

    /** GET returning the `data` object. */
    public Map<String, Object> getObject(String path) {
        return (Map<String, Object>) call('GET', path, null, null).get('data');
    }

    /** GET of one page of a list endpoint. Pass the previous page's nextOffset, or null. */
    public ListPage getPage(String path, String offset) {
        String full = offset == null ? path : path + (path.contains('?') ? '&' : '?') + 'offset=' + encode(offset);
        Map<String, Object> body = call('GET', full, null, null);
        ListPage page = new ListPage();
        Object data = body.get('data');
        if (data instanceof List<Object>) {
            page.data = (List<Object>) data;
        }
        Object next = body.get('next_page');
        if (next instanceof Map<String, Object>) {
            page.nextOffset = (String) ((Map<String, Object>) next).get('offset');
        }
        return page;
    }

    /** POST/PUT/DELETE with a JSON body wrapped in { data }. Returns the response's `data`. */
    public Object send(String method, String path, Map<String, Object> data) {
        String body = data == null ? null : JSON.serialize(new Map<String, Object>{ 'data' => data });
        return call(method, path, body, 'application/json').get('data');
    }

    /** POST as multipart/form-data, for the attachments endpoint. Text parts only. */
    public Object sendForm(String path, Map<String, String> parts) {
        String boundary = 'asanaCopadoSync' + String.valueOf(Crypto.getRandomInteger()).remove('-');
        List<String> lines = new List<String>();
        for (String name : parts.keySet()) {
            lines.add('--' + boundary);
            lines.add('Content-Disposition: form-data; name="' + name + '"');
            lines.add('');
            lines.add(parts.get(name) == null ? '' : parts.get(name));
        }
        lines.add('--' + boundary + '--');
        lines.add('');
        return call('POST', path, String.join(lines, '\r\n'), 'multipart/form-data; boundary=' + boundary).get('data');
    }

    private Map<String, Object> call(String method, String path, String body, String contentType) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(ENDPOINT + path);
        req.setMethod(method);
        req.setTimeout(TIMEOUT_MS);
        req.setHeader('Accept', 'application/json');
        if (body != null) {
            req.setHeader('Content-Type', contentType);
            req.setBody(body);
        }
        HttpResponse res = new Http().send(req);
        Integer status = res.getStatusCode();
        String text = res.getBody();
        Map<String, Object> parsed;
        try {
            parsed = String.isBlank(text)
                ? new Map<String, Object>()
                : (Map<String, Object>) JSON.deserializeUntyped(text);
        } catch (Exception e) {
            throw failure(status, 'Asana returned HTTP ' + status + ' with a non-JSON body: ' + abbreviate(text));
        }
        if (status < 200 || status >= 300) {
            throw failure(
                status,
                method + ' ' + path.substringBefore('?') + ' returned HTTP ' + status + messages(parsed)
            );
        }
        return parsed;
    }

    @TestVisible
    private static AsanaException failure(Integer status, String message) {
        AsanaException e = new AsanaException(message);
        e.statusCode = status;
        e.permanent = status >= 400 && status < 500 && !RETRYABLE.contains(status);
        return e;
    }

    private static String messages(Map<String, Object> parsed) {
        Object errors = parsed.get('errors');
        if (!(errors instanceof List<Object>)) {
            return '';
        }
        List<String> result = new List<String>();
        for (Object item : (List<Object>) errors) {
            if (item instanceof Map<String, Object>) {
                Object message = ((Map<String, Object>) item).get('message');
                if (message != null) {
                    result.add(String.valueOf(message));
                }
            }
        }
        return result.isEmpty() ? '' : ': ' + abbreviate(String.join(result, '; '));
    }

    public static String encode(String value) {
        return EncodingUtil.urlEncode(value == null ? '' : value, 'UTF-8');
    }

    /** Builds a query string from name -> value, leaving out null values. */
    public static String query(Map<String, String> params) {
        List<String> parts = new List<String>();
        for (String name : params.keySet()) {
            if (params.get(name) != null) {
                parts.add(name + '=' + encode(params.get(name)));
            }
        }
        return parts.isEmpty() ? '' : '?' + String.join(parts, '&');
    }

    private static String abbreviate(String value) {
        return value == null ? '' : value.abbreviate(1000);
    }
}
