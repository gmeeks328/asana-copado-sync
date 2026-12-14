/**
 * The Asana Sync Setup tab: Get started on top, Mappings below. Saving mappings refreshes the
 * checklist, since two of its steps are about mappings.
 */
import { LightningElement } from 'lwc';

export default class AsanaSyncSetup extends LightningElement {
    handleMappingsSaved() {
        const getStarted = this.template.querySelector('c-asana-get-started');
        if (getStarted) {
            getStarted.refresh();
        }
    }
}
