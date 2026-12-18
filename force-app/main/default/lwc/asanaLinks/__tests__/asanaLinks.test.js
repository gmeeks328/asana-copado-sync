import { createElement } from 'lwc';
import AsanaLinks, { reduceError } from 'c/asanaLinks';
import getLinks from '@salesforce/apex/AsanaLinksController.getLinks';

jest.mock('@salesforce/apex/AsanaLinksController.getLinks', () => ({ default: jest.fn() }), { virtual: true });

function links(overrides = {}) {
    return {
        linked: true,
        taskUrl: 'https://app.asana.com/1/9/task/4001',
        taskLabel: 'Checkout flow',
        intakeRequested: false,
        subtasks: [
            { id: 'a1', name: 'Write unit tests', url: 'https://app.asana.com/1/9/task/6001', completed: true },
            { id: 'a2', name: 'Update docs', url: 'https://app.asana.com/0/0/6002', completed: false },
        ],
        unlinkedCount: 0,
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
    element.recordId = 'a0X000000000001';
    document.body.appendChild(element);
    await settle();
    return element;
}

const $ = (el, selector) => el.shadowRoot.querySelector(selector);
const $$ = (el, selector) => Array.from(el.shadowRoot.querySelectorAll(selector));

describe('c-asana-links', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.firstChild.remove();
        }
        jest.clearAllMocks();
    });

    it('links the task and each subtask in a new tab', async () => {
        getLinks.mockResolvedValue(links());
        const el = await render();

        expect(getLinks).toHaveBeenCalledWith({ recordId: 'a0X000000000001' });
        const task = $(el, '.task-link');
        expect(task.href).toBe('https://app.asana.com/1/9/task/4001');
        expect(task.target).toBe('_blank');
        expect(task.rel).toBe('noopener noreferrer');
        expect(task.textContent).toBe('Checkout flow');

        expect($(el, '.subtasks-heading').textContent.trim()).toBe('Subtasks (2)');
        const subtasks = $$(el, '.subtask-link');
        expect(subtasks.map((a) => a.textContent)).toEqual(['Write unit tests', 'Update docs']);
        expect(subtasks.map((a) => a.href)).toEqual([
            'https://app.asana.com/1/9/task/6001',
            'https://app.asana.com/0/0/6002',
        ]);
        expect(subtasks.every((a) => a.target === '_blank')).toBe(true);
        expect($$(el, '.done-icon')).toHaveLength(1);
        expect($$(el, '.subtask-done')).toHaveLength(1);
        expect($(el, '.unlinked')).toBeNull();
        expect($(el, '.no-subtasks')).toBeNull();
    });

    it('counts Copado tasks that are not in Asana', async () => {
        getLinks.mockResolvedValue(links({ unlinkedCount: 2 }));
        let el = await render();
        expect($(el, '.unlinked').textContent).toContain('2 Copado tasks are not in Asana.');

        document.body.firstChild.remove();
        getLinks.mockResolvedValue(links({ unlinkedCount: 1 }));
        el = await render();
        expect($(el, '.unlinked').textContent).toContain('1 Copado task is not in Asana.');
    });

    it('says when there are no subtasks', async () => {
        getLinks.mockResolvedValue(links({ subtasks: [] }));
        const el = await render();
        expect($(el, '.no-subtasks')).not.toBeNull();
        expect($(el, '.subtasks-heading').textContent.trim()).toBe('Subtasks (0)');
    });

    it('says when the story is not linked, or requested', async () => {
        getLinks.mockResolvedValue(links({ linked: false, taskUrl: null, subtasks: [] }));
        let el = await render();
        expect($(el, '.not-linked')).not.toBeNull();
        expect($(el, '.task-link')).toBeNull();

        document.body.firstChild.remove();
        getLinks.mockResolvedValue(links({ linked: false, taskUrl: null, subtasks: [], intakeRequested: true }));
        el = await render();
        expect($(el, '.requested')).not.toBeNull();
        expect($(el, '.not-linked')).toBeNull();
    });

    it('shows why it could not load, and refreshes', async () => {
        getLinks.mockRejectedValue({ body: { message: 'That user story could not be read.' } });
        const el = await render();
        expect($(el, '.load-error').textContent).toBe('That user story could not be read.');

        getLinks.mockResolvedValue(links());
        $(el, '.refresh-button').click();
        await settle();
        expect(getLinks).toHaveBeenCalledTimes(2);
        expect($(el, '.load-error')).toBeNull();
        expect($(el, '.task-link')).not.toBeNull();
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
