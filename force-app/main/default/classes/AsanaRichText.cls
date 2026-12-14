/**
 * Converts between Salesforce rich text (HTML) and Asana's html_notes, a strict XML subset wrapped
 * in <body>: strong, em, u, s, code, pre, blockquote, h1, h2, ul, ol, li, a and hr, with line
 * breaks as literal newlines. Anything else is unwrapped to its text. Entities are decoded and
 * only &amp; &lt; &gt; &quot; are written, because Asana escapes numeric references again.
 *
 * sameContent() compares through the converter, so a story whose rich text already says what the
 * Asana notes say is left alone even when the markup differs (<b> vs <strong>, <p> vs newlines).
 */
public inherited sharing class AsanaRichText {
    private static final Pattern TOKEN = Pattern.compile(
        '(?s)<!--.*?-->|<(/?)([A-Za-z][A-Za-z0-9]*)((?:[^>"\']|"[^"]*"|\'[^\']*\')*)>'
    );
    private static final Pattern HREF = Pattern.compile('(?i)\\bhref\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))');
    private static final Pattern ENTITY = Pattern.compile(
        '&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,10});'
    );

    /** Salesforce tag -> Asana tag. */
    private static final Map<String, String> TO_ASANA = new Map<String, String>{
        'strong' => 'strong',
        'b' => 'strong',
        'em' => 'em',
        'i' => 'em',
        'u' => 'u',
        's' => 's',
        'strike' => 's',
        'del' => 's',
        'code' => 'code',
        'tt' => 'code',
        'kbd' => 'code',
        'samp' => 'code',
        'pre' => 'pre',
        'blockquote' => 'blockquote',
        'h1' => 'h1',
        'h2' => 'h2',
        'h3' => 'h2',
        'h4' => 'h2',
        'h5' => 'h2',
        'h6' => 'h2',
        'ul' => 'ul',
        'ol' => 'ol',
        'li' => 'li',
        'a' => 'a'
    };
    /** Asana tag -> Salesforce tag. */
    private static final Map<String, String> FROM_ASANA = new Map<String, String>{
        'strong' => 'b',
        'em' => 'i',
        'u' => 'u',
        's' => 's',
        'code' => 'code',
        'pre' => 'pre',
        'blockquote' => 'blockquote',
        'h1' => 'h1',
        'h2' => 'h2',
        'ul' => 'ul',
        'ol' => 'ol',
        'li' => 'li',
        'a' => 'a'
    };
    private static final Set<String> BLOCK = new Set<String>{ 'h1', 'h2', 'ul', 'ol', 'li', 'pre', 'blockquote' };
    private static final Set<String> INLINE = new Set<String>{ 'strong', 'em', 'u', 's', 'code', 'a' };
    /** Salesforce tags whose end starts a new line. */
    private static final Set<String> LINE_END = new Set<String>{ 'p', 'div', 'tr', 'table', 'dt', 'dd' };
    private static final Set<String> SKIP_CONTENT = new Set<String>{ 'script', 'style', 'head', 'title' };
    private static final Map<String, String> NAMED = new Map<String, String>{
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => '\'',
        'nbsp' => ' ',
        'ndash' => '\u2013',
        'mdash' => '\u2014',
        'lsquo' => '\u2018',
        'rsquo' => '\u2019',
        'ldquo' => '\u201C',
        'rdquo' => '\u201D',
        'hellip' => '\u2026',
        'bull' => '\u2022',
        'middot' => '\u00B7',
        'copy' => '\u00A9',
        'reg' => '\u00AE',
        'trade' => '\u2122',
        'euro' => '\u20AC',
        'times' => '\u00D7'
    };

    /** Salesforce rich text -> Asana html_notes. Null and blank give an empty body. */
    public static String toAsana(String html) {
        Writer out = new Writer();
        if (String.isBlank(html)) {
            return out.finish();
        }
        Matcher m = TOKEN.matcher(html);
        Integer position = 0;
        Integer skipDepth = 0;
        Integer preDepth = 0;
        while (m.find()) {
            if (skipDepth == 0) {
                out.text(html.substring(position, m.start()), preDepth > 0);
            }
            position = m.end();
            String tag = m.group(2);
            if (tag == null) {
                continue; // comment
            }
            tag = tag.toLowerCase();
            Boolean closing = m.group(1) == '/';
            if (SKIP_CONTENT.contains(tag)) {
                skipDepth = Math.max(0, skipDepth + (closing ? -1 : 1));
                continue;
            }
            if (skipDepth > 0) {
                continue;
            }
            String target = TO_ASANA.get(tag);
            if (tag == 'br') {
                out.newline();
            } else if (tag == 'hr') {
                out.rule();
            } else if (target == null) {
                if (closing && LINE_END.contains(tag)) {
                    out.newline();
                } else if (closing && (tag == 'td' || tag == 'th')) {
                    out.text(' ', false);
                }
            } else if (closing) {
                if (out.close(target) && target == 'pre') {
                    preDepth = Math.max(0, preDepth - 1);
                }
            } else if (target == 'a') {
                String href = safeHref(m.group(3));
                if (href == null) {
                    out.open('a', null); // keeps nesting simple; unwrapped when written
                } else {
                    out.open('a', href);
                }
            } else {
                out.open(target, null);
                if (target == 'pre') {
                    preDepth++;
                }
            }
        }
        if (skipDepth == 0) {
            out.text(html.substring(position), preDepth > 0);
        }
        return out.finish();
    }

    /** Plain text -> Asana html_notes. */
    public static String plainToAsana(String text) {
        return '<body>' + (text == null ? '' : escape(text.replace('\r\n', '\n'), false)) + '</body>';
    }

    /** Asana html_notes -> Salesforce rich text. */
    public static String fromAsana(String asanaHtml) {
        if (String.isBlank(asanaHtml)) {
            return null;
        }
        List<String> out = new List<String>();
        Matcher m = TOKEN.matcher(asanaHtml);
        Integer position = 0;
        Integer preDepth = 0;
        while (m.find()) {
            out.add(textFromAsana(asanaHtml.substring(position, m.start()), preDepth > 0));
            position = m.end();
            String tag = m.group(2);
            if (tag == null) {
                continue;
            }
            tag = tag.toLowerCase();
            Boolean closing = m.group(1) == '/';
            if (tag == 'hr') {
                out.add('<hr>');
                continue;
            }
            String target = FROM_ASANA.get(tag);
            if (target == null) {
                continue; // body, img, mentions' wrappers and anything newer: keep the text only
            }
            if (target == 'pre') {
                preDepth = Math.max(0, preDepth + (closing ? -1 : 1));
            }
            if (closing) {
                out.add('</' + target + '>');
            } else if (target == 'a') {
                String href = safeHref(m.group(3));
                out.add(href == null ? '<a>' : '<a href="' + escape(href, true) + '" target="_blank">');
            } else {
                out.add('<' + target + '>');
            }
        }
        out.add(textFromAsana(asanaHtml.substring(position), preDepth > 0));
        String result = String.join(out, '');
        return String.isBlank(result.replace('<br>', '')) ? null : result;
    }

    /** Whether a Salesforce rich text value already says what the Asana notes say. */
    public static Boolean sameContent(String salesforceHtml, String asanaHtml) {
        // equals(): Apex == ignores case, which would hide a change of case.
        return toAsana(salesforceHtml).equals(toAsana(fromAsana(asanaHtml)));
    }

    /** Decodes HTML entities to characters. Unknown named entities are kept as written. */
    public static String decode(String text) {
        if (text == null || !text.contains('&')) {
            return text;
        }
        Matcher m = ENTITY.matcher(text);
        List<String> out = new List<String>();
        Integer position = 0;
        while (m.find()) {
            out.add(text.substring(position, m.start()));
            position = m.end();
            String name = m.group(1);
            String decoded;
            if (name.startsWith('#x') || name.startsWith('#X')) {
                decoded = fromCodePoint(hexToInt(name.substring(2)));
            } else if (name.startsWith('#')) {
                decoded = fromCodePoint(Integer.valueOf(name.substring(1)));
            } else {
                decoded = NAMED.get(name.toLowerCase());
            }
            out.add(decoded == null ? m.group(0) : decoded);
        }
        out.add(text.substring(position));
        return String.join(out, '');
    }

    public static String escape(String text, Boolean attribute) {
        String result = text.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;');
        return attribute ? result.replace('"', '&quot;') : result;
    }

    private static String textFromAsana(String text, Boolean inPre) {
        if (String.isEmpty(text)) {
            return '';
        }
        String result = text.replace('&apos;', '&#39;');
        return inPre ? result : result.replace('\n', '<br>');
    }

    private static String safeHref(String attributes) {
        if (attributes == null) {
            return null;
        }
        Matcher m = HREF.matcher(attributes);
        if (!m.find()) {
            return null;
        }
        String href = m.group(1) != null ? m.group(1) : (m.group(2) != null ? m.group(2) : m.group(3));
        href = decode(href).trim();
        String lower = href.toLowerCase();
        return lower.startsWith('https://') || lower.startsWith('http://') || lower.startsWith('mailto:') ? href : null;
    }

    private static String fromCodePoint(Integer codePoint) {
        if (codePoint == null || codePoint <= 0 || codePoint > 1114111 || codePoint == 160) {
            return ' ';
        }
        return String.fromCharArray(new List<Integer>{ codePoint });
    }

    private static Integer hexToInt(String hex) {
        Integer value = 0;
        for (Integer i = 0; i < hex.length(); i++) {
            value = value * 16 + '0123456789abcdef'.indexOf(hex.substring(i, i + 1).toLowerCase());
        }
        return value;
    }

    /** Builds well-formed Asana markup: tags are closed in order and blocks never sit inside inline tags. */
    private class Writer {
        private List<String> parts = new List<String>();
        private List<String> stack = new List<String>();
        /** Whether each open tag was written (an <a> without a usable href is not). */
        private List<Boolean> written = new List<Boolean>();
        private Boolean atBlockEdge = true;

        public void text(String raw, Boolean inPre) {
            if (String.isEmpty(raw)) {
                return;
            }
            String value = decode(raw);
            if (!inPre) {
                value = value.replaceAll('[\\s\u00A0]+', ' ').replace('\u00A0', ' ');
                if (atBlockEdge) {
                    value = value.replaceAll('^ +', '');
                }
                if (value == '') {
                    return;
                }
            }
            parts.add(escape(value, false));
            atBlockEdge = false;
        }

        public void newline() {
            parts.add('\n');
            atBlockEdge = true;
        }

        public void rule() {
            closeInline();
            trimEnd();
            parts.add('<hr />');
            atBlockEdge = true;
        }

        public void open(String tag, String href) {
            if (BLOCK.contains(tag)) {
                closeInline();
                trimEnd();
                if (tag == 'li' && !stack.contains('ul') && !stack.contains('ol')) {
                    push('ul', null);
                }
                atBlockEdge = true;
            }
            push(tag, href);
        }

        /** Closes the innermost open `tag` and everything opened inside it. False if it was not open. */
        public Boolean close(String tag) {
            Integer index = -1;
            for (Integer i = stack.size() - 1; i >= 0 && index < 0; i--) {
                if (stack[i] == tag) {
                    index = i;
                }
            }
            if (index < 0) {
                return false;
            }
            if (BLOCK.contains(tag)) {
                trimEnd();
            }
            while (stack.size() > index) {
                pop();
            }
            if (BLOCK.contains(tag)) {
                atBlockEdge = true;
            }
            return true;
        }

        public String finish() {
            while (!stack.isEmpty()) {
                pop();
            }
            String body = String.join(parts, '');
            body = body.replaceAll('^[\\s]+', '').replaceAll('[\\s]+$', '');
            return '<body>' + body + '</body>';
        }

        private void push(String tag, String href) {
            Boolean write = tag != 'a' || href != null;
            if (write) {
                parts.add(tag == 'a' ? '<a href="' + escape(href, true) + '">' : '<' + tag + '>');
            }
            stack.add(tag);
            written.add(write);
        }

        private void pop() {
            Integer last = stack.size() - 1;
            if (written[last]) {
                parts.add('</' + stack[last] + '>');
            }
            stack.remove(last);
            written.remove(last);
        }

        private void closeInline() {
            while (!stack.isEmpty() && INLINE.contains(stack[stack.size() - 1])) {
                pop();
            }
        }

        /** Drops whitespace and newlines written just before a block boundary. */
        private void trimEnd() {
            while (!parts.isEmpty()) {
                String last = parts[parts.size() - 1];
                String trimmed = last.replaceAll('[ \\n]+$', '');
                if (trimmed == last) {
                    return;
                }
                if (trimmed == '') {
                    parts.remove(parts.size() - 1);
                } else {
                    parts[parts.size() - 1] = trimmed;
                    return;
                }
            }
        }
    }
}
