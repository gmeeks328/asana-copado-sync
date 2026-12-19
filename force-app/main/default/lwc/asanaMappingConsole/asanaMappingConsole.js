/**
 * The Mappings section of the Asana Sync Setup tab: which Asana projects sync into which Copado
 * projects, which Copado status each section (or single-select option) means, and which task fields
 * fill which user story fields. Projects are a split view: the list on the left says which ones
 * still need something, and the selected one's status table is on the right. Saving deploys custom metadata records and adds the "Copado Story"
 * field to new Asana projects. Server side: AsanaMappingController.
 */
import { LightningElement } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getState from '@salesforce/apex/AsanaMappingController.getState';
import getAsanaProjects from '@salesforce/apex/AsanaMappingController.getAsanaProjects';
import getProjectDetails from '@salesforce/apex/AsanaMappingController.getProjectDetails';
import save from '@salesforce/apex/AsanaMappingController.save';
import getSaveStatus from '@salesforce/apex/AsanaMappingController.getSaveStatus';

export const FROM_SECTION = 'Section';
export const FROM_FIELD = 'Field';
const CUSTOM_FIELD = 'custom_field';
const CUSTOM_FIELD_TYPES = ['text', 'number', 'enum', 'multi_enum', 'date', 'people'];
const POLL_MS = 2000;
const POLL_LIMIT = 45;

let nextKey = 0;
function key() {
    nextKey += 1;
    return 'k' + nextKey;
}

export function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || String(error);
}

/** The values a project's status comes from: its sections, or the options of its single-select field. */
export function statusValues(project) {
    const details = project.details;
    if (!details) {
        return [];
    }
    if (project.statusSource === FROM_FIELD) {
        const field = details.customFields.find((f) => f.gid === project.statusFieldGid);
        return field ? field.options : [];
    }
    return details.sections;
}

/**
 * One row per section or option: the saved mapping when there is one, else the suggestion (only for
 * a project nothing was saved for yet, so a section deliberately left unmapped stays unmapped).
 */
export function buildRows(project, useSuggestions) {
    const saved = new Map();
    for (const s of project.saved || []) {
        if (!s.outboundOnly && !saved.has(s.valueGid)) {
            saved.set(s.valueGid, s);
        }
    }
    return statusValues(project).map((v) => {
        const s = saved.get(v.value);
        return {
            valueGid: v.value,
            valueName: v.label,
            copadoStatus: s ? s.copadoStatus : useSuggestions ? v.suggestedStatus || '' : '',
            completesTask: s ? !!s.completesTask : useSuggestions ? !!v.suggestCompletes : false,
        };
    });
}

/** The payload AsanaMappingController.save expects. */
export function toPayload(projects, fields) {
    return {
        projects: projects.map((p) => {
            const names = new Map(p.rows.map((r) => [r.valueGid, r.valueName]));
            return {
                projectGid: p.projectGid,
                projectName: p.projectName,
                copadoProjectName: p.copadoProjectName,
                statusSource: p.statusSource,
                statusFieldGid: p.statusSource === FROM_FIELD ? p.statusFieldGid : null,
                storyFieldGid: p.storyFieldGid || null,
                sections: p.rows.map((r) => ({
                    valueGid: r.valueGid,
                    valueName: r.valueName,
                    copadoStatus: r.copadoStatus || null,
                    completesTask: !!r.completesTask,
                })),
                extras: Object.keys(p.extras)
                    .filter((status) => p.extras[status])
                    .map((status) => ({
                        copadoStatus: status,
                        valueGid: p.extras[status],
                        valueName: names.get(p.extras[status]) || null,
                    })),
            };
        }),
        fields: fields.map((f) => ({
            asanaField: f.asanaField,
            customFieldGid: f.asanaField === CUSTOM_FIELD ? f.customFieldGid : null,
            customFieldName: f.asanaField === CUSTOM_FIELD ? f.customFieldName : null,
            customFieldType: f.asanaField === CUSTOM_FIELD ? f.customFieldType : null,
            copadoField: f.copadoField,
            direction: f.direction,
        })),
    };
}

