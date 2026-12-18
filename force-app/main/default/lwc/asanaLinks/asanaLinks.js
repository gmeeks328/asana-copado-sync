/**
 * "Asana Links" on the user story record page: the story's Asana task, and every User Story Task,
 * each linking to its Copado record and, when it is in Asana, to its Asana subtask. New task opens
 * the standard form with the story filled in (with subtask sync on, the sync adds the subtask to
 * Asana). Links only; the "Asana" panel has the sync details.
 * Server side: AsanaLinksController.
 */
import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { encodeDefaultFieldValues } from 'lightning/pageReferenceUtils';
import { registerRefreshHandler, unregisterRefreshHandler } from 'lightning/refresh';
import getLinks from '@salesforce/apex/AsanaLinksController.getLinks';

export const TASK_OBJECT = 'copado__User_Story_Task__c';
export const TASKS_RELATIONSHIP = 'copado__User_Story_Tasks__r';

export function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || String(error);
}

function recordPage(recordId) {
    return { type: 'standard__recordPage', attributes: { recordId, actionName: 'view' } };
}

export default class AsanaLinks extends NavigationMixin(LightningElement) {
    @api recordId;

    loading = true;
    loadError;
    links;
    /** Copado record URLs by task Id, so the names are real links (open in a new tab works). */
    taskUrls = {};
    viewAllUrl;

    refreshHandlerId;
    visibilityListener = () => {
        if (document.visibilityState === 'visible' && this.links) {
            this.load();
        }
    };

    connectedCallback() {
        // The record page refreshes after a User Story Task is saved from its standard form.
        this.refreshHandlerId = registerRefreshHandler(this, this.refreshHandler);
        document.addEventListener('visibilitychange', this.visibilityListener);
        this.load();
    }

    disconnectedCallback() {
        unregisterRefreshHandler(this.refreshHandlerId);
        document.removeEventListener('visibilitychange', this.visibilityListener);
    }

    refreshHandler() {
        return this.load().then(() => true);
    }

    async load() {
        this.loading = !this.links;
        this.loadError = undefined;
        try {
            this.links = await getLinks({ recordId: this.recordId });
            this.generateUrls();
        } catch (error) {
            this.loadError = reduceError(error);
        }
        this.loading = false;
    }

    async generateUrls() {
        const tasks = (this.links && this.links.tasks) || [];
        const urls = {};
        await Promise.all(
            tasks.map(async (task) => {
                urls[task.id] = await this[NavigationMixin.GenerateUrl](recordPage(task.id));
            }),
        );
        this.taskUrls = urls;
        this.viewAllUrl = await this[NavigationMixin.GenerateUrl](this.relatedListPage);
    }

    get relatedListPage() {
        return {
            type: 'standard__recordRelationshipPage',
            attributes: {
                recordId: this.recordId,
                objectApiName: 'copado__User_Story__c',
                relationshipApiName: TASKS_RELATIONSHIP,
                actionName: 'view',
            },
        };
    }

    // ------------------------------------------------------------------ handlers

    handleRefresh() {
        this.load();
    }

    /** A plain click stays in Lightning; a modified click (new tab) follows the generated href. */
    handleTaskClick(event) {
        if (event.ctrlKey || event.metaKey || event.shiftKey) {
            return;
        }
        event.preventDefault();
        this[NavigationMixin.Navigate](recordPage(event.currentTarget.dataset.id));
    }

    handleViewAll(event) {
        if (event.ctrlKey || event.metaKey || event.shiftKey) {
            return;
        }
        event.preventDefault();
        this[NavigationMixin.Navigate](this.relatedListPage);
    }

    handleNewTask() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: TASK_OBJECT, actionName: 'new' },
            state: {
                defaultFieldValues: encodeDefaultFieldValues({ copado__User_Story__c: this.recordId }),
                navigationLocation: 'RELATED_LIST',
            },
        });
    }

    // ------------------------------------------------------------------ derived

    get linked() {
        return !!(this.links && this.links.linked);
    }

    get requested() {
        return !!(this.links && this.links.intakeRequested);
    }

    get canCreate() {
        return !!(this.links && this.links.canCreateTasks);
    }

    get tasks() {
        return ((this.links && this.links.tasks) || []).map((task) => ({
            ...task,
            url: this.taskUrls[task.id] || '#',
            itemClass:
                'slds-item task' + (task.completed ? ' task-done' : '') + (task.linked ? '' : ' task-copado-only'),
            asanaTitle: `Open "${task.name}" in Asana`,
            statusLabel: task.status || 'No status',
        }));
    }

    get hasTasks() {
        return this.tasks.length > 0;
    }

    get tasksHeading() {
        return `User Story Tasks (${this.tasks.length})`;
    }
}
