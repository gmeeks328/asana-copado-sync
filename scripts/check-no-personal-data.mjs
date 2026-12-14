// Privacy guard for the Asana Copado Sync deliverable. Fails when anything that ships (force-app/,
// docs/, scripts/, config/ and the top-level project files) looks like data from a real person or org:
//   - email addresses outside the reserved example domains and .example/.invalid/.test
//   - Salesforce org and user ids (00D..., 005...)
//   - My Domain and other org-specific Salesforce hosts
//   - Asana gids: long numbers must look made up (one digit, zeros, then at most three digits,
//     e.g. 1000000000000001), so a gid copied from a real workspace stands out
//   - anything listed in .privacy-denylist at the repository root (one string per line, matched
//     case-insensitively; the file is git-ignored, so it can name the very things to keep out)
//
//   node scripts/check-no-personal-data.mjs
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../', import.meta.url));
const SCANNED = ['force-app', 'docs', 'scripts', 'config', 'README.md', 'sfdx-project.json', 'package.json'];
const TEXT = /\.(cls|trigger|xml|js|mjs|cjs|html|css|json|md|txt|yml|yaml|sh)$/i;

const CHECKS = [
    {
        what: 'email address',
        pattern: /[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}/g,
        // Reserved for documentation and tests (RFC 2606): example.com/org/net, .example, .invalid, .test
        allow: (m) => /@([a-z0-9-]+\.)*(example\.(com|org|net)|[a-z0-9-]+\.(example|invalid|test))$/i.test(m),
    },
    { what: 'Salesforce org or user id', pattern: /\b00[5D][A-Za-z0-9]{12}(?:[A-Za-z0-9]{3})?\b/g },
    {
        what: 'org-specific Salesforce host',
        pattern: /\b[A-Za-z0-9-]+(?:--[A-Za-z0-9]+)?\.(?:(?:sandbox|develop|scratch)\.)?(?:my\.salesforce\.com|lightning\.force\.com|my\.site\.com|salesforce-setup\.com)\b/gi,
        allow: (m) => /^(your|my|example|acme|login|test)[-.]/i.test(m),
    },
    {
        what: 'real-looking Asana gid',
        pattern: /\b\d{12,19}\b/g,
        allow: (m) => /^[1-9]0+\d{1,3}$/.test(m) && /0{6,}/.test(m),
    },
];

function* files(dir) {
    if (!existsSync(dir)) {
        return;
    }
    if (!statSync(dir).isDirectory()) {
        if (TEXT.test(dir)) {
            yield dir;
        }
        return;
    }
    for (const name of readdirSync(dir)) {
        const path = join(dir, name);
        if (statSync(path).isDirectory()) {
            yield* files(path);
        } else if (TEXT.test(name)) {
            yield path;
        }
    }
}

function denylist() {
    const path = join(ROOT, '.privacy-denylist');
    if (!existsSync(path)) {
        return [];
    }
    return readFileSync(path, 'utf8')
        .split(/\r?\n/)
        .map((line) => line.trim())
        .filter((line) => line && !line.startsWith('#'));
}

const denied = denylist();
const findings = [];
let scanned = 0;
for (const top of SCANNED) {
    for (const path of files(join(ROOT, top))) {
        scanned++;
        const lines = readFileSync(path, 'utf8').split(/\r?\n/);
        lines.forEach((line, index) => {
            const where = `${relative(ROOT, path)}:${index + 1}`;
            for (const check of CHECKS) {
                for (const match of line.matchAll(check.pattern)) {
                    if (!check.allow?.(match[0])) {
                        findings.push(`${where}  ${check.what}: ${match[0]}`);
                    }
                }
            }
            const lower = line.toLowerCase();
            for (const entry of denied) {
                if (lower.includes(entry.toLowerCase())) {
                    // Never echo a denylist entry: it is the private value itself.
                    findings.push(`${where}  matches an entry of .privacy-denylist`);
                }
            }
        });
    }
}

if (findings.length) {
    console.error(`Possible personal or org-specific data in ${findings.length} place(s):\n`);
    for (const finding of findings) {
        console.error(`  ${finding}`);
    }
    console.error('\nReplace it with a neutral placeholder (example.com, "Acme", made-up gids such as 1000000000000001).');
    process.exit(1);
}
console.log(`No personal or org-specific data found in ${scanned} file(s)${denied.length ? ` (${denied.length} denylist entries checked)` : ''}.`);