export default class AsanaMappingConsole extends LightningElement {
    loading = true;
    loadError;
    busy = false;
    saving = false;
    dirty = false;
    state;
    projects = [];
    fields = [];
    asanaProjects;
    errors = [];
    selectedKey;

    connectedCallback() {
        this.load();
    }

    async load() {
        this.loading = !this.state;
        this.loadError = undefined;
        this.errors = [];
        try {
            const state = await getState();
            this.state = state;
            this.projects = state.projects.map((p) => ({
                key: key(),
                projectGid: p.projectGid,
                projectName: p.projectName,
                copadoProjectName: p.copadoProjectName,
                statusSource: p.statusSource || FROM_SECTION,
                statusFieldGid: p.statusFieldGid,
                storyFieldGid: p.storyFieldGid,
                saved: p.statuses,
                extras: Object.fromEntries(
                    p.statuses
                        .filter((s) => s.outboundOnly && s.outboundTarget)
                        .map((s) => [s.copadoStatus, s.valueGid]),
                ),
                details: null,
                detailsError: null,
                rows: [],
            }));
            this.fields = state.fields.map((f) => ({ key: key(), ...f }));
            this.dirty = !!state.fieldsSuggested;
        } catch (error) {
            this.loadError = reduceError(error);
        }
        this.loading = false;
        await Promise.all(this.projects.map((p) => this.loadDetails(p.key, p.saved.length === 0)));
    }

    async loadDetails(projectKey, useSuggestions) {
        const project = this.projects.find((p) => p.key === projectKey);
        if (!project || !project.projectGid) {
            return;
        }
        try {
            const details = await getProjectDetails({ projectGid: project.projectGid });
            this.update(projectKey, (p) => {
                p.details = details;
                p.detailsError = null;
                p.storyFieldGid = p.storyFieldGid || details.storyFieldGid;
                p.rows = buildRows(p, useSuggestions);
            });
        } catch (error) {
            this.update(projectKey, (p) => {
                p.detailsError = reduceError(error);
            });
        }
    }

    /** Replaces one project with a changed copy, so the template re-renders. */
    update(projectKey, change) {
        this.projects = this.projects.map((p) => {
            if (p.key !== projectKey) {
                return p;
            }
            const copy = { ...p, rows: p.rows.map((r) => ({ ...r })), extras: { ...p.extras } };
            change(copy);
            return copy;
        });
    }

    // ------------------------------------------------------------------ derived

    get canEdit() {
        return !!(this.state && this.state.canEdit);
    }

    get disabled() {
        return this.busy || this.saving || !this.canEdit;
    }

    get noWorkspace() {
        return this.state && !this.state.workspaceGid;
    }

    get saveDisabled() {
        return this.disabled || this.noWorkspace || !this.dirty;
    }

    get saveDisabledForAdd() {
        return this.disabled || this.noWorkspace;
    }

    get hasErrors() {
        return this.errors.length > 0;
    }

    get fieldsSuggested() {
        return !!(this.state && this.state.fieldsSuggested);
    }

    get copadoProjectOptions() {
        return ((this.state && this.state.copadoProjects) || []).map((name) => ({ value: name, label: name }));
    }

    get noCopadoProjects() {
        return this.state && this.state.copadoProjects.length === 0;
    }

    get statusOptions() {
        return [
            { value: '', label: '(not mapped)' },
            ...((this.state && this.state.copadoStatuses) || []).map((s) => ({ value: s, label: s })),
        ];
    }

    get sourceOptions() {
        return [
            { value: FROM_SECTION, label: 'Sections' },
            { value: FROM_FIELD, label: 'A single-select field' },
        ];
    }

    get asanaProjectOptions() {
        const used = new Set(this.projects.map((p) => p.projectGid).filter(Boolean));
        return (this.asanaProjects || [])
            .filter((p) => !used.has(p.value))
            .map((p) => ({ value: p.value, label: p.label }));
    }

    /** Custom fields of every loaded project, once each. */
    get customFields() {
        const byGid = new Map();
        for (const p of this.projects) {
            for (const f of (p.details && p.details.customFields) || []) {
                if (CUSTOM_FIELD_TYPES.includes(f.type) && !byGid.has(f.gid)) {
                    byGid.set(f.gid, f);
                }
            }
        }
        return [...byGid.values()].sort((a, b) => a.name.localeCompare(b.name));
    }

