import { createElement } from 'lwc';
import AsanaGetStarted, { parseTime, reduceError } from 'c/asanaGetStarted';
import getStatus from '@salesforce/apex/AsanaSetupController.getStatus';
import grantAdminAccessToMe from '@salesforce/apex/AsanaSetupController.grantAdminAccessToMe';
import saveToken from '@salesforce/apex/AsanaSetupController.saveToken';
import connect from '@salesforce/apex/AsanaSetupController.connect';
import getWorkspaces from '@salesforce/apex/AsanaSetupController.getWorkspaces';
import setWorkspace from '@salesforce/apex/AsanaSetupController.setWorkspace';
import setIntakeProject from '@salesforce/apex/AsanaSetupController.setIntakeProject';
import searchUsers from '@salesforce/apex/AsanaSetupController.searchUsers';
import grantUserAccess from '@salesforce/apex/AsanaSetupController.grantUserAccess';
import setSyncEnabled from '@salesforce/apex/AsanaSetupController.setSyncEnabled';
import setSubtaskSync from '@salesforce/apex/AsanaSetupController.setSubtaskSync';
import setPolling from '@salesforce/apex/AsanaSetupController.setPolling';
import setNightlyCheck from '@salesforce/apex/AsanaSetupController.setNightlyCheck';
import runPollNow from '@salesforce/apex/AsanaSetupController.runPollNow';
import runNightlyCheckNow from '@salesforce/apex/AsanaSetupController.runNightlyCheckNow';
import getSites from '@salesforce/apex/AsanaSetupController.getSites';
import enableInstantSync from '@salesforce/apex/AsanaSetupController.enableInstantSync';
import disableInstantSync from '@salesforce/apex/AsanaSetupController.disableInstantSync';
import getAsanaProjects from '@salesforce/apex/AsanaMappingController.getAsanaProjects';

jest.mock('@salesforce/apex/AsanaSetupController.getStatus', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.grantAdminAccessToMe', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.saveToken', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.connect', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.getWorkspaces', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.setWorkspace', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.setIntakeProject', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.searchUsers', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.grantUserAccess', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.setSyncEnabled', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.setSubtaskSync', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.setPolling', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.setNightlyCheck', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.runPollNow', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.runNightlyCheckNow', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.getSites', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaSetupController.enableInstantSync', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaSetupController.disableInstantSync', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaMappingController.getAsanaProjects', () => ({ default: jest.fn() }), {
    virtual: true,
});

const STEP_KEYS = [
    'admin',
    'connect',
    'workspace',
    'projects',
    'fields',
    'polling',
    'nightly',
    'syncOn',
    'access',
    'intake',
    'instant',
];
const OPTIONAL = ['access', 'intake', 'instant'];

/** A status with every step not done, like a fresh install. */
function status(overrides = {}, doneKeys = []) {
    return {
        canEdit: true,
        hasAdminAccess: doneKeys.includes('admin'),
        connectedAs: null,
        workspaceGid: null,
        workspaceName: null,
        intakeProjectGid: null,
        intakeProjectName: null,
        syncEnabled: false,
        lastPoll: null,
        pollingIntervalMinutes: null,
        pollingIntervals: [5, 10, 15, 20, 30, 60],
        nightlyCheckTime: null,
        projectCount: 0,
        fieldMappingCount: 0,
        usersWithAccess: 0,
        outboxPending: 0,
        outboxFailed: 0,
        problems: ['Sync is off.'],
        recentLogs: [],
        steps: STEP_KEYS.map((key) => ({
            key,
            label: 'Step ' + key,
            done: doneKeys.includes(key),
            detail: 'Do ' + key,
            optional: OPTIONAL.includes(key),
        })),
        ...overrides,
    };
}

async function settle() {
    for (let i = 0; i < 12; i++) {
        // eslint-disable-next-line no-await-in-loop
        await Promise.resolve();
    }
}

async function render() {
    const element = createElement('c-asana-get-started', { is: AsanaGetStarted });
    document.body.appendChild(element);
    await settle();
    return element;
}

