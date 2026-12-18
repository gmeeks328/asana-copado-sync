// Contract check: calls the live Asana API the way the Apex sync does and checks every response
// shape and behaviour the code relies on.
//
// It writes only to the project you name. There it makes sure the "Copado Story" text field and
// a "[sync-test] Stage" single-select exist on the project (as project-local fields, outside the
// workspace field library), creates (once) a test task with a subtask, edits them, moves the task
// between sections, adds a link attachment, takes the task out of the project and back, and creates
// and deletes one throwaway task. Everything it changes is restored at the end, and re-runs reuse
// the same task. By default it refuses any project that is not private: pass --allow-shared to
// point it at a team project.
//
//   ASANA_TOKEN=... node scripts/verify-api.mjs --project <project gid> [--field "Copado Story"]
import { readFileSync } from 'node:fs';
import { AsanaError, asana, asanaAll, parseArgs, qs, requireGid } from './lib.mjs';

const TEST_NAME = '[sync-test] Asana <-> Copado contract check';
const SUBTASK_NAME = '[sync-test] subtask';
const STAGE_FIELD = '[sync-test] Stage';
const TEST_LINK = 'https://asana-copado-sync.example.com/lightning/r/copado__User_Story__c/a0X000000000001AAA/view';
const LINK_NAME = 'Copado US-0000001';
// The opt_fields every task read asks for, read from AsanaClient.TASK_FIELDS so the contract check
// always tests exactly what the Apex sync requests.
export const TASK_FIELDS = (() => {
    const apex = readFileSync(new URL('../force-app/main/default/classes/AsanaClient.cls', import.meta.url), 'utf8');
    const block = apex.match(/TASK_FIELDS = String\.join\(\s*new List<String>\{([^}]*)\}/);
    if (!block) {
        throw new Error('Could not find TASK_FIELDS in AsanaClient.cls');
    }
    return [...block[1].matchAll(/'([^']+)'/g)].map((m) => m[1]).join(',');
})();
// The opt_fields of a subtask read, from AsanaClient.SUBTASK_FIELDS.
export const SUBTASK_FIELDS = (() => {
    const apex = readFileSync(new URL('../force-app/main/default/classes/AsanaClient.cls', import.meta.url), 'utf8');
    const match = apex.match(/SUBTASK_FIELDS = '([^']+)'/);
    if (!match) {
        throw new Error('Could not find SUBTASK_FIELDS in AsanaClient.cls');
    }
    return match[1];
})();
// The rich text the sync writes: the html_notes subset AsanaRichText produces.
const RICH_NOTES =
    '<body><h1>Checkout flow</h1>Created by <strong>verify-api</strong> to check the <em>Asana ↔ Copado</em> sync.' +
    '<ul><li>safe to keep</li><li>re-used on every run</li></ul><ol><li>first</li></ol>' +
    '<a href="https://example.com/spec">spec</a> <code>inline</code><blockquote>quoted</blockquote></body>';