    /** The project shown on the right: the one picked in the list, else the first. */
    get activeKey() {
        const picked = this.projects.find((p) => p.key === this.selectedKey);
        if (picked) {
            return picked.key;
        }
        return this.projects.length ? this.projects[0].key : undefined;
    }

    get selectedProjects() {
        return this.projectViews.filter((p) => p.isSelected);
    }

    get projectViews() {
        const statuses = (this.state && this.state.copadoStatuses) || [];
        const active = this.activeKey;
        return this.projects.map((p, index) => {
            const isSelected = p.key === active;
            const mapped = p.rows.filter((r) => r.copadoStatus).length;
            const unmapped = p.rows.length - mapped;
            const ready = !!p.projectGid && !!p.copadoProjectName && unmapped === 0 && p.rows.length > 0;
            let navSubtitle;
            if (!p.projectGid) {
                navSubtitle = 'Choose the Asana project';
            } else if (!p.copadoProjectName) {
                navSubtitle = 'Needs a Copado project';
            } else if (!p.details) {
                navSubtitle = p.copadoProjectName;
            } else if (unmapped) {
                navSubtitle = `${p.copadoProjectName} · ${unmapped} not mapped`;
            } else {
                navSubtitle = `${p.copadoProjectName} · ${mapped} mapped`;
            }
            const used = new Set(p.rows.map((r) => r.copadoStatus).filter(Boolean));
            const targetOptions = [
                { value: '', label: '(leave the task where it is)' },
                ...p.rows.map((r) => ({ value: r.valueGid, label: r.valueName })),
            ];
            const enumFields = ((p.details && p.details.customFields) || [])
                .filter((f) => f.type === 'enum')
                .map((f) => ({ value: f.gid, label: f.name }));
            return {
                ...p,
                number: index + 1,
                isSelected,
                ariaCurrent: isSelected ? 'true' : null,
                navClass: 'acs-project-nav-item' + (isSelected ? ' acs-project-nav-item_selected' : ''),
                navSubtitle,
                navIcon: ready ? 'utility:success' : 'utility:warning',
                navIconVariant: ready ? 'success' : 'warning',
                navIconLabel: ready ? 'Ready' : 'Needs attention',
                title: p.projectName || 'New project',
                isNew: !p.projectGid,
                loadingDetails: !!p.projectGid && !p.details && !p.detailsError,
                fromField: p.statusSource === FROM_FIELD,
                enumFields,
                noEnumFields: p.statusSource === FROM_FIELD && enumFields.length === 0 && !!p.details,
                valueLabel: p.statusSource === FROM_FIELD ? 'Option' : 'Section',
                noRows: !!p.details && p.rows.length === 0,
                storyFieldLabel: p.storyFieldGid
                    ? 'The "Copado Story" field is on this project.'
                    : 'Saving adds a "Copado Story" text field to this Asana project.',
                rowViews: p.rows.map((r) => ({ ...r, rowKey: p.key + ':' + r.valueGid })),
                extraViews: statuses
                    .filter((s) => !used.has(s))
                    .map((s) => ({ copadoStatus: s, rowKey: p.key + '::' + s, valueGid: p.extras[s] || '' })),
                targetOptions,
            };
        });
    }

    get hasProjects() {
        return this.projects.length > 0;
    }

    get asanaFieldOptions() {
        return ((this.state && this.state.catalog) || []).map((e) => ({ value: e.key, label: e.label }));
    }

