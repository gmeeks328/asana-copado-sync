import { createElement } from 'lwc';
import AsanaStoryTrace, { REFRESH_DELAY_MS } from 'c/asanaStoryTrace';
import getTrace from '@salesforce/apex/AsanaStoryTraceController.getTrace';
import syncNow from '@salesforce/apex/AsanaStoryTraceController.syncNow';
import sendToAsana from '@salesforce/apex/AsanaStoryTraceController.sendToAsana';

jest.mock('@salesforce/apex/AsanaStoryTraceController.getTrace', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaStoryTraceController.syncNow', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/AsanaStoryTraceController.sendToAsana', () => ({ default: jest.fn() }), {
    virtual: true,
});

function trace(overrides = {}) {
    return {
        storyName: 'US-0000001',
        linked: true,
        state: 'Synced',
        taskGid: '4001',
        url: 'https://app.asana.com/0/1/4001',
        projectGid: '1001',
        projectName: 'Apollo',
        lastSynced: '10/7/2026, 9:15 AM',
        asanaModifiedAt: '10/7/2026, 9:10 AM',
        syncEnabled: true,
        intakeRequested: false,
        canSendToAsana: false,
        canSendNow: true,
        outboxStatus: null,
        outboxAttempts: 0,
        events: [
            { occurred: 'now', direction: 'Inbound', status: 'Success', message: 'Updated', aboutThisStory: true },
            { occurred: 'earlier', direction: 'Inbound', status: 'Error', message: 'Failed', aboutThisStory: false },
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
    const element = createElement('c-asana-story-trace', { is: AsanaStoryTrace });
    element.recordId = 'a0X000000000001';
    document.body.appendChild(element);
    await settle();
    return element;
}

function clearBody() {
    while (document.body.firstChild) {
        document.body.firstChild.remove();
    }
}

const $ = (el, selector) => el.shadowRoot.querySelector(selector);
const $$ = (el, selector) => Array.from(el.shadowRoot.querySelectorAll(selector));

describe('c-asana-story-trace', () => {
    let toasts;

    beforeEach(() => {
        jest.useRealTimers();
        toasts = [];
        getTrace.mockResolvedValue(trace());
    });

    afterEach(() => {
        clearBody();
        jest.clearAllMocks();
    });

    function listen(el) {
        el.addEventListener('lightning__showtoast', (event) => toasts.push(event.detail));
    }

    it('shows the linked task and its project', async () => {
        const el = await render();

        expect(getTrace).toHaveBeenCalledWith({ recordId: 'a0X000000000001' });
        expect($(el, '.task-link').href).toBe('https://app.asana.com/0/1/4001');
        expect($(el, '.project').textContent).toBe('Apollo');
        expect($(el, '.state-badge').textContent).toBe('Synced');
        expect($(el, '.state-badge').className).toContain('slds-theme_success');
        expect($(el, '.send-button')).toBeNull();
    });

    it('shows the history on request, marking entries from before the story', async () => {
        const el = await render();

        expect($(el, '.events-toggle').label).toBe('2 sync events');
        $(el, '.events-toggle').dispatchEvent(new CustomEvent('click'));
        await settle();

        expect($$(el, '.event').length).toBe(2);
        expect($$(el, '.event-note').length).toBe(1);
        expect($(el, '.event-error')).not.toBeNull();
    });

    it('explains a failed send', async () => {
        getTrace.mockResolvedValue(
            trace({
                state: 'Send failed',
                outboxStatus: 'Failed',
                outboxAttempts: 8,
                outboxFields: 'Status',
                outboxLastError: 'Forbidden',
            }),
        );

        const el = await render();

        expect($(el, '.outbox-notice').className).toContain('slds-alert_error');
        expect($(el, '.outbox-notice').textContent).toContain('after 8 attempt(s) (Status)');
        expect($(el, '.outbox-error').textContent).toContain('Forbidden');
    });

    it('says when a change is waiting', async () => {
        getTrace.mockResolvedValue(
            trace({ state: 'Waiting to send', outboxStatus: 'Pending', outboxNextAttempt: 'soon' }),
        );

        const el = await render();

        expect($(el, '.outbox-notice').className).toContain('slds-alert_warning');
        expect($(el, '.outbox-notice').textContent).toContain('Next attempt soon');
    });

    it('syncs now and reloads after the job had time to run', async () => {
        jest.useFakeTimers();
        syncNow.mockResolvedValue('Syncing with Asana.');
        const el = await render();
        listen(el);
        getTrace.mockResolvedValue(trace({ lastSynced: 'just now' }));

        $(el, '.sync-button').dispatchEvent(new CustomEvent('click'));
        await settle();
        expect(syncNow).toHaveBeenCalledWith({ recordId: 'a0X000000000001' });
        expect(toasts[0].message).toBe('Syncing with Asana.');
        jest.advanceTimersByTime(REFRESH_DELAY_MS);
        await settle();

        expect($(el, '.last-synced').textContent).toBe('just now');
    });

    it('cannot sync while the sync is off', async () => {
        getTrace.mockResolvedValue(trace({ syncEnabled: false }));

        const el = await render();

        expect($(el, '.sync-button').disabled).toBe(true);
        expect($(el, '.sync-off')).not.toBeNull();
    });

    it('sends an unlinked story to Asana', async () => {
        getTrace.mockResolvedValue(trace({ linked: false, state: 'Not linked', url: null, canSendToAsana: true }));
        sendToAsana.mockResolvedValue('Requested.');
        const el = await render();
        listen(el);
        expect($(el, '.not-linked')).not.toBeNull();
        expect($(el, '.sync-button')).toBeNull();
        getTrace.mockResolvedValue(trace({ linked: false, state: 'Requested in Asana', intakeRequested: true }));

        $(el, '.send-button').dispatchEvent(new CustomEvent('click'));
        await settle();

        expect(sendToAsana).toHaveBeenCalledWith({ recordId: 'a0X000000000001' });
        expect(toasts[0].message).toBe('Requested.');
        expect($(el, '.requested')).not.toBeNull();
        expect($(el, '.send-button')).toBeNull();
    });

    it('turns a refusal into an error toast', async () => {
        syncNow.mockRejectedValue({ body: { message: 'Sync is off.' } });
        const el = await render();
        listen(el);

        $(el, '.sync-button').dispatchEvent(new CustomEvent('click'));
        await settle();

        expect(toasts[0]).toMatchObject({ variant: 'error', message: 'Sync is off.' });
    });

    it('shows why it could not load', async () => {
        getTrace.mockRejectedValue({ body: { message: 'That user story could not be read.' } });

        const el = await render();

        expect($(el, '.load-error').textContent).toContain('could not be read');
    });
});