const $ = (el, selector) => el.shadowRoot.querySelector(selector);
const $$ = (el, selector) => Array.from(el.shadowRoot.querySelectorAll(selector));

async function click(el, selector) {
    $(el, selector).dispatchEvent(new CustomEvent('click'));
    await settle();
}

/** Opens a setup stage on the path, the way an admin clicks it. */
async function openStage(el, key) {
    await click(el, `.acs-stage[data-key="${key}"]`);
}

const tileText = (el, key) => $(el, `.acs-tile[data-key="${key}"] .acs-tile-text`).textContent;

async function change(el, selector, detail, target = {}) {
    const node = $(el, selector);
    Object.assign(node, target);
    node.dispatchEvent(new CustomEvent('change', { detail }));
    await settle();
}

describe('c-asana-get-started', () => {
    let toasts;

    beforeEach(() => {
        toasts = [];
        getStatus.mockResolvedValue(status());
    });

    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    function listen(el) {
        el.addEventListener('lightning__showtoast', (event) => toasts.push(event.detail));
    }

    it('lists every step in order across the five stages, with the required ones counted', async () => {
        const el = await render();

        expect($$(el, '.acs-stage').map((s) => s.dataset.key)).toEqual([
            'connect',
            'map',
            'schedule',
            'golive',
            'extras',
        ]);
        expect($(el, '.acs-stage-current').dataset.key).toBe('connect');
        expect($(el, '.acs-stage-heading').textContent).toContain('Stage 1 of 5 · Connect');
        const seen = [];
        let optional = 0;
        for (const key of ['connect', 'map', 'schedule', 'golive', 'extras']) {
            // eslint-disable-next-line no-await-in-loop
            await openStage(el, key);
            seen.push(...$$(el, '.checklist .step').map((s) => s.dataset.key));
            optional += $$(el, '.optional-badge').length;
        }
        expect(seen).toEqual(STEP_KEYS);
        expect(optional).toBe(3);
        expect($(el, '.progress-badge').label).toBe('0 of 8 steps done');
    });

    it('is complete without the optional steps and starts collapsed', async () => {
        getStatus.mockResolvedValue(
            status({ syncEnabled: true, connectedAs: 'Sync Bot', problems: [] }, STEP_KEYS.slice(0, 8)),
        );

        const el = await render();

        // the folded strip says "Setup complete" once, and the badge only adds what was skipped
        expect($(el, '.acs-setup-summary').textContent.match(/Setup complete/g).length).toBe(1);
        expect($(el, '.skipped-badge').label).toBe('3 optional not set up');
        expect($(el, '.checklist')).toBeNull();
        expect($(el, '.acs-setup-summary')).not.toBeNull();
        expect(tileText(el, 'sync')).toBe('On');
        expect($(el, '.connected-as').textContent).toContain('Connected as Sync Bot');
    });

    it('shows why it could not load', async () => {
        getStatus.mockRejectedValue({ body: { message: 'No access' } });

        const el = await render();

        expect($(el, '.load-error').textContent).toContain('No access');
    });

    it('is read-only without Customize Application', async () => {
        getStatus.mockResolvedValue(status({ canEdit: false }));

        const el = await render();

        expect($(el, '.read-only')).not.toBeNull();
        expect($(el, '.grant-admin-button').disabled).toBe(true);
    });

    it('gives the admin Asana Sync Admin', async () => {
        grantAdminAccessToMe.mockResolvedValue(status({}, ['admin']));
        const el = await render();
        listen(el);

        await click(el, '.grant-admin-button');

        expect(grantAdminAccessToMe).toHaveBeenCalled();
        expect($(el, '.grant-admin-button')).toBeNull();
        expect(toasts[0].variant).toBe('success');
    });

    it('saves the token, connects and clears the field', async () => {
        saveToken.mockResolvedValue();
        connect.mockResolvedValue({ name: 'Sync Bot', workspaces: [{ value: '1', label: 'Acme' }] });
        const el = await render();
        listen(el);
        expect($(el, '.save-token-button').disabled).toBe(true);

        const input = $(el, '.token-input');
        input.value = '  2/123/abc  ';
        input.dispatchEvent(new CustomEvent('change'));
        await settle();
        expect($(el, '.save-token-button').disabled).toBe(false);
        await click(el, '.save-token-button');

        expect(saveToken).toHaveBeenCalledWith({ token: '2/123/abc' });
        expect(connect).toHaveBeenCalled();
        expect(toasts[0].message).toBe('Connected to Asana as Sync Bot.');
        expect($(el, '.token-input').value).toBe('');
    });

    it('turns an Apex error into an error toast', async () => {
        saveToken.mockRejectedValue({ body: { message: 'Bad token' } });
        const el = await render();
        listen(el);
        const input = $(el, '.token-input');
        input.value = 'x';
        input.dispatchEvent(new CustomEvent('change'));
        await settle();

        await click(el, '.save-token-button');

        expect(toasts[0]).toMatchObject({ variant: 'error', message: 'Bad token' });
    });

    it('lets the admin pick a workspace', async () => {
        getWorkspaces.mockResolvedValue([
            { value: '1', label: 'Acme' },
            { value: '2', label: 'Other' },
        ]);
        setWorkspace.mockResolvedValue(status({ workspaceGid: '2', workspaceName: 'Other' }, ['workspace']));
        const el = await render();

        await click(el, '.load-workspaces-button');
        const picker = $(el, '.workspace-picker lightning-combobox');
        expect(picker.options.length).toBe(2);
        await change(el, '.workspace-picker lightning-combobox', { value: '2' });

        expect(setWorkspace).toHaveBeenCalledWith({ workspaceGid: '2', workspaceName: 'Other' });
        expect($(el, '.connected-as').textContent).toContain('Other');
    });

    it('schedules polling and turns it off', async () => {
        setPolling.mockImplementation(({ intervalMinutes }) =>
            Promise.resolve(status({ pollingIntervalMinutes: intervalMinutes })),
        );
        const el = await render();
        listen(el);
        await openStage(el, 'schedule');

        await change(el, '.polling-picker lightning-combobox', { value: '15' });
        expect(setPolling).toHaveBeenLastCalledWith({ intervalMinutes: 15 });
        expect(toasts.pop().message).toBe('Polling Asana every 15 minutes.');
        expect($(el, '.acs-tile[data-key="poll"] .acs-tile-hint').textContent).toContain('every 15 minutes');

        await change(el, '.polling-picker lightning-combobox', { value: 'off' });
        expect(setPolling).toHaveBeenLastCalledWith({ intervalMinutes: null });
    });

    it('schedules the nightly check at the chosen time', async () => {
        setNightlyCheck.mockImplementation(({ hour, minute }) =>
            Promise.resolve(
                status({
                    nightlyCheckTime:
                        hour === null ? null : String(hour).padStart(2, '0') + ':' + String(minute).padStart(2, '0'),
                }),
            ),
        );
        const el = await render();
        listen(el);
        await openStage(el, 'schedule');

        await change(el, '.nightly-time', { value: '03:05:00.000' });
        await click(el, '.nightly-save');
        expect(setNightlyCheck).toHaveBeenCalledWith({ hour: 3, minute: 5 });
        expect(toasts.pop().message).toBe('Nightly check scheduled for 03:05.');

        await click(el, '.nightly-off');
        expect(setNightlyCheck).toHaveBeenLastCalledWith({ hour: null, minute: null });
    });

    it('switches the sync on and runs it', async () => {
        setSyncEnabled.mockImplementation(({ enabled }) => Promise.resolve(status({ syncEnabled: enabled })));
        runPollNow.mockResolvedValue('job-1');
        runNightlyCheckNow.mockResolvedValue('job-2');
        const el = await render();
        expect($(el, '.run-poll-button').disabled).toBe(true);
        await openStage(el, 'golive');

        await change(el, '.sync-toggle', {}, { checked: true });
        expect(setSyncEnabled).toHaveBeenCalledWith({ enabled: true });
        expect($(el, '.run-poll-button').disabled).toBe(false);

        await click(el, '.run-poll-button');
        await click(el, '.run-nightly-button');
        expect(runPollNow).toHaveBeenCalled();
        expect(runNightlyCheckNow).toHaveBeenCalled();
    });

    it('switches subtask sync on', async () => {
        setSubtaskSync.mockImplementation(({ enabled }) => Promise.resolve(status({ subtasksEnabled: enabled })));
        const el = await render();
        listen(el);
        await openStage(el, 'golive');
        expect($(el, '.subtask-toggle').checked).toBe(false);

        await change(el, '.subtask-toggle', {}, { checked: true });
        expect(setSubtaskSync).toHaveBeenCalledWith({ enabled: true });
        expect($(el, '.subtask-toggle').checked).toBe(true);
        expect(toasts.pop().message).toBe('Subtasks now sync with Copado tasks.');
    });

    it('finds users and gives the selected ones Asana User', async () => {
        searchUsers.mockResolvedValue([
            { id: '005A', name: 'Ada', email: 'ada@example.com', hasAccess: false },
            { id: '005B', name: 'Bo', email: 'bo@example.com', hasAccess: true },
        ]);
        grantUserAccess.mockResolvedValue(1);
        const el = await render();
        listen(el);
        await openStage(el, 'golive');

        const search = $(el, '.user-search');
        search.value = 'a';
        search.dispatchEvent(new CustomEvent('change'));
        await click(el, '.user-search-button');

        const boxes = $$(el, '.user-row lightning-input');
        expect(boxes.length).toBe(2);
        expect(boxes[1].disabled).toBe(true);
        expect($(el, '.grant-users-button').disabled).toBe(true);

        boxes[0].checked = true;
        boxes[0].dispatchEvent(new CustomEvent('change'));
        await settle();
        expect($(el, '.grant-users-button').label).toBe('Give Asana User to 1 user');
        await click(el, '.grant-users-button');

        expect(grantUserAccess).toHaveBeenCalledWith({ userIds: ['005A'] });
        expect(searchUsers).toHaveBeenCalledWith({ term: 'a' });
        expect(toasts.pop().message).toBe('Asana User given to 1 user.');
    });

    it('says when no users match', async () => {
        searchUsers.mockResolvedValue([]);
        const el = await render();
        await openStage(el, 'golive');

        await click(el, '.user-search-button');

        expect($(el, '.no-users')).not.toBeNull();
    });

    it('sets and clears the intake project', async () => {
        getAsanaProjects.mockResolvedValue([{ value: '11', label: 'Copado Intake' }]);
        setIntakeProject.mockResolvedValue(status({ intakeProjectGid: '11', intakeProjectName: 'Copado Intake' }));
        const el = await render();
        await openStage(el, 'extras');

        await click(el, '.load-intake-button');
        const picker = $(el, '.intake-picker lightning-combobox');
        expect(picker.options.map((o) => o.label)).toEqual(['None', 'Copado Intake']);
        await change(el, '.intake-picker lightning-combobox', { value: '11' });
        expect(setIntakeProject).toHaveBeenCalledWith({ projectGid: '11', projectName: 'Copado Intake' });

        await change(el, '.intake-picker lightning-combobox', { value: '' });
        expect(setIntakeProject).toHaveBeenLastCalledWith({ projectGid: null, projectName: null });
    });

    it('turns instant sync on with a Site and off again', async () => {
        getSites.mockResolvedValue([{ value: 'Asana_Webhooks', label: 'Asana Webhooks (https://example.site.com)' }]);
        const on = status({
            syncEnabled: true,
            instantSyncSite: 'Asana_Webhooks',
            instantSyncUrl: 'https://example.site.com',
            webhooksActive: 1,
            webhooksTotal: 2,
            webhookIssues: ['Project 22: Registering'],
            lastRing: '12/18/2026 10:00 AM',
        });
        enableInstantSync.mockResolvedValue(on);
        disableInstantSync.mockResolvedValue(status({ syncEnabled: true }));
        const el = await render();
        listen(el);
        await openStage(el, 'extras');

        await click(el, '.load-sites-button');
        expect($(el, '.site-picker').value).toBe('Asana_Webhooks');
        await click(el, '.instant-on');
        expect(enableInstantSync).toHaveBeenCalledWith({ siteName: 'Asana_Webhooks' });
        expect($(el, '.instant-summary').textContent).toContain('1 of 2 project webhooks working');
        expect($(el, '.instant-summary').textContent).toContain('12/18/2026 10:00 AM');
        expect($$(el, '.webhook-issues li').map((li) => li.textContent)).toEqual(['Project 22: Registering']);

        getStatus.mockResolvedValue(on);
        await click(el, '.instant-refresh');
        expect(getStatus).toHaveBeenCalledTimes(2);

        await click(el, '.instant-off');
        expect(disableInstantSync).toHaveBeenCalled();
        expect($(el, '.load-sites-button')).toBeNull();
        expect($(el, '.site-picker')).not.toBeNull();
        expect(toasts.map((t) => t.variant)).toEqual(['success', 'success']);
    });

    it('says when there is no Site to use', async () => {
        getSites.mockResolvedValue([]);
        const el = await render();
        await openStage(el, 'extras');

        await click(el, '.load-sites-button');
        expect($(el, '.no-sites').textContent).toContain('Setup → Sites');
        expect($(el, '.site-picker')).toBeNull();
    });

    it('shows problems and recent activity on request', async () => {
        getStatus.mockResolvedValue(
            status({
                problems: ['One', 'Two'],
                recentLogs: [
                    {
                        id: 'a1',
                        happenedAt: 'now',
                        direction: 'Poll',
                        status: 'Error',
                        message: 'Boom',
                        storyId: 'a0X1',
                        storyName: 'US-1',
                    },
                ],
            }),
        );
        const el = await render();

        expect($(el, '.problems-toggle').label).toBe('2 things to check');
        await click(el, '.problems-toggle');
        expect($$(el, '.problem').length).toBe(2);

        await click(el, '.logs-toggle');
        const row = $(el, '.log-row');
        expect(row.textContent).toContain('Boom');
        expect(row.querySelector('a').getAttribute('href')).toBe('/a0X1');
    });

    it('can be refreshed by the tab', async () => {
        const el = await render();
        getStatus.mockResolvedValue(status({ syncEnabled: true }));

        await el.refresh();
        await settle();

        expect(tileText(el, 'sync')).toBe('On');
    });

    it('shows the four health tiles, with icons and words, not color alone', async () => {
        getStatus.mockResolvedValue(
            status(
                {
                    syncEnabled: true,
                    connectedAs: 'Sync Bot',
                    lastPoll: '2 minutes ago',
                    pollingIntervalMinutes: 5,
                    nightlyCheckTime: '02:25',
                    outboxFailed: 2,
                    outboxPending: 1,
                    problems: [],
                },
                STEP_KEYS.slice(0, 8),
            ),
        );
        const el = await render();

        expect($$(el, '.acs-tile').map((t) => t.dataset.key)).toEqual(['sync', 'poll', 'outbox', 'instant']);
        expect(tileText(el, 'poll')).toBe('2 minutes ago');
        expect($(el, '.acs-tile[data-key="poll"] .acs-tile-hint').textContent).toContain(
            'every 5 minutes · nightly 02:25',
        );
        expect(tileText(el, 'outbox')).toBe('2 failed');
        expect($(el, '.acs-tile[data-key="outbox"]').className).toContain('acs-tile-warn');
        expect($(el, '.acs-tile[data-key="outbox"] lightning-icon').alternativeText).toBe('Needs attention');
        expect(tileText(el, 'instant')).toBe('Not set up');
        expect($(el, '.acs-tile[data-key="instant"]').className).toContain('acs-tile-optional');
    });

    it('acts from the tiles: pause the sync, review the outbox, set up instant sync', async () => {
        getStatus.mockResolvedValue(
            status(
                {
                    syncEnabled: true,
                    outboxFailed: 1,
                    problems: ['1 change failed'],
                    recentLogs: [{ id: 'a1', happenedAt: 'now', direction: 'Push', status: 'Error', message: 'x' }],
                },
                STEP_KEYS.slice(0, 8),
            ),
        );
        setSyncEnabled.mockImplementation(({ enabled }) =>
            Promise.resolve(status({ syncEnabled: enabled }, STEP_KEYS.slice(0, 8))),
        );
        const el = await render();

        await click(el, '.acs-tile[data-key="outbox"] .acs-tile-action');
        expect($$(el, '.problem').length).toBe(1);
        expect($(el, '.log-row')).not.toBeNull();

        await click(el, '.acs-tile[data-key="instant"] .acs-tile-action');
        expect($(el, '.acs-stage-current').dataset.key).toBe('extras');
        expect($(el, '.load-sites-button')).not.toBeNull();

        await click(el, '.acs-tile[data-key="sync"] .acs-tile-action');
        expect(setSyncEnabled).toHaveBeenCalledWith({ enabled: false });
        expect(tileText(el, 'sync')).toBe('Off');
    });

    it('lets read-only users review the outbox but not pause the sync', async () => {
        getStatus.mockResolvedValue(status({ canEdit: false, syncEnabled: true, outboxFailed: 1 }));
        const el = await render();

        expect($(el, '.acs-tile[data-key="outbox"] .acs-tile-action').disabled).toBe(false);
        expect($(el, '.acs-tile[data-key="sync"] .acs-tile-action').disabled).toBe(true);
    });

    it('walks the path: next stage, coming up, and the stage with work left', async () => {
        getStatus.mockResolvedValue(status({}, ['admin', 'connect', 'workspace']));
        const el = await render();

        expect($(el, '.acs-stage-current').dataset.key).toBe('map');
        expect($(el, '.acs-stage[data-key="connect"]').className).toContain('acs-stage-done');
        expect($(el, '.acs-stage[data-key="extras"]').className).toContain('acs-stage-optional');
        expect($(el, '.acs-stage-current').getAttribute('aria-current')).toBe('step');
        expect($$(el, '.acs-coming-up-item').length).toBe(3);
        expect($(el, '.next-stage-button').label).toBe('Next: Schedule');

        await click(el, '.next-stage-button');
        expect($(el, '.acs-stage-current').dataset.key).toBe('schedule');
        expect($$(el, '.checklist .step').map((s) => s.dataset.key)).toEqual(['polling', 'nightly']);

        await openStage(el, 'extras');
        expect($(el, '.next-stage-button')).toBeNull();
        expect($(el, '.acs-coming-up')).toBeNull();
    });

    it('sends the admin to the mappings from the Map stage', async () => {
        getStatus.mockResolvedValue(status({}, ['admin', 'connect', 'workspace']));
        const el = await render();
        const handler = jest.fn();
        el.addEventListener('showmappings', handler);

        expect($$(el, '.show-mappings').length).toBe(2);
        await click(el, '.show-mappings');

        expect(handler).toHaveBeenCalled();
    });

    it('opens setup from the folded strip and folds it again', async () => {
        getStatus.mockResolvedValue(status({ syncEnabled: true, problems: [] }, STEP_KEYS.slice(0, 8)));
        const el = await render();

        const chips = $$(el, '.acs-summary-stage').map((c) => c.textContent.trim());
        expect(chips).toEqual(['Connect', 'Map', 'Schedule', 'Go live', 'Extras 0 of 2']);

        await click(el, '.expand-button');
        expect($(el, '.acs-setup')).not.toBeNull();
        expect($(el, '.acs-stage-current').dataset.key).toBe('extras');

        await click(el, '.close-setup');
        expect($(el, '.acs-setup-summary')).not.toBeNull();

        await click(el, '.acs-summary-stage[data-key="schedule"]');
        expect($(el, '.acs-stage-current').dataset.key).toBe('schedule');
    });
});

describe('helpers', () => {
    it('parses times', () => {
        expect(parseTime('02:25:00.000')).toEqual({ hour: 2, minute: 25 });
        expect(parseTime('24:00')).toBeNull();
        expect(parseTime(undefined)).toBeNull();
    });

    it('reduces errors', () => {
        expect(reduceError()).toBe('Unknown error');
        expect(reduceError({ body: [{ message: 'a' }, { message: 'b' }] })).toBe('a, b');
        expect(reduceError(new Error('plain'))).toBe('plain');
    });
});
