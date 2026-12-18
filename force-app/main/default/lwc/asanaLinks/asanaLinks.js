/**
 * "Asana Links" on the user story record page: one click to the story's Asana task and to each of
 * its Asana subtasks. Links only; the "Asana" panel has the sync details.
 * Server side: AsanaLinksController.
 */
import { LightningElement, api } from 'lwc';
import getLinks from '@salesforce/apex/AsanaLinksController.getLinks';

export function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || String(error);
}

export default class AsanaLinks extends LightningElement {
    @api recordId;

    loading = true;
    loadError;
    links;

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = !this.links;
        this.loadError = undefined;
        try {
            this.links = await getLinks({ recordId: this.recordId });
        } catch (error) {
            this.loadError = reduceError(error);
        }
        this.loading = false;
    }

    handleRefresh() {
        this.load();
    }

    get linked() {
        return !!(this.links && this.links.linked);
    }

    get requested() {
        return !!(this.links && this.links.intakeRequested);
    }

    get subtasks() {
        return ((this.links && this.links.subtasks) || []).map((subtask) => ({
            ...subtask,
            itemClass: 'slds-item subtask' + (subtask.completed ? ' subtask-done' : ''),
            linkTitle: `Open "${subtask.name}" in Asana`,
        }));
    }

    get hasSubtasks() {
        return this.subtasks.length > 0;
    }

    get subtasksHeading() {
        return `Subtasks (${this.subtasks.length})`;
    }

    get hasUnlinked() {
        return !!(this.links && this.links.unlinkedCount > 0);
    }

    get unlinkedLabel() {
        const n = this.links ? this.links.unlinkedCount : 0;
        return n === 1 ? '1 Copado task is not in Asana.' : `${n} Copado tasks are not in Asana.`;
    }
}