    get fieldViews() {
        const catalog = new Map(((this.state && this.state.catalog) || []).map((e) => [e.key, e]));
        const compatible = (this.state && this.state.compatibleFields) || {};
        const customFieldOptions = this.customFields.map((f) => ({ value: f.gid, label: `${f.name} (${f.type})` }));
        return this.fields.map((f) => {
            const entry = catalog.get(f.asanaField);
            const isCustom = f.asanaField === CUSTOM_FIELD;
            const compatibleKey = isCustom
                ? f.customFieldType
                    ? `${CUSTOM_FIELD}:${f.customFieldType}`
                    : null
                : f.asanaField;
            const copadoOptions = (compatibleKey && compatible[compatibleKey]) || [];
            const outbound = !entry || entry.outbound;
            const directionOptions = [{ value: 'Inbound', label: 'Asana to Copado' }];
            if (outbound) {
                directionOptions.unshift({ value: 'Bidirectional', label: 'Both ways' });
                directionOptions.push({ value: 'Outbound', label: 'Copado to Asana' });
            }
            // A saved custom field that no loaded project has any more still shows by name.
            const customOptions =
                isCustom && f.customFieldGid && !customFieldOptions.some((o) => o.value === f.customFieldGid)
                    ? [...customFieldOptions, { value: f.customFieldGid, label: f.customFieldName || f.customFieldGid }]
                    : customFieldOptions;
            return {
                ...f,
                isCustom,
                help: entry ? entry.help : '',
                copadoOptions: copadoOptions.map((o) => ({ value: o.value, label: o.label })),
                directionOptions,
                customOptions,
            };
        });
    }

    get hasFields() {
        return this.fields.length > 0;
    }

    // ------------------------------------------------------------------ project edits

    async handleAddProject() {
        if (!this.asanaProjects) {
            this.busy = true;
            try {
                this.asanaProjects = await getAsanaProjects();
            } catch (error) {
                this.toast('Error', reduceError(error), 'error');
                this.busy = false;
                return;
            }
            this.busy = false;
        }
        this.projects = [
            ...this.projects,
            {
                key: key(),
                projectGid: null,
                projectName: null,
                copadoProjectName: null,
                statusSource: FROM_SECTION,
                statusFieldGid: null,
                storyFieldGid: null,
                saved: [],
                extras: {},
                details: null,
                detailsError: null,
                rows: [],
            },
        ];
        this.selectedKey = this.projects[this.projects.length - 1].key;
        this.dirty = true;
    }

    handleSelectProject(event) {
        this.selectedKey = event.currentTarget.dataset.key;
    }

    handleRemoveProject(event) {
        const projectKey = event.target.dataset.key;
        this.projects = this.projects.filter((p) => p.key !== projectKey);
        if (this.selectedKey === projectKey) {
            this.selectedKey = undefined;
        }
        this.dirty = true;
    }

    handleAsanaProjectChange(event) {
        const projectKey = event.target.dataset.key;
        const gid = event.detail.value;
        const option = (this.asanaProjects || []).find((p) => p.value === gid);
        this.update(projectKey, (p) => {
            p.projectGid = gid;
            p.projectName = option ? option.label : gid;
            p.details = null;
            p.rows = [];
            if (!p.copadoProjectName && option) {
                const match = this.state.copadoProjects.find((n) => n.toLowerCase() === option.label.toLowerCase());
                p.copadoProjectName = match || null;
            }
        });
        this.dirty = true;
        this.loadDetails(projectKey, true);
    }

    handleCopadoProjectChange(event) {
        const value = event.detail.value;
        this.update(event.target.dataset.key, (p) => {
            p.copadoProjectName = value;
        });
        this.dirty = true;
    }

    handleSourceChange(event) {
        const value = event.detail.value;
        this.update(event.target.dataset.key, (p) => {
            p.statusSource = value;
            if (value === FROM_SECTION) {
                p.statusFieldGid = null;
            }
            p.rows = buildRows(p, true);
            p.extras = {};
        });
        this.dirty = true;
    }

    handleStatusFieldChange(event) {
        const value = event.detail.value;
        this.update(event.target.dataset.key, (p) => {
            p.statusFieldGid = value;
            p.rows = buildRows(p, true);
            p.extras = {};
        });
        this.dirty = true;
    }

    handleRowStatusChange(event) {
        const { key: projectKey, value: valueGid } = event.target.dataset;
        const status = event.detail.value;
        this.update(projectKey, (p) => {
            const row = p.rows.find((r) => r.valueGid === valueGid);
            row.copadoStatus = status;
            delete p.extras[status];
        });
        this.dirty = true;
    }

