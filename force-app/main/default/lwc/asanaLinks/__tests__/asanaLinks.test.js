import { createElement } from 'lwc';
import AsanaLinks, { reduceError, TASK_OBJECT, TASKS_RELATIONSHIP } from 'c/asanaLinks';
import getLinks from '@salesforce/apex/AsanaLinksController.getLinks';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { registerRefreshHandler, unregisterRefreshHandler } from 'lightning/refresh';

jest.mock('@salesforce/apex/AsanaLinksController.getLinks', () => ({ default: jest.fn() }), { virtual: true });

// Records navigations; generated URLs name the record or relationship they point at.
const mockNavigate = jest.fn();
jest.mock('lightning/navigation', () => {
    const Navigate = Symbol('Navigate');
    const GenerateUrl = Symbol('GenerateUrl');
    const NavigationMixin = (Base) =>
        class extends Base {
            [Navigate](pageRef) {
                mockNavigate(pageRef);
            }
            [GenerateUrl](pageRef) {
                const a = pageRef.attributes;
                return Promise.resolve(`/lightning/r/${a.recordId}/${a.relationshipApiName || 'view'}`);
            }
        };
    NavigationMixin.Navigate = Navigate;
    NavigationMixin.GenerateUrl = GenerateUrl;
    return { NavigationMixin };
});

const STORY_ID = 'a0X000000000001';

function task(id, name, overrides = {}) {
    return {
        id,
        name,
        status: 'Not Started',
        completed: false,
        linked: true,
        asanaUrl: `https://app.asana.com/1/9/task/${id}`,
        ...overrides,
    };
}

function links(overrides = {}) {
    return {
        linked: true,
        taskUrl: 'https://app.asana.com/1/9/task/4001',
        taskLabel: 'Checkout flow',
        intakeRequested: false,
        canCreateTasks: true,
        tasks: [
            task('a1', 'Write unit tests', { status: 'Completed', completed: true }),
            task('a2', 'Update docs', { status: 'In Progress' }),
            task('a3', 'Checklist', { linked: false, asanaUrl: null }),
        ],
        ...overrides,
    };
}

async function settle() {
    for (let i = 0; i < 10; i++) {
        // eslint-disable-next-line no-await-in-loop
        await Promise.resolve();
    }
}

async function render() {
    const element = createElement('c-asana-links', { is: AsanaLinks });
    element.recordId = STORY_ID;
    document.body.appendChild(element);
    await settle();
    return element;
}

function clearBody() {
    while (document.body.firstChild) {
        document.body.removeChild(document.body.firstChild);
    }
}

const $ = (el, selector) => el.shadowRoot.querySelector(selector);
const $$ = (el, selector) => Array.from(el.shadowRoot.querySelectorAll(selector));
const text = (node) => node.textContent.trim();
const click = (node, init = {}) => {
    const event = new MouseEvent('click', { bubbles: true, cancelable: true, ...init });
    node.dispatchEvent(event);
    return event;
};

