import { createElement } from 'lwc';
import AsanaSyncSetup from 'c/asanaSyncSetup';

describe('c-asana-sync-setup', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.firstChild.remove();
        }
    });

    it('refreshes the checklist when mappings are saved', async () => {
        const element = createElement('c-asana-sync-setup', { is: AsanaSyncSetup });
        document.body.appendChild(element);
        const getStarted = element.shadowRoot.querySelector('c-asana-get-started');
        const mappings = element.shadowRoot.querySelector('c-asana-mapping-console');
        expect(getStarted).not.toBeNull();
        expect(mappings).not.toBeNull();
        getStarted.refresh = jest.fn();

        mappings.dispatchEvent(new CustomEvent('saved'));
        await Promise.resolve();

        expect(getStarted.refresh).toHaveBeenCalled();
    });
});