    handleRowCompletesChange(event) {
        const { key: projectKey, value: valueGid } = event.target.dataset;
        const checked = event.target.checked;
        this.update(projectKey, (p) => {
            p.rows.find((r) => r.valueGid === valueGid).completesTask = checked;
        });
        this.dirty = true;
    }

    handleExtraChange(event) {
        const { key: projectKey, status } = event.target.dataset;
        const value = event.detail.value;
        this.update(projectKey, (p) => {
            p.extras[status] = value;
        });
        this.dirty = true;
    }

    handleReloadDetails(event) {
        const projectKey = event.target.dataset.key;
        this.update(projectKey, (p) => {
            p.details = null;
            p.detailsError = null;
        });
        this.loadDetails(projectKey, false);
    }

    // ------------------------------------------------------------------ field edits

    handleAddField() {
        this.fields = [
            ...this.fields,
            { key: key(), asanaField: CUSTOM_FIELD, copadoField: null, direction: 'Bidirectional' },
        ];
        this.dirty = true;
    }

    handleRemoveField(event) {
        const fieldKey = event.target.dataset.key;
        this.fields = this.fields.filter((f) => f.key !== fieldKey);
        this.dirty = true;
    }

    updateField(fieldKey, change) {
        this.fields = this.fields.map((f) => (f.key === fieldKey ? change({ ...f }) : f));
        this.dirty = true;
    }

    handleFieldAsanaChange(event) {
        const value = event.detail.value;
        const entry = this.state.catalog.find((e) => e.key === value);
        this.updateField(event.target.dataset.key, (f) => ({
            ...f,
            asanaField: value,
            customFieldGid: null,
            customFieldName: null,
            customFieldType: null,
            copadoField: null,
            direction: entry && !entry.outbound ? 'Inbound' : f.direction,
        }));
    }

    handleFieldCustomChange(event) {
        const gid = event.detail.value;
        const field = this.customFields.find((c) => c.gid === gid);
        this.updateField(event.target.dataset.key, (f) => ({
            ...f,
            customFieldGid: gid,
            customFieldName: field ? field.name : f.customFieldName,
            customFieldType: field ? field.type : f.customFieldType,
            copadoField: field && field.type === f.customFieldType ? f.copadoField : null,
        }));
    }

    handleFieldCopadoChange(event) {
        const value = event.detail.value;
        this.updateField(event.target.dataset.key, (f) => ({ ...f, copadoField: value }));
    }

    handleFieldDirectionChange(event) {
        const value = event.detail.value;
        this.updateField(event.target.dataset.key, (f) => ({ ...f, direction: value }));
    }

    // ------------------------------------------------------------------ save

    handleDiscard() {
        this.dirty = false;
        this.load();
    }

    async handleSave() {
        const pending = this.projects.find((p) => p.projectGid && !p.details);
        if (pending) {
            this.toast('Error', `Wait for ${pending.projectName || 'the project'} to finish loading.`, 'error');
            return;
        }
        this.saving = true;
        this.errors = [];
        try {
            const result = await save({ payloadJson: JSON.stringify(toPayload(this.projects, this.fields)) });
            if (result.errors && result.errors.length) {
                this.errors = result.errors;
                this.saving = false;
                return;
            }
            if (result.prepared && result.prepared.length) {
                this.toast('Success', `Added the "Copado Story" field to ${result.prepared.join(', ')}.`, 'success');
            }
            const status = await this.waitForDeployment(result.jobId);
            if (!status.done) {
                this.toast(
                    'Warning',
                    'The save is still deploying. Refresh in a minute; Recent activity shows when it finished.',
                    'warning',
                );
            } else if (status.success) {
                this.toast('Success', 'Mappings saved.', 'success');
                this.dirty = false;
                await this.load();
                this.dispatchEvent(new CustomEvent('saved'));
            } else {
                this.errors = [status.message || 'The save failed.'];
            }
        } catch (error) {
            this.errors = [reduceError(error)];
        }
        this.saving = false;
    }

    async waitForDeployment(jobId) {
        for (let i = 0; i < POLL_LIMIT; i++) {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            await new Promise((resolve) => setTimeout(resolve, POLL_MS));
            const status = await getSaveStatus({ jobId });
            if (status.done) {
                return status;
            }
        }
        return { done: false };
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
