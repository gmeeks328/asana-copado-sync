/**
 * The Asana Sync Setup tab: health and guided setup on top, Mappings below. Saving mappings
 * refreshes setup, since two of its steps are about mappings, and setup's "Go to mappings"
 * scrolls down to them.
 */
import { LightningElement } from 'lwc';

export default class AsanaSyncSetup extends LightningElement {
    handleMappingsSaved() {
        const getStarted = this.template.querySelector('c-asana-get-started');
        if (getStarted) {
            getStarted.refresh();
        }
    }

    handleShowMappings() {
        const mappings = this.template.querySelector('c-asana-mapping-console');
        if (mappings && mappings.scrollIntoView) {
            mappings.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }
    }
}
