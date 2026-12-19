import { createElement } from 'lwc';
import AsanaMappingConsole, {
    buildRows,
    toPayload,
    statusValues,
    FROM_FIELD,
    FROM_SECTION,
} from 'c/asanaMappingConsole';
import getState from '@salesforce/apex/AsanaMappingController.getState';
import getAsanaProjects from '@salesforce/apex/AsanaMappingController.getAsanaProjects';
import getProjectDetails from '@salesforce/apex/AsanaMappingController.getProjectDetails';
import save from '@salesforce/apex/AsanaMappingController.save';
import getSaveStatus from '@salesforce/apex/AsanaMappingController.getSaveStatus';

jest.mock('@salesforce/apex/AsanaMappingController.getState', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaMappingController.getAsanaProjects', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaMappingController.getProjectDetails', () => ({ default: jest.fn() }), {
    virtual: true,
});
jest.mock('@salesforce/apex/AsanaMappingController.save', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaMappingController.getSaveStatus', () => ({ default: jest.fn() }), {
    virtual: true,
});

const STATUSES = ['Backlog', 'In Progress', 'Completed', 'Cancelled'];
const CATALOG = [
    { key: 'name', label: 'Task name', help: 'Title', outbound: true },
    { key: 'status', label: 'Status', help: 'Section', outbound: true },
    { key: 'created_at', label: 'Created at', help: 'When', outbound: false },
    { key: 'custom_field', label: 'Custom field', help: 'Any', outbound: true },
];
const COMPATIBLE = {
    name: [{ value: 'copado__User_Story_Title__c', label: 'Title' }],
    status: [{ value: 'copado__Status__c', label: 'Status' }],
    created_at: [{ value: 'CreatedDate__c', label: 'Created' }],
    'custom_field:number': [{ value: 'copado__Priority__c', label: 'Priority' }],
    'custom_field:enum': [{ value: 'Theme__c', label: 'Theme' }],
};

function state(overrides = {}) {
    return {
        canEdit: true,
        workspaceGid: '9001',
        projects: [],
        fields: [{ asanaField: 'name', copadoField: 'copado__User_Story_Title__c', direction: 'Bidirectional' }],
        fieldsSuggested: true,
        catalog: CATALOG,
        compatibleFields: COMPATIBLE,
        copadoProjects: ['Acme Web', 'Apollo'],
        copadoStatuses: STATUSES,
        ...overrides,
    };
}

function details() {
    return {
        sections: [
            { value: 's1', label: 'To do', suggestedStatus: 'Backlog', suggestCompletes: false },
            { value: 's2', label: 'Doing', suggestedStatus: 'In Progress', suggestCompletes: false },
            { value: 's3', label: 'Done', suggestedStatus: 'Completed', suggestCompletes: true },
        ],
        customFields: [
            {
                gid: 'cf1',
                name: 'Stage',
                type: 'enum',
                options: [{ value: 'o1', label: 'Shipped', suggestedStatus: 'Completed', suggestCompletes: true }],
            },
            { gid: 'cf2', name: 'Rank', type: 'number', options: [] },
        ],
        storyFieldGid: null,
    };
}

const SAVED_PROJECT = {
    projectGid: '1001',
    projectName: 'Apollo',
    copadoProjectName: 'Acme Web',
    statusSource: 'Section',
    statusFieldGid: null,
    storyFieldGid: '3001',
    statuses: [
        {
            valueGid: 's1',
            valueName: 'To do',
            copadoStatus: 'Backlog',
            completesTask: false,
            outboundOnly: false,
            outboundTarget: true,
        },
        {
            valueGid: 's2',
            valueName: 'Doing',
            copadoStatus: 'In Progress',
            completesTask: false,
            outboundOnly: false,
            outboundTarget: true,
        },
        {
            valueGid: 's2',
            valueName: 'Doing',
            copadoStatus: 'Cancelled',
            completesTask: false,
            outboundOnly: true,
            outboundTarget: true,
        },
    ],
};