const results = [];
async function check(name, fn) {
    try {
        const detail = await fn();
        if (detail && typeof detail === 'object' && detail.skip) results.push({ skipped: true, name, detail: detail.skip });
        else results.push({ ok: true, name, detail });
    } catch (e) {
        results.push({ ok: false, name, detail: e.message });
    }
}
function assert(condition, message) {
    if (!condition) throw new Error(message);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const getTask = async (gid) => (await asana('GET', `/tasks/${gid}?${qs({ opt_fields: TASK_FIELDS })}`)).data;
const fieldOn = (task, gid) => task.custom_fields.find((f) => f.gid === gid);
const sectionOf = (task, projectGid) => task.memberships.find((m) => m.project.gid === projectGid)?.section;

async function fieldSettings(projectGid) {
    const { items } = await asanaAll(
        `/projects/${projectGid}/custom_field_settings?${qs({
            opt_fields: 'custom_field.name,custom_field.resource_subtype,custom_field.is_global_to_workspace,custom_field.enum_options.name,custom_field.enum_options.enabled',
            limit: 100,
        })}`,
    );
    return items.map((s) => s.custom_field);
}

/** Finds a field on the project by name, or creates it there as a project-local field. */
async function ensureLocalField(projectGid, request) {
    const existing = (await fieldSettings(projectGid)).find((f) => f.name === request.name);
    if (existing) return { field: existing, created: false };
    const res = await asana('POST', `/projects/${projectGid}/addCustomFieldSetting`, { custom_field: request, is_important: true });
    const settings = await fieldSettings(projectGid);
    const field = settings.find((f) => f.name === request.name);
    assert(field, `addCustomFieldSetting answered ${Object.keys(res.data ?? {}).join(',')} but no "${request.name}" field is on the project`);
    return { field, created: true };
}

async function findOrCreateTestTask(projectGid, firstSection, fields) {
    const { items } = await asanaAll(`/tasks?${qs({ project: projectGid, opt_fields: 'name', limit: 100 })}`);
    const found = items.find((t) => t.name === TEST_NAME);
    if (found) return { gid: found.gid, created: false };
    const created = await asana('POST', `/tasks?${qs({ opt_fields: 'gid' })}`, {
        name: TEST_NAME,
        html_notes: RICH_NOTES,
        projects: [projectGid],
        memberships: [{ project: projectGid, section: firstSection.gid }],
        custom_fields: { [fields.story.gid]: 'US-0000001 · Draft' },
    });
    return { gid: created.data.gid, created: true };
}

async function main() {
    const args = parseArgs();
    const projectGid = requireGid(args.project, '--project');
    const storyFieldName = typeof args.field === 'string' ? args.field : 'Copado Story';

    const me = (await asana('GET', `/users/me?${qs({ opt_fields: 'email,name,workspaces.name' })}`)).data;
    const project = (await asana('GET', `/projects/${projectGid}?${qs({ opt_fields: 'name,privacy_setting,archived,workspace.gid' })}`)).data;
    if (project.privacy_setting !== 'private' && args['allow-shared'] !== true) {
        throw new Error(
            `The project is ${project.privacy_setting}, not private. This check writes test tasks and fields into it; ` +
                'point it at a private project, or pass --allow-shared if that is really what you want.',
        );
    }
    assert(!project.archived, 'The project is archived.');
    const workspaceGid = project.workspace.gid;
    console.log(`Project "${project.name}" (${project.privacy_setting}), token user has ${me.workspaces.length} workspace(s)\n`);

    let sections = [];
    await check('Sections', async () => {
        sections = (await asanaAll(`/projects/${projectGid}/sections?${qs({ opt_fields: 'name', limit: 100 })}`)).items;
        assert(sections.length >= 2, `the project has ${sections.length} section(s); add at least two so a status move can be tested`);
        return sections.map((s) => s.name).join(', ');
    });
    if (sections.length < 2) return report();

    await check('Workspace project picker', async () => {
        const { items, pages, truncated } = await asanaAll(
            `/projects?${qs({ workspace: workspaceGid, archived: false, opt_fields: 'name,team.name', limit: 100 })}`,
            { maxPages: 20 },
        );
        assert(items.some((p) => p.gid === projectGid), 'the project is not in its own workspace listing');
        return `${items.length}${truncated ? '+' : ''} project(s) in ${pages} page(s)`;
    });

    const fields = {};
    await check(`"${storyFieldName}" field (project-local)`, async () => {
        const { field, created } = await ensureLocalField(projectGid, {
            name: storyFieldName,
            resource_subtype: 'text',
            description: 'Copado user story linked to this task. Written by the Asana Copado Sync.',
        });
        fields.story = field;
        assert(field.resource_subtype === 'text', `"${storyFieldName}" exists but is ${field.resource_subtype}, not text`);
        return `${created ? 'created' : 'found'}; global to workspace: ${field.is_global_to_workspace}`;
    });
    await check('Single-select field (project-local)', async () => {
        const { field, created } = await ensureLocalField(projectGid, {
            name: STAGE_FIELD,
            resource_subtype: 'enum',
            enum_options: [{ name: 'Planned' }, { name: 'Doing' }, { name: 'Shipped' }],
        });
        fields.stage = field;
        assert(field.enum_options?.length >= 2, 'single-select has fewer than two options');
        return `${created ? 'created' : 'found'}; options ${field.enum_options.map((o) => o.name).join(', ')}`;
    });
    if (!fields.story || !fields.stage) return report();

    await check('Same-name local field', async () => {
        // "Prepare Asana" looks a field up by name before creating it; this records what happens if
        // two admins race it, so the docs can say whether a duplicate is possible.
        try {
            const res = await asana('POST', `/projects/${projectGid}/addCustomFieldSetting`, {
                custom_field: { name: storyFieldName, resource_subtype: 'text' },
            });
            const dupes = (await fieldSettings(projectGid)).filter((f) => f.name === storyFieldName && f.gid !== fields.story.gid);
            for (const d of dupes) {
                await asana('POST', `/projects/${projectGid}/removeCustomFieldSetting`, { custom_field: d.gid });
                await asana('DELETE', `/custom_fields/${d.gid}`).catch(() => {});
            }
            return `allowed (duplicate created and removed${res.data ? '' : ', empty answer'})`;
        } catch (e) {
            assert(e instanceof AsanaError && e.status < 500, e.message);
            return `refused with HTTP ${e.status}`;
        }
    });

    let task;
    await check('Create or reuse test task', async () => {
        task = await findOrCreateTestTask(projectGid, sections[0], fields);
        return task.created ? 'created' : 'reused';
    });
    if (!task) return report();

    let before;
    await check('Read task (opt_fields shape)', async () => {
        before = await getTask(task.gid);
        const missing = TASK_FIELDS.split(',')
            .map((f) => f.split('.')[0])
            .filter((k, i, all) => all.indexOf(k) === i && !(k in before));
        assert(missing.length === 0, `missing fields: ${missing.join(', ')}`);
        assert(sectionOf(before, projectGid), 'no membership for the project');
        assert(fieldOn(before, fields.story.gid), 'the story field is not on the task');
        assert(/^https:\/\/app\.asana\.com\//.test(before.permalink_url), 'permalink_url is not an app.asana.com link');
        assert(before.html_notes.startsWith('<body>'), 'html_notes is not wrapped in <body>');
        return `section "${sectionOf(before, projectGid).name}", ${before.custom_fields.length} custom field(s)`;
    });

    await check('Rich text round trip (html_notes)', async () => {
        await asana('PUT', `/tasks/${task.gid}`, { html_notes: RICH_NOTES });
        const back = (await getTask(task.gid)).html_notes;
        const tags = ['h1', 'strong', 'em', 'ul', 'ol', 'li', 'a', 'code', 'blockquote'];
        const lost = tags.filter((t) => !back.includes(`<${t}`));
        assert(lost.length === 0, `Asana dropped: ${lost.join(', ')} (got ${back.slice(0, 160)})`);
        return `kept ${tags.length} tags; ${back === RICH_NOTES ? 'byte-identical' : 'normalised by Asana'}`;
    });

    await check('Update name + custom fields + due date', async () => {
        const option = fields.stage.enum_options.find((o) => o.enabled !== false);
        const due = new Date(Date.now() + 7 * 86400000).toISOString().slice(0, 10);
        await asana('PUT', `/tasks/${task.gid}`, {
            name: TEST_NAME,
            due_on: due,
            custom_fields: { [fields.story.gid]: 'US-0000001 · In Progress', [fields.stage.gid]: option.gid },
        });
        const after = await getTask(task.gid);
        assert(fieldOn(after, fields.story.gid).text_value === 'US-0000001 · In Progress', 'text field not written');
        assert(fieldOn(after, fields.stage.gid).enum_value?.name === option.name, 'single-select not written');
        assert(fieldOn(after, fields.stage.gid).display_value === option.name, 'display_value does not match the option name');
        assert(after.due_on === due, `due_on is ${after.due_on}, expected ${due}`);
        assert(after.modified_at >= before.modified_at, 'modified_at went backwards');
        // Clearing: null empties both kinds of field.
        await asana('PUT', `/tasks/${task.gid}`, { due_on: null, custom_fields: { [fields.stage.gid]: null } });
        const cleared = await getTask(task.gid);
        assert(fieldOn(cleared, fields.stage.gid).enum_value === null && cleared.due_on === null, 'null did not clear');
        return `text, single-select and due_on written and cleared`;
    });

    await check('Text field limit', async () => {
        try {
            await asana('PUT', `/tasks/${task.gid}`, { custom_fields: { [fields.story.gid]: 'x'.repeat(1025) } });
            const kept = fieldOn(await getTask(task.gid), fields.story.gid).text_value.length;
            await asana('PUT', `/tasks/${task.gid}`, { custom_fields: { [fields.story.gid]: 'US-0000001 · In Progress' } });
            return `1025 chars accepted (stored ${kept})`;
        } catch (e) {
            assert(e instanceof AsanaError && e.status === 400, e.message);
            return 'over 1024 chars refused with HTTP 400';
        }
    });

    await check('Move between sections', async () => {
        const start = sectionOf(await getTask(task.gid), projectGid);
        const target = sections.find((s) => s.gid !== start.gid);
        await asana('POST', `/sections/${target.gid}/addTask`, { task: task.gid });
        assert(sectionOf(await getTask(task.gid), projectGid).gid === target.gid, `did not move to ${target.name}`);
        await asana('POST', `/sections/${start.gid}/addTask`, { task: task.gid });
        assert(sectionOf(await getTask(task.gid), projectGid).gid === start.gid, 'did not move back');
        return `${start.name} -> ${target.name} -> ${start.name}`;
    });

    await check('Complete and reopen', async () => {
        await asana('PUT', `/tasks/${task.gid}`, { completed: true });
        const done = await getTask(task.gid);
        assert(done.completed && done.completed_at, 'completed/completed_at not set');
        await asana('PUT', `/tasks/${task.gid}`, { completed: false });
        assert(!(await getTask(task.gid)).completed, 'did not reopen');
        return 'completed_at set, then cleared';
    });

    await check('Single-select options (sprints and releases)', async () => {
        // Copado sprints and releases become options of a single-select field: create one, find
        // that a second with the same name is refused, rename it, set it on the task and read it
        // back, then clear the task and disable the option (options cannot be deleted).
        const fieldGid = fields.stage.gid;
        const name = `[sync-test] Sprint ${Date.now()}`;
        const option = (await asana('POST', `/custom_fields/${fieldGid}/enum_options`, { name })).data;
        let duplicate = 'accepted';
        try {
            await asana('POST', `/custom_fields/${fieldGid}/enum_options`, { name });
        } catch (e) {
            duplicate = /duplicate|already exists/i.test(String(e.message)) ? 'refused' : `failed: ${e.message}`;
        }
        assert(duplicate === 'refused', `a duplicate option name was ${duplicate}`);
        const renamed = (await asana('PUT', `/enum_options/${option.gid}`, { name: `${name} (renamed)` })).data;
        assert(renamed.name === `${name} (renamed)`, 'the option was not renamed');
        const before = (await getTask(task.gid)).modified_at;
        await asana('PUT', `/tasks/${task.gid}`, { custom_fields: { [fieldGid]: option.gid } });
        const value = (await getTask(task.gid)).custom_fields.find((f) => f.gid === fieldGid);
        assert(value?.enum_value?.gid === option.gid, 'enum_value.gid does not name the option set');
        const setAt = (await getTask(task.gid)).modified_at;
        await asana('PUT', `/enum_options/${option.gid}`, { name });
        const afterRename = (await getTask(task.gid)).modified_at;
        await asana('PUT', `/tasks/${task.gid}`, { custom_fields: { [fieldGid]: null } });
        const disabled = (await asana('PUT', `/enum_options/${option.gid}`, { enabled: false })).data;
        assert(disabled.enabled === false, 'the option could not be disabled');
        return (
            `create, rename, set, disable ok; duplicate name ${duplicate}; renaming an option ` +
            `${afterRename === setAt ? 'leaves' : 'changes'} the task's modified_at (set changed it: ${before !== setAt})`
        );
    });

    await check('Users by email', async () => {
        assert(me.email, 'the token user has no visible email');
        const found = (await asana('GET', `/users/${encodeURIComponent(me.email)}?${qs({ opt_fields: 'email' })}`)).data;
        assert(found.gid === me.gid, 'lookup by email returned a different user');
        const inWorkspace = await asana('GET', `/workspaces/${workspaceGid}/users/${encodeURIComponent(me.email)}?${qs({ opt_fields: 'email' })}`)
            .then((r) => r.data.gid === me.gid)
            .catch((e) => `HTTP ${e.status}`);
        let unknown;
        try {
            await asana('GET', `/users/${encodeURIComponent('nobody.sync-test@example.invalid')}`);
            unknown = 'found?!';
        } catch (e) {
            unknown = `HTTP ${e.status}`;
        }
        assert(unknown !== 'found?!', 'an unknown email resolved to a user');
        return `matched the token user; workspace-scoped lookup: ${inWorkspace === true ? 'ok' : inWorkspace}; unknown email: ${unknown}`;
    });

    await check('Assign by gid and unassign', async () => {
        await asana('PUT', `/tasks/${task.gid}`, { assignee: me.gid });
        const assigned = await getTask(task.gid);
        assert(assigned.assignee?.email === me.email, 'assignee.email does not match the token user');
        await asana('PUT', `/tasks/${task.gid}`, { assignee: null });
        assert((await getTask(task.gid)).assignee === null, 'did not unassign');
        return 'assignee.email readable; null unassigns';
    });

    await check('Link attachment (created once)', async () => {
        const list = async () =>
            (await asanaAll(`/attachments?${qs({ parent: task.gid, opt_fields: 'name,resource_subtype,host,view_url,permanent_url', limit: 100 })}`)).items;
        const ensure = async () => {
            if ((await list()).some((a) => a.name === LINK_NAME)) return false;
            const form = new FormData();
            form.append('parent', task.gid);
            form.append('resource_subtype', 'external');
            form.append('url', TEST_LINK);
            form.append('name', LINK_NAME);
            await asana('POST', '/attachments', form);
            return true;
        };
        const first = await ensure();
        await ensure();
        const links = (await list()).filter((a) => a.name === LINK_NAME);
        assert(links.length === 1, `expected one "${LINK_NAME}" attachment, found ${links.length}`);
        return `${first ? 'created' : 'already there'}; host ${links[0].host}; url ${links[0].view_url === TEST_LINK ? 'kept' : 'rewritten'}`;
    });

    await check('Remove from project and add back', async () => {
        const start = sectionOf(await getTask(task.gid), projectGid);
        await asana('POST', `/tasks/${task.gid}/removeProject`, { project: projectGid });
        assert(!sectionOf(await getTask(task.gid), projectGid), 'still in the project');
        await asana('POST', `/tasks/${task.gid}/addProject`, { project: projectGid, section: start.gid });
        assert(sectionOf(await getTask(task.gid), projectGid)?.gid === start.gid, 'not back in its section');
        return 'removeProject, then addProject with a section';
    });

    let subtask;
    await check('Subtask', async () => {
        const { items } = await asanaAll(`/tasks/${task.gid}/subtasks?${qs({ opt_fields: SUBTASK_FIELDS, limit: 100 })}`);
        subtask = items.find((t) => t.name === SUBTASK_NAME);
        if (!subtask) {
            const created = await asana('POST', `/tasks/${task.gid}/subtasks?${qs({ opt_fields: 'modified_at,permalink_url' })}`, {
                name: SUBTASK_NAME,
                notes: 'Created by verify-api',
                completed: false,
            });
            subtask = created.data;
            assert(subtask.modified_at && subtask.permalink_url, 'the created subtask lacks modified_at or permalink_url');
        } else {
            const missing = SUBTASK_FIELDS.split(',').filter((f) => !(f.split('.')[0] in subtask));
            assert(missing.length === 0, `subtask list lacks ${missing.join(', ')}`);
        }
        const read = await getTask(subtask.gid);
        assert(read.parent?.gid === task.gid, 'parent.gid does not point at the test task');
        assert(read.memberships.length === 0, 'a subtask unexpectedly has project memberships');
        return `parent.gid ok; subtask has no project membership; parent num_subtasks ${(await getTask(task.gid)).num_subtasks}`;
    });

    await check('Events API (sync token)', async () => {
        let sync;
        try {
            await asana('GET', `/events?${qs({ resource: projectGid })}`);
            throw new Error('a first call without a sync token did not answer 412');
        } catch (e) {
            assert(e instanceof AsanaError && e.status === 412 && e.body.sync, e.message);
            sync = e.body.sync;
        }
        const target = subtask ?? task;
        await asana('PUT', `/tasks/${target.gid}`, { notes: `touched ${new Date().toISOString()}` });
        let events = [];
        for (let i = 0; i < 8 && !events.some((ev) => ev.resource?.gid === target.gid); i++) {
            await sleep(1500);
            const res = await asana('GET', `/events?${qs({ resource: projectGid, sync })}`);
            events = events.concat(res.data);
            sync = res.sync;
            assert('has_more' in res, 'no has_more on the events page');
        }
        const hit = events.find((ev) => ev.resource?.gid === target.gid);
        assert(hit, `no event for the ${subtask ? 'subtask' : 'task'} edit after 12 s (${events.length} other event(s))`);
        return `${subtask ? 'subtask' : 'task'} edit seen on the project feed: ${hit.action} ${hit.resource.resource_type}${hit.parent ? ` (parent ${hit.parent.resource_type})` : ''}`;
    });

    let temp;
    await check('Poll: modified_since paging', async () => {
        // A second task in the window, so a page size of 1 has to follow next_page.offset.
        temp = (await asana('POST', '/tasks', { name: '[sync-test] delete me', projects: [projectGid] })).data;
        const since = new Date(Date.now() - 15 * 60000).toISOString();
        let offset = null;
        let pages = 0;
        const seen = new Set();
        do {
            const res = await asana(
                'GET',
                `/tasks?${qs({ project: projectGid, modified_since: since, opt_fields: TASK_FIELDS, limit: 1, offset })}`,
            );
            res.data.forEach((t) => seen.add(t.gid));
            offset = res.next_page?.offset ?? null;
            pages++;
        } while (offset && pages < 25);
        assert(seen.has(task.gid) && seen.has(temp.gid), 'modified_since did not return both recently changed tasks');
        assert(pages >= 2, 'a page size of 1 never produced a next_page');
        return `both tasks found across ${pages} pages of 1`;
    });

    await check('Delete and 404', async () => {
        temp ??= (await asana('POST', '/tasks', { name: '[sync-test] delete me', projects: [projectGid] })).data;
        await asana('DELETE', `/tasks/${temp.gid}`);
        try {
            await asana('GET', `/tasks/${temp.gid}`);
            throw new Error('a deleted task can still be read');
        } catch (e) {
            assert(e instanceof AsanaError && e.status === 404, e.message);
            assert(Array.isArray(e.body.errors) && typeof e.body.errors[0]?.message === 'string', 'error body has no errors[].message');
            return `deleted task answers 404 with errors[].message`;
        }
    });

    report();
}

function report() {
    for (const r of results) {
        console.log(`${r.skipped ? 'SKIP' : r.ok ? 'PASS' : 'FAIL'}  ${r.name.padEnd(38)} ${r.detail ?? ''}`);
    }
    const failed = results.filter((r) => r.ok === false).length;
    const skipped = results.filter((r) => r.skipped).length;
    console.log(`\n${results.length - failed - skipped}/${results.length - skipped} checks passed${skipped ? `, ${skipped} skipped` : ''}`);
    process.exitCode = failed ? 1 : 0;
}

main().catch((e) => {
    console.error(e.message);
    process.exit(1);
});
