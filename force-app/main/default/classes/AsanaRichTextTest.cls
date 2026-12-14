@IsTest
private class AsanaRichTextTest {
    @IsTest
    static void convertsSalesforceRichTextToAsana() {
        Assert.areEqual(
            '<body>Hello <strong>world</strong>\nSecond line</body>',
            AsanaRichText.toAsana('<p>Hello <b>world</b></p><p>Second&nbsp;line</p>')
        );
        Assert.areEqual(
            '<body><h2>Title</h2><ul><li>one</li><li>two <em>it</em></li></ul></body>',
            AsanaRichText.toAsana('<h3>Title</h3><ul><li>one</li><li>two <i>it</i></li></ul>')
        );
        Assert.areEqual(
            '<body><u>u</u> <s>s</s> <code>c</code></body>',
            AsanaRichText.toAsana('<u>u</u> <strike>s</strike> <tt>c</tt>')
        );
        Assert.areEqual(
            '<body><ul><li>orphan</li></ul></body>',
            AsanaRichText.toAsana('<li>orphan</li>'),
            'a list item gets a list'
        );
        Assert.areEqual('<body></body>', AsanaRichText.toAsana(null));
        Assert.areEqual('<body></body>', AsanaRichText.toAsana('  '));
    }

    @IsTest
    static void keepsTheMarkupWellFormed() {
        Assert.areEqual(
            '<body><strong>bold <em>both</em></strong> after</body>',
            AsanaRichText.toAsana('<b>bold <i>both</b> after</i>'),
            'misnested tags are closed in order'
        );
        Assert.areEqual(
            '<body><strong>x</strong><ul><li>y</li></ul></body>',
            AsanaRichText.toAsana('<b>x<ul><li>y</li></ul></b>'),
            'blocks never sit inside inline tags'
        );
        Assert.areEqual('<body><em>open</em></body>', AsanaRichText.toAsana('<i>open'), 'unclosed tags are closed');
    }

    @IsTest
    static void keepsOnlySafeLinks() {
        Assert.areEqual(
            '<body><a href="https://example.com/a?b=1&amp;c=2">safe</a> bad <a href="mailto:team@example.com">mail</a></body>',
            AsanaRichText.toAsana(
                '<a href="https://example.com/a?b=1&amp;c=2" target="_blank">safe</a> <a href="javascript:alert(1)">bad</a> ' +
                '<a href=\'mailto:team@example.com\'>mail</a>'
            )
        );
    }

    @IsTest
    static void decodesEntitiesAndEscapesOnlyWhatAsanaNeeds() {
        Assert.areEqual(
            '<body>5 &lt; 6 &amp; xA “q” &amp;unknown;</body>',
            AsanaRichText.toAsana('5 &lt; 6 &amp; &#160;x&#x41; &ldquo;q&rdquo; &unknown;')
        );
        Assert.areEqual(' '.length(), 1);
        Assert.areEqual(' ', AsanaRichText.decode('&#0;'), 'invalid code points become a space');
        Assert.areEqual('plain', AsanaRichText.decode('plain'));
        Assert.isNull(AsanaRichText.decode(null));
        Assert.areEqual('a &amp; &quot;b&quot;', AsanaRichText.escape('a & "b"', true));
    }

    @IsTest
    static void dropsScriptsCommentsAndUnknownTags() {
        Assert.areEqual(
            '<body>a\nb<hr />c d</body>',
            AsanaRichText.toAsana(
                '<style>p { color: red }</style><span>a</span><br>b<!-- note --><hr><table><tr><td>c</td><td>d</td></tr></table>'
            )
        );
    }

    @IsTest
    static void keepsWhitespaceInsidePre() {
        Assert.areEqual(
            '<body><pre>line 1\n  indented</pre></body>',
            AsanaRichText.toAsana('<pre>line 1\n  indented</pre>')
        );
        Assert.areEqual(
            '<pre>line 1\n  indented</pre>',
            AsanaRichText.fromAsana('<body><pre>line 1\n  indented</pre></body>')
        );
    }

    @IsTest
    static void convertsPlainText() {
        Assert.areEqual('<body>a &lt; b\nc</body>', AsanaRichText.plainToAsana('a < b\r\nc'));
        Assert.areEqual('<body></body>', AsanaRichText.plainToAsana(null));
    }

    @IsTest
    static void convertsAsanaNotesToSalesforceRichText() {
        Assert.areEqual(
            'Hi <b>there</b><br><a href="https://example.com" target="_blank">x</a><a>y</a><hr>it&#39;s',
            AsanaRichText.fromAsana(
                '<body>Hi <strong>there</strong>\n<a href="https://example.com">x</a><a href="javascript:x">y</a><hr />it&apos;s</body>'
            )
        );
        Assert.areEqual(
            'mention',
            AsanaRichText.fromAsana('<body><a data-asana-gid="1">mention</a></body>')
                .replace('<a>', '')
                .replace('</a>', '')
        );
        Assert.isNull(AsanaRichText.fromAsana('<body>\n</body>'));
        Assert.isNull(AsanaRichText.fromAsana(null));
    }

    @IsTest
    static void comparesContentNotMarkup() {
        Assert.isTrue(AsanaRichText.sameContent('<p>Hi <b>there</b></p>', '<body>Hi <strong>there</strong></body>'));
        Assert.isFalse(AsanaRichText.sameContent('<p>hi</p>', '<body>Hi</body>'), 'a change of case is a change');
        String notes = '<body>As a shopper <strong>I want</strong> to pay<ul><li>card</li></ul></body>';
        Assert.areEqual(
            notes,
            AsanaRichText.toAsana(AsanaRichText.fromAsana(notes)),
            'Asana notes survive a round trip'
        );
    }
}
