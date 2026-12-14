/**
 * "Asana" on the user story record page: which Asana task the story is linked to, when it last
 * synced, whether a change is still waiting to reach Asana, and the sync's log for this story.
 * Sync now re-reads the task; Send to Asana asks the Asana intake rule to create one.
 * Server side: AsanaStoryTraceController.
 */
import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getTrace from '@salesforce/apex/AsanaStoryTraceController.getTrace';
import syncNow from '@salesforce/apex/AsanaStoryTraceController.syncNow';
import sendToAsana from '@salesforce/apex/AsanaStoryTraceController.sendToAsana';

const BADGE = {
    'Not linked': 'slds-theme_shade',
    'Requested in Asana': 'slds-theme_info',
    Synced: 'slds-theme_success',
    'Linked, never synced': 'slds-theme_shade',
    'Waiting to send': 'slds-theme_warning',
    'Send failed': 'slds-theme_error',
};

/** How long to wait before re-reading, so the queued job has a chance to finish. */
export const REFRESH_DELAY_MS = 5000;

export function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || String(error);
}

export default class AsanaStoryTrace extends LightningElement {
    @api recordId;

    loading = true;
    busy = false;
    loadError;
    showEvents = false;
    trace;

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = !this.trace;
        this.loadError = undefined;
        try {
            this.trace = await getTrace({ recordId: this.recordId });
        } catch (error) {
            this.loadError = reduceError(error);
        }
        this.loading = false;
    }

    // ------------------------------------------------------------------ derived

    get linked() {
        return !!(this.trace && this.trace.linked);
    }

    get state() {
        return this.trace ? this.trace.state : '';
    }

    get badgeClass() {
        return 'slds-badge state-badge ' + (BADGE[this.state] || 'slds-theme_shade');
    }

    get taskLabel() {
        return this.trace && this.trace.url ? 'Open in Asana' : (this.trace && this.trace.taskGid) || '';
    }

    get projectLabel() {
        return (this.trace && (this.trace.projectName || this.trace.projectGid)) || 'none';
    }

    get lastSyncedLabel() {
        return (this.trace && this.trace.lastSynced) || 'never';
    }

    /** Already formatted by Apex, in the same time zone as Last synced. */
    get asanaModifiedLabel() {
        return (this.trace && this.trace.asanaModifiedAt) || 'unknown';
    }

    get hasOutbox() {
        return !!(this.trace && this.trace.outboxStatus);
    }

    get outboxFailed() {
        return this.hasOutbox && this.trace.outboxStatus === 'Failed';
    }

    get outboxNoticeClass() {
        return (
            'slds-notify slds-notify_alert slds-m-top_x-small outbox-notice ' +
            (this.outboxFailed ? 'slds-alert_error' : 'slds-alert_warning')
        );
    }

    get outboxSummary() {
        if (!this.hasOutbox) {
            return '';
        }
        const fields = this.trace.outboxFields ? ` (${this.trace.outboxFields})` : '';
        return this.outboxFailed
            ? `Could not be sent to Asana after ${this.trace.outboxAttempts} attempt(s)${fields}. Sync now tries again.`
            : `A change is waiting to reach Asana${fields}. Next attempt ${this.trace.outboxNextAttempt || 'shortly'}.`;
    }

    get events() {
        return ((this.trace && this.trace.events) || []).map((event, index) => ({
            ...event,
            key: `${event.occurred}-${index}`,
            itemClass: 'slds-item event' + (event.status === 'Error' ? ' event-error' : ''),
            iconName:
                event.status === 'Error'
                    ? 'utility:error'
                    : event.status === 'Skipped'
                      ? 'utility:dash'
                      : 'utility:success',
            iconVariant: event.status === 'Error' ? 'error' : event.status === 'Skipped' ? '' : 'success',
            note: event.aboutThisStory ? '' : 'Recorded before this story existed',
        }));
    }

    get hasEvents() {
        return this.events.length > 0;
    }

    get eventsLabel() {
        const count = this.events.length;
        if (!count) {
            return 'No sync history yet';
        }
        return count === 1 ? '1 sync event' : `${count} sync events`;
    }

    get syncDisabled() {
        return this.busy || !this.linked || !(this.trace && this.trace.syncEnabled);
    }

    get syncOffNotice() {
        return this.linked && this.trace && !this.trace.syncEnabled;
    }

    get canSendToAsana() {
        return !!(this.trace && this.trace.canSendToAsana && !this.trace.intakeRequested);
    }

    get requested() {
        return !!(this.trace && !this.linked && this.trace.intakeRequested);
    }

    // ------------------------------------------------------------------ actions

    handleToggleEvents() {
        this.showEvents = !this.showEvents;
    }

    handleReload() {
        this.load();
    }

    async handleSyncNow() {
        await this.act(() => syncNow({ recordId: this.recordId }), true);
    }

    async handleSendToAsana() {
        await this.act(() => sendToAsana({ recordId: this.recordId }), false);
    }

    async act(call, waitForJob) {
        this.busy = true;
        try {
            const message = await call();
            this.dispatchEvent(new ShowToastEvent({ title: 'Asana', message, variant: 'success' }));
            if (waitForJob) {
                // The sync runs in its own job, so give it a beat before showing the result.
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                await new Promise((resolve) => setTimeout(resolve, REFRESH_DELAY_MS));
            }
            await this.load();
        } catch (error) {
            this.dispatchEvent(new ShowToastEvent({ title: 'Error', message: reduceError(error), variant: 'error' }));
        }
        this.busy = false;
    }
}
