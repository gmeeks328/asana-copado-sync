@IsTest
private class AsanaClientTest {
    @IsTest
    static void readsObjectsAndFollowsPages() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply(
                'GET',
                '^/users/me',
                200,
                AsanaTestFactory.data(new Map<String, Object>{ 'gid' => '1', 'name' => 'Sync Bot' })
            )
            .reply(
                'GET',
                'offset=page2',
                200,
                AsanaTestFactory.page(new List<Object>{ new Map<String, Object>{ 'gid' => '12' } }, null)
            )
            .reply(
                'GET',
                '^/tasks',
                200,
                AsanaTestFactory.page(new List<Object>{ new Map<String, Object>{ 'gid' => '11' } }, 'page2')
            );
        Test.setMock(HttpCalloutMock.class, mock);
        AsanaClient client = new AsanaClient();

        Assert.areEqual('Sync Bot', client.getObject('/users/me').get('name'));
        AsanaClient.ListPage first = client.getPage('/tasks?project=1', null);
        AsanaClient.ListPage second = client.getPage('/tasks?project=1', first.nextOffset);

        Assert.areEqual('11', ((Map<String, Object>) first.data[0]).get('gid'));
        Assert.areEqual('page2', first.nextOffset);
        Assert.areEqual('12', ((Map<String, Object>) second.data[0]).get('gid'));
        Assert.isNull(second.nextOffset, 'last page');
        Assert.areEqual('callout:Asana_API/users/me', mock.requests[0].getEndpoint());
        Assert.areEqual('/tasks?project=1&offset=page2', AsanaTestFactory.path(mock.requests[2]));
        Assert.areEqual('GET', mock.requests[0].getMethod());
        Assert.isNull(mock.requests[0].getHeader('Content-Type'), 'no body, no content type');
    }

    @IsTest
    static void wrapsJsonBodiesInData() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('PUT', '^/tasks/42$', 200, AsanaTestFactory.data(new Map<String, Object>{ 'gid' => '42' }));
        Test.setMock(HttpCalloutMock.class, mock);

        Object result = new AsanaClient().send('PUT', '/tasks/42', new Map<String, Object>{ 'name' => 'Checkout' });

        Assert.areEqual('42', ((Map<String, Object>) result).get('gid'));
        Assert.areEqual('application/json', mock.requests[0].getHeader('Content-Type'));
        Assert.areEqual('Checkout', AsanaTestFactory.bodyData(mock.requests[0]).get('name'));
    }

    @IsTest
    static void sendsMultipartForms() {
        AsanaTestFactory.AsanaMock mock = new AsanaTestFactory.AsanaMock()
            .reply('POST', '^/attachments$', 200, AsanaTestFactory.data(new Map<String, Object>{ 'gid' => '7' }));
        Test.setMock(HttpCalloutMock.class, mock);

        new AsanaClient().sendForm('/attachments', new Map<String, String>{ 'parent' => '42', 'name' => null });

        HttpRequest req = mock.requests[0];
        String contentType = req.getHeader('Content-Type');
        Assert.isTrue(contentType.startsWith('multipart/form-data; boundary='), contentType);
        String boundary = contentType.substringAfter('boundary=');
        Assert.isTrue(
            req.getBody().contains('--' + boundary + '\r\nContent-Disposition: form-data; name="parent"\r\n\r\n42\r\n'),
            req.getBody()
        );
        Assert.isTrue(req.getBody().contains('name="name"\r\n\r\n\r\n'), 'a null part is sent empty');
        Assert.isTrue(req.getBody().endsWith('--' + boundary + '--\r\n'), req.getBody());
    }

    @IsTest
    static void refusalsArePermanentAndOverloadIsRetryable() {
        Test.setMock(
            HttpCalloutMock.class,
            new AsanaTestFactory.AsanaMock()
                .reply('GET', '^/tasks/404', 404, AsanaTestFactory.error('Unknown object: 404'))
                .reply('GET', '^/tasks/429', 429, AsanaTestFactory.error('Rate limit exceeded'))
                .reply('GET', '^/tasks/500', 500, '<html>Bad gateway</html>')
                .reply('GET', '^/tasks/204', 204, '')
        );
        AsanaClient client = new AsanaClient();

        AsanaClient.AsanaException notFound = failure(client, '/tasks/404?opt_fields=name');
        Assert.areEqual(404, notFound.statusCode);
        Assert.isTrue(notFound.permanent);
        Assert.areEqual(
            'GET /tasks/404 returned HTTP 404: Unknown object: 404',
            notFound.getMessage(),
            'no query string in messages'
        );

        AsanaClient.AsanaException limited = failure(client, '/tasks/429');
        Assert.areEqual(429, limited.statusCode);
        Assert.isFalse(limited.permanent);

        AsanaClient.AsanaException broken = failure(client, '/tasks/500');
        Assert.isFalse(broken.permanent);
        Assert.isTrue(broken.getMessage().contains('non-JSON'), broken.getMessage());

        Assert.isNull(client.getObject('/tasks/204'), 'an empty success has no data');
    }

    @IsTest
    static void classifiesStatusCodes() {
        Assert.isTrue(AsanaClient.failure(400, 'x').permanent);
        Assert.isTrue(AsanaClient.failure(403, 'x').permanent);
        Assert.isFalse(AsanaClient.failure(401, 'x').permanent, 'a token can be replaced');
        Assert.isFalse(AsanaClient.failure(412, 'x').permanent);
        Assert.isFalse(AsanaClient.failure(503, 'x').permanent);
    }

    @IsTest
    static void buildsQueryStrings() {
        Assert.areEqual(
            '?opt_fields=name%2Cnotes',
            AsanaClient.query(new Map<String, String>{ 'opt_fields' => 'name,notes' })
        );
        Assert.areEqual('', AsanaClient.query(new Map<String, String>{ 'modified_since' => null }));
        Assert.areEqual('a+b%40example.com', AsanaClient.encode('a b@example.com'));
        Assert.areEqual('', AsanaClient.encode(null));
    }

    private static AsanaClient.AsanaException failure(AsanaClient client, String path) {
        try {
            client.getObject(path);
        } catch (AsanaClient.AsanaException e) {
            return e;
        }
        Assert.fail('expected an AsanaException for ' + path);
        return null;
    }
}