describe('c-asana-links', () => {
    afterEach(() => {
        clearBody();
        jest.clearAllMocks();
    });

    it('links the Asana task, and each User Story Task to Copado and Asana', async () => {
        getLinks.mockResolvedValue(links());
        const el = await render();

        expect(getLinks).toHaveBeenCalledWith({ recordId: STORY_ID });
        const asanaTask = $(el, '.task-link');
        expect(asanaTask.href).toBe('https://app.asana.com/1/9/task/4001');
        expect(asanaTask.target).toBe('_blank');
        expect(text(asanaTask)).toBe('Checkout flow');

        expect(text($(el, '.tasks-heading'))).toBe('User Story Tasks (3)');
        const copado = $$(el, '.copado-link');
        expect(copado.map(text)).toEqual(['Write unit tests', 'Update docs', 'Checklist']);
        expect(copado.map((a) => a.getAttribute('href'))).toEqual([
            '/lightning/r/a1/view',
            '/lightning/r/a2/view',
            '/lightning/r/a3/view',
        ]);
        expect($$(el, '.status').map(text)).toEqual(['Completed', 'In Progress', 'Not Started']);

        const asana = $$(el, '.asana-link');
        expect(asana.map((a) => a.href)).toEqual([
            'https://app.asana.com/1/9/task/a1',
            'https://app.asana.com/1/9/task/a2',
        ]);
        expect(asana.every((a) => a.target === '_blank' && a.rel === 'noopener noreferrer')).toBe(true);
        expect($$(el, '.not-in-asana')).toHaveLength(1);
        expect($$(el, '.task-copado-only .copado-link').map(text)).toEqual(['Checklist']);
        expect($$(el, '.done-icon')).toHaveLength(1);
        expect($(el, '.view-all').getAttribute('href')).toBe(`/lightning/r/${STORY_ID}/${TASKS_RELATIONSHIP}`);
    });

    it('opens a task record in Lightning on a plain click, and leaves new-tab clicks to the link', async () => {
        getLinks.mockResolvedValue(links());
        const el = await render();
        const link = $$(el, '.copado-link')[1];

        expect(click(link).defaultPrevented).toBe(true);
        expect(mockNavigate).toHaveBeenCalledWith({
            type: 'standard__recordPage',
            attributes: { recordId: 'a2', actionName: 'view' },
        });

        mockNavigate.mockClear();
        expect(click(link, { ctrlKey: true }).defaultPrevented).toBe(false);
        expect(mockNavigate).not.toHaveBeenCalled();
    });

    it('opens the related list from View all', async () => {
        getLinks.mockResolvedValue(links());
        const el = await render();
        click($(el, '.view-all'));
        expect(mockNavigate).toHaveBeenCalledWith({
            type: 'standard__recordRelationshipPage',
            attributes: {
                recordId: STORY_ID,
                objectApiName: 'copado__User_Story__c',
                relationshipApiName: TASKS_RELATIONSHIP,
                actionName: 'view',
            },
        });
    });

    it('opens the New User Story Task form with the story filled in', async () => {
        encodeDefaultFieldValues.mockReturnValue('copado__User_Story__c=' + STORY_ID);
        getLinks.mockResolvedValue(links());
        const el = await render();

        $(el, '.new-task-button').click();
        expect(encodeDefaultFieldValues).toHaveBeenCalledWith({ copado__User_Story__c: STORY_ID });
        expect(mockNavigate).toHaveBeenCalledWith({
            type: 'standard__objectPage',
            attributes: { objectApiName: TASK_OBJECT, actionName: 'new' },
            state: { defaultFieldValues: 'copado__User_Story__c=' + STORY_ID, navigationLocation: 'RELATED_LIST' },
        });
    });

    it('hides New task from users who cannot create tasks', async () => {
        getLinks.mockResolvedValue(links({ canCreateTasks: false }));
        const el = await render();
        expect($(el, '.new-task-button')).toBeNull();
    });

    it('lists Copado tasks for a story that is not in Asana', async () => {
        getLinks.mockResolvedValue(
            links({
                linked: false,
                taskUrl: null,
                tasks: [task('a3', 'Checklist', { linked: false, asanaUrl: null })],
            }),
        );
        let el = await render();
        expect($(el, '.not-linked')).not.toBeNull();
        expect($(el, '.task-link')).toBeNull();
        expect($$(el, '.copado-link').map(text)).toEqual(['Checklist']);

        clearBody();
        getLinks.mockResolvedValue(links({ linked: false, taskUrl: null, tasks: [], intakeRequested: true }));
        el = await render();
        expect($(el, '.requested')).not.toBeNull();
        expect($(el, '.no-tasks')).not.toBeNull();
        expect($(el, '.view-all')).toBeNull();
        expect($(el, '.new-task-button')).not.toBeNull();
    });

    it('reloads on the page refresh, when the tab is shown again, and from Refresh', async () => {
        getLinks.mockResolvedValue(links());
        const el = await render();
        expect(registerRefreshHandler).toHaveBeenCalled();

        const [registeredOn, handler] = registerRefreshHandler.mock.calls[0];
        getLinks.mockResolvedValue(links({ tasks: [task('a9', 'Added in Copado', { linked: false })] }));
        await expect(handler.call(registeredOn)).resolves.toBe(true);
        await settle();
        expect($$(el, '.copado-link').map(text)).toEqual(['Added in Copado']);

        document.dispatchEvent(new Event('visibilitychange'));
        await settle();
        expect(getLinks).toHaveBeenCalledTimes(3);

        $(el, '.refresh-button').click();
        await settle();
        expect(getLinks).toHaveBeenCalledTimes(4);

        clearBody();
        expect(unregisterRefreshHandler).toHaveBeenCalled();
        document.dispatchEvent(new Event('visibilitychange'));
        expect(getLinks).toHaveBeenCalledTimes(4);
    });

    it('shows why it could not load', async () => {
        getLinks.mockRejectedValue({ body: { message: 'That user story could not be read.' } });
        const el = await render();
        expect(text($(el, '.load-error'))).toBe('That user story could not be read.');
        expect($(el, '.tasks-heading')).toBeNull();
    });
});

describe('reduceError', () => {
    it('reads Apex and plain errors', () => {
        expect(reduceError()).toBe('Unknown error');
        expect(reduceError({ body: [{ message: 'a' }, { message: 'b' }] })).toBe('a, b');
        expect(reduceError({ body: { message: 'x' } })).toBe('x');
        expect(reduceError(new Error('y'))).toBe('y');
    });
});
