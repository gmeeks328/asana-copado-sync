// Shared helpers for the Asana scripts: .env loading, argument parsing and a minimal Asana REST
// client. The token is read from ASANA_TOKEN (environment or .env) and never printed.
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const API = 'https://app.asana.com/api/1.0';

function loadEnv() {
    const file = path.join(ROOT, '.env');
    if (!existsSync(file)) return;
    for (const line of readFileSync(file, 'utf8').split('\n')) {
        const match = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/);
        if (match && !(match[1] in process.env)) process.env[match[1]] = match[2];
    }
}
loadEnv();

export function parseArgs(argv = process.argv.slice(2)) {
    const args = {};
    for (let i = 0; i < argv.length; i++) {
        if (!argv[i].startsWith('--')) continue;
        const key = argv[i].slice(2);
        const next = argv[i + 1];
        args[key] = next && !next.startsWith('--') ? (i++, next) : true;
    }
    return args;
}

/**
 * Checks that a --project value is an Asana gid without echoing it: a personal access token
 * pasted into the wrong argument would otherwise land in scrollback and CI logs.
 */
export function requireGid(value, flag) {
    const text = typeof value === 'string' ? value.trim() : '';
    if (/^\d{1,30}$/.test(text)) return text;
    if (/^\d\/\d+[:/]/.test(text)) {
        throw new Error(
            `${flag} takes a project gid (the number in the project's URL), but was given what looks like an` +
                ' Asana personal access token. The token belongs in .env as ASANA_TOKEN. Treat the one you just' +
                ' passed as exposed: it is now in your shell history.',
        );
    }
    throw new Error(`${flag} takes a project gid: the long number in the project's URL.`);
}

export class AsanaError extends Error {
    constructor(status, body, method, apiPath) {
        const messages = (body?.errors ?? []).map((e) => e.message).join('; ');
        super(`${method} ${apiPath.split('?')[0]} returned HTTP ${status}${messages ? `: ${messages}` : ''}`);
        this.status = status;
        this.body = body;
    }
}

/**
 * One Asana REST call. `body` is wrapped in { data } for JSON requests; pass a FormData for
 * multipart uploads. Returns the parsed body ({ data, next_page, sync, ... }).
 */
export async function asana(method, apiPath, body) {
    const token = process.env.ASANA_TOKEN;
    if (!token) throw new Error('ASANA_TOKEN is missing. Add it to .env (see README.md, Development).');
    const headers = { Authorization: `Bearer ${token}`, Accept: 'application/json' };
    let payload;
    if (body instanceof FormData) payload = body;
    else if (body !== undefined) {
        headers['Content-Type'] = 'application/json';
        payload = JSON.stringify({ data: body });
    }
    for (let attempt = 0; ; attempt++) {
        const res = await fetch(`${API}${apiPath}`, { method, headers, body: payload });
        const text = await res.text();
        let parsed = {};
        try {
            parsed = text ? JSON.parse(text) : {};
        } catch {
            parsed = { errors: [{ message: text.slice(0, 200) }] };
        }
        if (res.status === 429 && attempt < 3) {
            const wait = Number(res.headers.get('retry-after') ?? '5');
            await new Promise((r) => setTimeout(r, Math.min(wait, 60) * 1000));
            continue;
        }
        if (!res.ok) throw new AsanaError(res.status, parsed, method, apiPath);
        return parsed;
    }
}

/** Every page of a GET that returns a list, following next_page.offset. */
export async function asanaAll(apiPath, { maxPages = 50 } = {}) {
    const items = [];
    let offset = null;
    let pages = 0;
    do {
        const sep = apiPath.includes('?') ? '&' : '?';
        const res = await asana('GET', `${apiPath}${offset ? `${sep}offset=${encodeURIComponent(offset)}` : ''}`);
        items.push(...res.data);
        offset = res.next_page?.offset ?? null;
        pages++;
    } while (offset && pages < maxPages);
    return { items, pages, truncated: Boolean(offset) };
}

export function qs(params) {
    return new URLSearchParams(Object.entries(params).filter(([, v]) => v !== undefined && v !== null)).toString();
}