async function settle() {
    for (let i = 0; i < 15; i++) {
        // eslint-disable-next-line no-await-in-loop
        await Promise.resolve();
    }
}

async function render() {
    const element = createElement('c-asana-mapping-console', { is: AsanaMappingConsole });
    document.body.appendChild(element);
    await settle();
    return element;
}

const $ = (el, selector) => el.shadowRoot.querySelector(selector);
const $$ = (el, selector) => Array.from(el.shadowRoot.querySelectorAll(selector));

async function click(el, selector, index = 0) {
    $$(el, selector)[index].dispatchEvent(new CustomEvent('click'));
    await settle();
}

async function choose(node, value, extra = {}) {
    Object.assign(node, extra);
    node.dispatchEvent(new CustomEvent('change', { detail: { value } }));
    await settle();
}

describe('c-asana-mapping-console', () => {
    let toasts;

    beforeEach(() => {
        jest.useRealTimers();
        toasts = [];
        getState.mockResolvedValue(state());
        getProjectDetails.mockResolvedValue(details());
        getAsanaProjects.mockResolvedValue([
            { value: '1001', label: 'Apollo' },
            { value: '1002', label: 'Zebra' },
        ]);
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

    it('shows suggested fields as unsaved changes', async () => {
        const el = await render();

        expect($(el, '.suggested')).not.toBeNull();
        expect($$(el, '.field-row').length).toBe(1);
        expect($(el, '.save-button').disabled).toBe(false);
    });

    it('asks for the workspace first', async () => {
        getState.mockResolvedValue(state({ workspaceGid: null }));

        const el = await render();

        expect($(el, '.no-workspace')).not.toBeNull();
        expect($(el, '.save-button').disabled).toBe(true);
        expect($(el, '.add-project').disabled).toBe(true);
    });

    it('reads saved projects with their sections and extra statuses', async () => {
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT], fieldsSuggested: false }));

        const el = await render();

        expect(getProjectDetails).toHaveBeenCalledWith({ projectGid: '1001' });
        expect($(el, '.project-name').textContent).toBe('Apollo');
        const statuses = $$(el, '.row-status').map((c) => c.value);
        expect(statuses).toEqual(['Backlog', 'In Progress', '']); // Done was left unmapped
        const extras = $$(el, '.extra-target');
        expect(extras.map((c) => c.dataset.status)).toEqual(['Completed', 'Cancelled']);
        expect(extras[1].value).toBe('s2');
        expect($(el, '.story-field').textContent).toContain('is on this project');
        expect($(el, '.save-button').disabled).toBe(true, 'nothing changed');
    });

    it('adds a project with suggested statuses and a matching Copado project', async () => {
        const el = await render();

        await click(el, '.add-project');
        const picker = $(el, '.asana-project-picker');
        expect(picker.options.map((o) => o.label)).toEqual(['Apollo', 'Zebra']);
        await choose(picker, '1001');

        expect($(el, '.copado-project-picker').value).toBe('Apollo');
        expect($$(el, '.row-status').map((c) => c.value)).toEqual(['Backlog', 'In Progress', 'Completed']);
        expect($$(el, '.row-completes').map((c) => c.checked)).toEqual([false, false, true]);
        expect($(el, '.story-field').textContent).toContain('Saving adds');
    });

    it('takes statuses from a single-select field', async () => {
        const el = await render();
        await click(el, '.add-project');
        await choose($(el, '.asana-project-picker'), '1001');

        await choose($(el, '.source-picker'), FROM_FIELD);
        expect($(el, '.status-field-picker').options).toEqual([{ value: 'cf1', label: 'Stage' }]);
        await choose($(el, '.status-field-picker'), 'cf1');

        expect($$(el, '.row-status').map((c) => c.value)).toEqual(['Completed']);
    });

    it('edits rows and saves the payload, then waits for the deployment', async () => {
        save.mockResolvedValue({ jobId: '0Af1', errors: [], prepared: ['Apollo'] });
        getSaveStatus.mockResolvedValue({ done: true, success: true, message: 'ok' });
        jest.useFakeTimers();
        const el = await render();
        listen(el);
        const saved = jest.fn();
        el.addEventListener('saved', saved);
        await click(el, '.add-project');
        await choose($(el, '.asana-project-picker'), '1001');

        await choose($$(el, '.row-status')[0], 'Cancelled');
        const completes = $$(el, '.row-completes')[2];
        completes.checked = false;
        completes.dispatchEvent(new CustomEvent('change'));
        await settle();
        await choose(
            $$(el, '.extra-target').find((c) => c.dataset.status === 'Backlog'),
            's1',
        );

        $(el, '.save-button').dispatchEvent(new CustomEvent('click'));
        await settle();
        jest.advanceTimersByTime(2000);
        await settle();

        const payload = JSON.parse(save.mock.calls[0][0].payloadJson);
        expect(payload.projects[0]).toMatchObject({
            projectGid: '1001',
            projectName: 'Apollo',
            copadoProjectName: 'Apollo',
            statusSource: FROM_SECTION,
            storyFieldGid: null,
        });
        expect(payload.projects[0].sections.map((s) => [s.copadoStatus, s.completesTask])).toEqual([
            ['Cancelled', false],
            ['In Progress', false],
            ['Completed', false],
        ]);
        expect(payload.projects[0].extras).toEqual([{ copadoStatus: 'Backlog', valueGid: 's1', valueName: 'To do' }]);
        expect(payload.fields).toHaveLength(1);
        expect(getSaveStatus).toHaveBeenCalledWith({ jobId: '0Af1' });
        expect(toasts.map((t) => t.message)).toEqual(['Added the "Copado Story" field to Apollo.', 'Mappings saved.']);
        expect(saved).toHaveBeenCalled();
    });

    it('lists what the server refused', async () => {
        save.mockResolvedValue({ jobId: null, errors: ['Bad one', 'Bad two'], prepared: [] });
        const el = await render();

        await click(el, '.save-button');

        expect($$(el, '.save-error').map((e) => e.textContent)).toEqual(['Bad one', 'Bad two']);
        expect(getSaveStatus).not.toHaveBeenCalled();
    });

    it('reports a failed deployment', async () => {
        save.mockResolvedValue({ jobId: '0Af1', errors: [], prepared: [] });
        getSaveStatus.mockResolvedValue({ done: true, success: false, message: 'Field X: bad' });
        jest.useFakeTimers();
        const el = await render();

        $(el, '.save-button').dispatchEvent(new CustomEvent('click'));
        await settle();
        jest.advanceTimersByTime(2000);
        await settle();

        expect($(el, '.save-error').textContent).toBe('Field X: bad');
    });

    it('maps a custom field to a compatible Copado field', async () => {
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT] }));
        const el = await render();

        await click(el, '.add-field');
        const rows = $$(el, '.field-row');
        expect(rows.length).toBe(2);
        const custom = rows[1].querySelector('.field-custom');
        expect(custom.options.map((o) => o.label)).toEqual(['Rank (number)', 'Stage (enum)']);
        await choose(custom, 'cf2');

        const copado = $$(el, '.field-row')[1].querySelector('.field-copado');
        expect(copado.options).toEqual([{ value: 'copado__Priority__c', label: 'Priority' }]);
    });

    it('offers only Asana to Copado for read-only Asana fields', async () => {
        const el = await render();

        await choose($(el, '.field-asana'), 'created_at');

        const direction = $(el, '.field-direction');
        expect(direction.value).toBe('Inbound');
        expect(direction.options.map((o) => o.value)).toEqual(['Inbound']);
    });

    it('removes projects and fields', async () => {
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT], fieldsSuggested: false }));
        const el = await render();

        await click(el, '.remove-project');
        await click(el, '.remove-field');

        expect($$(el, '.project').length).toBe(0);
        expect($$(el, '.field-row').length).toBe(0);
        expect($(el, '.save-button').disabled).toBe(false);
    });

    it('lists projects on the left and shows the picked one on the right', async () => {
        const zebra = { ...SAVED_PROJECT, projectGid: '1002', projectName: 'Zebra', copadoProjectName: null };
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT, zebra], fieldsSuggested: false }));
        const el = await render();

        const nav = $$(el, '.acs-project-nav-item');
        expect(nav.map((n) => n.querySelector('.acs-nav-title').textContent)).toEqual(['Apollo', 'Zebra']);
        expect(nav[0].querySelector('.acs-nav-subtitle').textContent).toBe('Acme Web · 1 not mapped');
        expect(nav[1].querySelector('.acs-nav-subtitle').textContent).toBe('Needs a Copado project');
        expect(nav[0].getAttribute('aria-current')).toBe('true');
        expect(nav[1].querySelector('lightning-icon').alternativeText).toBe('Needs attention');
        expect($$(el, '.project').length).toBe(1);
        expect($(el, '.project-name').textContent).toBe('Apollo');

        await click(el, '.acs-project-nav-item', 1);
        expect($(el, '.project-name').textContent).toBe('Zebra');
        expect($(el, '.acs-project-nav-item_selected').dataset.key).toBe(nav[1].dataset.key);

        await click(el, '.remove-project');
        expect($(el, '.project-name').textContent).toBe('Apollo');
    });

    it('selects a project as soon as it is added, and says when there are none', async () => {
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT], fieldsSuggested: false }));
        const el = await render();

        await click(el, '.add-project');
        expect($(el, '.asana-project-picker')).not.toBeNull();
        expect($$(el, '.acs-project-nav-item')[1].querySelector('.acs-nav-subtitle').textContent).toBe(
            'Choose the Asana project',
        );

        await click(el, '.remove-project');
        await click(el, '.remove-project');
        expect($(el, '.no-projects')).not.toBeNull();
    });

    it('shows a project that could not be read, and retries', async () => {
        getState.mockResolvedValue(state({ projects: [SAVED_PROJECT] }));
        getProjectDetails.mockRejectedValueOnce({ body: { message: 'Asana is down' } });
        const el = await render();

        expect($(el, '.details-error').textContent).toContain('Asana is down');
        await click(el, '.details-error lightning-button');

        expect($(el, '.details-error')).toBeNull();
        expect($$(el, '.status-row').length).toBe(3);
    });

    it('says why it could not load', async () => {
        getState.mockRejectedValue({ body: { message: 'Nope' } });

        const el = await render();

        expect($(el, '.load-error').textContent).toContain('Nope');
    });
});

describe('helpers', () => {
    it('builds rows from saved mappings, or suggestions for a new project', () => {
        const project = { statusSource: FROM_SECTION, details: details(), saved: SAVED_PROJECT.statuses };
        expect(buildRows(project, false).map((r) => r.copadoStatus)).toEqual(['Backlog', 'In Progress', '']);
        expect(buildRows({ ...project, saved: [] }, true).map((r) => r.copadoStatus)).toEqual([
            'Backlog',
            'In Progress',
            'Completed',
        ]);
        expect(statusValues({ statusSource: FROM_FIELD, statusFieldGid: 'missing', details: details() })).toEqual([]);
        expect(statusValues({ details: null })).toEqual([]);
    });

    it('drops custom field details from non-custom field mappings', () => {
        const payload = toPayload(
            [],
            [{ asanaField: 'name', customFieldGid: 'x', copadoField: 'Title', direction: 'Inbound' }],
        );
        expect(payload.fields[0].customFieldGid).toBeNull();
    });
});
