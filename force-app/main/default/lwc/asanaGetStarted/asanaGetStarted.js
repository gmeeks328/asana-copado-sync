/**
 * The top of the Asana Sync Setup tab: four health tiles (sync, last poll, outbox, instant sync)
 * that read the same on day one and day 100, and setup as a guided path of five stages, with the
 * action that completes each step right in it. Once setup is done, it folds into one line.
 * Server side: AsanaSetupController (and AsanaMappingController.getAsanaProjects for the intake picker).
 */
import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getStatus from '@salesforce/apex/AsanaSetupController.getStatus';
import grantAdminAccessToMe from '@salesforce/apex/AsanaSetupController.grantAdminAccessToMe';
import saveToken from '@salesforce/apex/AsanaSetupController.saveToken';
import connect from '@salesforce/apex/AsanaSetupController.connect';
import getWorkspaces from '@salesforce/apex/AsanaSetupController.getWorkspaces';
import setWorkspace from '@salesforce/apex/AsanaSetupController.setWorkspace';
import setIntakeProject from '@salesforce/apex/AsanaSetupController.setIntakeProject';
import searchUsers from '@salesforce/apex/AsanaSetupController.searchUsers';
import grantUserAccess from '@salesforce/apex/AsanaSetupController.grantUserAccess';
import setSyncEnabled from '@salesforce/apex/AsanaSetupController.setSyncEnabled';
import setSubtaskSync from '@salesforce/apex/AsanaSetupController.setSubtaskSync';
import setPolling from '@salesforce/apex/AsanaSetupController.setPolling';
import setNightlyCheck from '@salesforce/apex/AsanaSetupController.setNightlyCheck';
import runPollNow from '@salesforce/apex/AsanaSetupController.runPollNow';
import runNightlyCheckNow from '@salesforce/apex/AsanaSetupController.runNightlyCheckNow';
import getSites from '@salesforce/apex/AsanaSetupController.getSites';
import enableInstantSync from '@salesforce/apex/AsanaSetupController.enableInstantSync';
import disableInstantSync from '@salesforce/apex/AsanaSetupController.disableInstantSync';
import getAsanaProjects from '@salesforce/apex/AsanaMappingController.getAsanaProjects';

const OFF = 'off';
const NONE = '';

/** The setup stages, in order, and the server's step keys each one holds. */
export const STAGES = [
    {
        key: 'connect',
        label: 'Connect',
        blurb: 'admin access, the Asana account and workspace',
        steps: ['admin', 'connect', 'workspace'],
    },
    { key: 'map', label: 'Map', blurb: 'projects, statuses and fields', steps: ['projects', 'fields'] },
    { key: 'schedule', label: 'Schedule', blurb: 'polling and the nightly check', steps: ['polling', 'nightly'] },
    { key: 'golive', label: 'Go live', blurb: 'sync on, user access', steps: ['syncOn', 'access'] },
    { key: 'extras', label: 'Extras', blurb: 'intake, instant sync', steps: ['intake', 'instant'], optional: true },
];

/** The stage a step belongs to; a step this version doesn't know goes to Extras. */
export function stageOf(stepKey) {
    const stage = STAGES.find((s) => s.steps.includes(stepKey));
    return stage ? stage.key : 'extras';
}

const TILE_ICONS = {
    ok: { name: 'utility:success', variant: 'success' },
    warn: { name: 'utility:warning', variant: 'warning' },
    off: { name: 'utility:clear', variant: '' },
};

export function reduceError(error) {
    if (!error) {
        return 'Unknown error';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || String(error);
}

/** "02:25" -> "02:25:00.000", which is what lightning-input type="time" expects. */
function toTimeValue(hhmm) {
    return hhmm ? hhmm + ':00.000' : undefined;
}

/** "02:25:00.000" -> { hour: 2, minute: 25 }, or null when unparseable. */
export function parseTime(value) {
    const match = /^(\d{1,2}):(\d{2})/.exec(value || '');
    if (!match) {
        return null;
    }
    const hour = Number(match[1]);
    const minute = Number(match[2]);
    return hour > 23 || minute > 59 ? null : { hour, minute };
}

export default class AsanaGetStarted extends LightningElement {
    loading = true;
    busy = false;
    loadError;
    setupOpen = true;
    selectedStage;
    showProblems = false;
    showLogs = false;
    status;
    nightlyTime;
    token = '';
    workspaces;
    intakeProjects;
    sites;
    siteValue;
    userTerm = '';
    userResults;
    selectedUserIds = [];

    connectedCallback() {
        this.load();
    }

    /** Called by the tab after mappings were saved, so the checklist catches up. */
    @api
    refresh() {
        return this.load();
    }

    async load() {
        this.loading = !this.status;
        this.loadError = undefined;
        try {
            this.apply(await getStatus());
        } catch (error) {
            this.loadError = reduceError(error);
        }
        this.loading = false;
    }

    apply(status) {
        const first = !this.status;
        this.status = status;
        this.nightlyTime = toTimeValue(status.nightlyCheckTime) || toTimeValue('02:25');
        if (first) {
            // Once there is nothing left to do, setup is noise, so it starts folded into one line.
            this.setupOpen = !this.allDone;
        }
        this.dispatchEvent(new CustomEvent('statuschange', { detail: { status } }));
    }

    // ------------------------------------------------------------------ derived

    get steps() {
        const steps = this.status ? this.status.steps : [];
        const firstOpen = steps.findIndex((s) => !s.done && !s.optional);
        return steps.map((step, index) => ({
            ...step,
            number: index + 1,
            iconName: step.done ? 'utility:success' : step.optional ? 'utility:info' : 'utility:warning',
            iconVariant: step.done ? 'success' : step.optional ? '' : 'warning',
            itemClass: 'slds-p-vertical_x-small step' + (step.done ? ' step-done' : ''),
            labelClass: step.done ? 'slds-text-color_weak' : 'slds-text-title_bold',
            showDetail: !step.done || index === firstOpen,
            optionalLabel: step.optional ? 'Optional' : '',
            isAdmin: step.key === 'admin' && !step.done,
            isConnect: step.key === 'connect',
            isWorkspace: step.key === 'workspace',
            isMappings: step.key === 'projects' || step.key === 'fields',
            isPolling: step.key === 'polling',
            isNightly: step.key === 'nightly',
            isSyncOn: step.key === 'syncOn',
            isAccess: step.key === 'access',
            isIntake: step.key === 'intake',
            isInstant: step.key === 'instant',
        }));
    }

    get requiredSteps() {
        return this.steps.filter((s) => !s.optional);
    }

    get doneCount() {
        return this.requiredSteps.filter((s) => s.done).length;
    }

    get allDone() {
        return !!this.status && this.doneCount === this.requiredSteps.length;
    }

    get progressLabel() {
        if (!this.status) {
            return '';
        }
        if (!this.allDone) {
            return `${this.doneCount} of ${this.requiredSteps.length} steps done`;
        }
        const skipped = this.steps.filter((s) => s.optional && !s.done).length;
        return skipped ? `Setup complete · ${skipped} optional` : 'Setup complete';
    }

    /** "1 optional" when optional steps were skipped; the folded strip already says "Setup complete". */
    get skippedLabel() {
        const skipped = this.steps.filter((s) => s.optional && !s.done).length;
        return skipped ? `${skipped} optional not set up` : '';
    }

    // ------------------------------------------------------------------ stages

    /** The first stage with a required step left; Extras once only optional ones are. */
    get autoStageKey() {
        const open = this.steps.find((s) => !s.done && !s.optional);
        return open ? stageOf(open.key) : 'extras';
    }

    get currentStageKey() {
        return this.selectedStage || this.autoStageKey;
    }

    get stages() {
        const steps = this.steps;
        const current = this.currentStageKey;
        return STAGES.map((stage, index) => {
            const own = steps.filter((s) => stageOf(s.key) === stage.key);
            const doneCount = own.filter((s) => s.done).length;
            const done = stage.optional
                ? own.length > 0 && doneCount === own.length
                : own.filter((s) => !s.optional).every((s) => s.done);
            const isCurrent = stage.key === current;
            let className = 'acs-stage';
            if (isCurrent) {
                className += ' acs-stage-current';
            } else if (done) {
                className += ' acs-stage-done';
            }
            if (stage.optional) {
                className += ' acs-stage-optional';
            }
            return {
                ...stage,
                number: index + 1,
                done,
                isCurrent,
                ariaCurrent: isCurrent ? 'step' : null,
                className,
                title: `${index + 1} · ${stage.label}${stage.optional ? ' (optional)' : ''}`,
                summary: stage.optional ? `${stage.label} ${doneCount} of ${own.length}` : stage.label,
                summaryIcon: done ? 'utility:check' : stage.optional ? 'utility:add' : 'utility:warning',
            };
        });
    }

    get currentStage() {
        return this.stages.find((s) => s.isCurrent);
    }

    get stageHeading() {
        const stage = this.currentStage;
        return stage ? `Stage ${stage.number} of ${STAGES.length} · ${stage.label}` : '';
    }

    get stageSteps() {
        const key = this.currentStageKey;
        return this.steps.filter((s) => stageOf(s.key) === key);
    }

    get comingUp() {
        const current = this.currentStage;
        return this.stages.filter((s) => current && s.number > current.number && !s.done);
    }

    get hasComingUp() {
        return this.comingUp.length > 0;
    }

    get nextStage() {
        const current = this.currentStage;
        return current ? this.stages[current.number] : undefined;
    }

    get nextStageLabel() {
        return this.nextStage ? `Next: ${this.nextStage.label}` : '';
    }

    get setupClosable() {
        return this.allDone;
    }

    // ------------------------------------------------------------------ health tiles

    get tiles() {
        const st = this.status || {};
        const syncOn = this.syncEnabled;
        const tiles = [];

        tiles.push({
            key: 'sync',
            label: 'Sync',
            value: syncOn ? 'On' : 'Off',
            state: syncOn ? 'ok' : 'off',
            hint: syncOn ? st.connectedAs || 'Connected' : this.allDone ? 'Paused' : 'Turns on in Go live',
            action: syncOn ? 'Pause' : this.allDone ? 'Turn on' : null,
        });

        const nightly = st.nightlyCheckTime ? ` · nightly ${st.nightlyCheckTime}` : '';
        tiles.push({
            key: 'poll',
            label: 'Last poll',
            value: st.lastPoll || 'Never',
            state: st.pollingIntervalMinutes && syncOn ? 'ok' : 'off',
            hint: st.pollingIntervalMinutes ? `Polling ${this.pollingLabel}${nightly}` : 'Set up in Schedule',
            action: syncOn ? 'Poll now' : null,
        });

        const failed = st.outboxFailed || 0;
        const pending = st.outboxPending || 0;
        let outbox;
        if (failed) {
            outbox = { value: `${failed} failed`, state: 'warn', hint: `${pending} waiting`, action: 'Review' };
        } else if (pending) {
            outbox = { value: `${pending} waiting`, state: 'ok', hint: 'Sends with the next sync', action: null };
        } else {
            outbox = { value: '0', state: syncOn ? 'ok' : 'off', hint: 'Nothing waiting', action: null };
        }
        tiles.push({ key: 'outbox', label: 'Outbox', ...outbox });

        if (this.instantOn) {
            tiles.push({
                key: 'instant',
                label: 'Instant sync',
                value: 'On',
                state: this.hasWebhookIssues ? 'warn' : 'ok',
                hint: `${st.webhooksActive} of ${st.webhooksTotal} webhooks working`,
                action: 'Check',
            });
        } else {
            tiles.push({
                key: 'instant',
                label: 'Instant sync',
                value: 'Not set up',
                state: 'optional',
                hint: 'Optional · changes in seconds',
                action: 'Set up',
            });
        }

        return tiles.map((tile) => {
            const icon = TILE_ICONS[tile.state];
            return {
                ...tile,
                className: `acs-tile acs-tile-${tile.state}`,
                // only Pause/Turn on and Poll now change anything; looking is fine for read-only users
                actionDisabled: tile.key === 'sync' || tile.key === 'poll' ? this.disabled : this.busy,
                iconName: icon ? icon.name : null,
                iconVariant: icon ? icon.variant : '',
                iconLabel: tile.state === 'warn' ? 'Needs attention' : tile.state === 'ok' ? 'Working' : 'Off',
            };
        });
    }

    get disabled() {
        return this.busy || !this.status || !this.status.canEdit;
    }

    get readOnly() {
        return this.status && !this.status.canEdit;
    }

    get connectedLabel() {
        return this.status && this.status.connectedAs ? `Connected as ${this.status.connectedAs}` : 'Not connected';
    }

    get tokenSaveDisabled() {
        return this.disabled || !this.token || !this.token.trim();
    }

    get workspaceLabel() {
        return (this.status && (this.status.workspaceName || this.status.workspaceGid)) || 'none';
    }

    get workspaceOptions() {
        return (this.workspaces || []).map((w) => ({ value: w.value, label: w.label }));
    }

    get workspaceValue() {
        return (this.status && this.status.workspaceGid) || undefined;
    }

    get intakeOptions() {
        return [
            { value: NONE, label: 'None' },
            ...(this.intakeProjects || []).map((p) => ({ value: p.value, label: p.label })),
        ];
    }

    get intakeValue() {
        return (this.status && this.status.intakeProjectGid) || NONE;
    }

    get intakeLabel() {
        return (this.status && (this.status.intakeProjectName || this.status.intakeProjectGid)) || 'none';
    }

    get pollingOptions() {
        const intervals = (this.status && this.status.pollingIntervals) || [];
        return [
            { value: OFF, label: 'Off' },
            ...intervals.map((m) => ({ value: String(m), label: m === 60 ? 'Every hour' : `Every ${m} minutes` })),
        ];
    }

    get pollingValue() {
        const minutes = this.status && this.status.pollingIntervalMinutes;
        return minutes ? String(minutes) : OFF;
    }

    get pollingLabel() {
        const minutes = this.status && this.status.pollingIntervalMinutes;
        if (!minutes) {
            return 'off';
        }
        return minutes === 60 ? 'every hour' : `every ${minutes} minutes`;
    }

    get lastPollLabel() {
        return (this.status && this.status.lastPoll) || 'never';
    }

    get outboxLabel() {
        if (!this.status) {
            return '';
        }
        const { outboxPending, outboxFailed } = this.status;
        if (!outboxPending && !outboxFailed) {
            return 'empty';
        }
        return `${outboxPending} waiting, ${outboxFailed} failed`;
    }

    get outboxHasFailures() {
        return !!(this.status && this.status.outboxFailed);
    }

    get problemCount() {
        return this.status && this.status.problems ? this.status.problems.length : 0;
    }

    get problemsLabel() {
        const count = this.problemCount;
        return count === 1 ? '1 thing to check' : `${count} things to check`;
    }

    get syncEnabled() {
        return !!(this.status && this.status.syncEnabled);
    }

    get subtasksEnabled() {
        return !!(this.status && this.status.subtasksEnabled);
    }

    get runDisabled() {
        return this.disabled || !this.syncEnabled;
    }

    get logs() {
        return ((this.status && this.status.recentLogs) || []).map((log) => ({
            ...log,
            storyUrl: log.storyId ? '/' + log.storyId : null,
            statusClass: log.status === 'Error' ? 'slds-text-color_error' : '',
        }));
    }

    get hasLogs() {
        return this.logs.length > 0;
    }

    get logsLabel() {
        return this.showLogs ? 'Hide recent activity' : 'Show recent activity';
    }

    get userRows() {
        return (this.userResults || []).map((u) => ({
            ...u,
            selected: this.selectedUserIds.includes(u.id),
            disabled: u.hasAccess || this.disabled,
            accessLabel: u.hasAccess ? 'Has access' : '',
        }));
    }

    get hasUserResults() {
        return Array.isArray(this.userResults);
    }

    get noUsersFound() {
        return this.hasUserResults && this.userResults.length === 0;
    }

    get grantDisabled() {
        return this.disabled || this.selectedUserIds.length === 0;
    }

    get grantLabel() {
        const n = this.selectedUserIds.length;
        return n ? `Give Asana User to ${n} ${n === 1 ? 'user' : 'users'}` : 'Give Asana User';
    }

    // ------------------------------------------------------------------ actions

    handleStageClick(event) {
        this.selectedStage = event.currentTarget.dataset.key;
        this.setupOpen = true;
    }

    handleNextStage() {
        if (this.nextStage) {
            this.selectedStage = this.nextStage.key;
        }
    }

    handleEditSetup() {
        this.setupOpen = true;
    }

    handleCloseSetup() {
        this.setupOpen = false;
        this.selectedStage = undefined;
    }

    handleShowMappings() {
        this.dispatchEvent(new CustomEvent('showmappings'));
    }

    async handleTileAction(event) {
        const key = event.currentTarget.dataset.key;
        if (key === 'sync') {
            const enabled = !this.syncEnabled;
            await this.run(async () => {
                this.apply(await setSyncEnabled({ enabled }));
                return enabled ? 'Sync is on.' : 'Sync is paused. Nothing moves until you turn it back on.';
            });
        } else if (key === 'poll') {
            await this.handleRunPoll();
        } else if (key === 'outbox') {
            this.showProblems = true;
            this.showLogs = true;
        } else if (key === 'instant') {
            if (this.instantOn) {
                await this.handleRefreshInstant();
            } else {
                this.selectedStage = 'extras';
                this.setupOpen = true;
            }
        }
    }

    handleToggleProblems() {
        this.showProblems = !this.showProblems;
    }

    handleToggleLogs() {
        this.showLogs = !this.showLogs;
    }

    handleRefresh() {
        this.load();
    }

    handleTokenChange(event) {
        this.token = event.target.value;
    }

    handleNightlyTimeChange(event) {
        this.nightlyTime = event.detail.value;
    }

    async handleGrantAdmin() {
        await this.run(async () => {
            this.apply(await grantAdminAccessToMe());
            return 'You now have Asana Sync Admin.';
        });
    }

    async handleSaveToken() {
        const token = this.token.trim();
        await this.run(async () => {
            await saveToken({ token });
            this.token = '';
            const view = await connect();
            await this.load();
            if (!this.status.workspaceGid && view.workspaces && view.workspaces.length > 1) {
                this.workspaces = view.workspaces;
            }
            return `Connected to Asana as ${view.name}.`;
        });
    }

    async handleTestConnection() {
        await this.run(async () => {
            const view = await connect();
            await this.load();
            return `The connection works. Connected as ${view.name}.`;
        });
    }

    async handleLoadWorkspaces() {
        await this.run(async () => {
            this.workspaces = await getWorkspaces();
            return null;
        });
    }

    async handleWorkspaceChange(event) {
        const gid = event.detail.value;
        const match = (this.workspaces || []).find((w) => w.value === gid);
        await this.run(async () => {
            this.apply(await setWorkspace({ workspaceGid: gid, workspaceName: match ? match.label : null }));
            return `Workspace set to ${match ? match.label : gid}.`;
        });
    }

    async handleLoadIntakeProjects() {
        await this.run(async () => {
            this.intakeProjects = await getAsanaProjects();
            return null;
        });
    }

    async handleIntakeChange(event) {
        const gid = event.detail.value;
        const match = (this.intakeProjects || []).find((p) => p.value === gid);
        await this.run(async () => {
            this.apply(await setIntakeProject({ projectGid: gid || null, projectName: match ? match.label : null }));
            return gid ? `Intake project set to ${match ? match.label : gid}.` : 'Intake is off.';
        });
    }

    // ------------------------------------------------------------------ instant sync

    get instantOn() {
        return !!(this.status && this.status.instantSyncSite);
    }

    get instantSummary() {
        const st = this.status || {};
        const ring = st.lastRing ? ` Last change from Asana: ${st.lastRing}.` : '';
        return `On through ${st.instantSyncUrl}: ${st.webhooksActive} of ${st.webhooksTotal} project webhooks working.${ring}`;
    }

    get webhookIssues() {
        return (this.status && this.status.webhookIssues) || [];
    }

    get hasWebhookIssues() {
        return this.webhookIssues.length > 0;
    }

    get siteOptions() {
        return (this.sites || []).map((s) => ({ value: s.value, label: s.label }));
    }

    get noSites() {
        return Array.isArray(this.sites) && this.sites.length === 0;
    }

    get enableInstantDisabled() {
        return this.disabled || !this.siteValue;
    }

    async handleLoadSites() {
        await this.run(async () => {
            this.sites = await getSites();
            if (this.sites.length === 1) {
                this.siteValue = this.sites[0].value;
            }
            return null;
        });
    }

    handleSiteChange(event) {
        this.siteValue = event.detail.value;
    }

    async handleEnableInstant() {
        await this.run(async () => {
            this.apply(await enableInstantSync({ siteName: this.siteValue }));
            return 'Instant sync is turning on: the Asana webhooks register in the background. Refresh in a few seconds to see them.';
        });
    }

    async handleDisableInstant() {
        await this.run(async () => {
            this.apply(await disableInstantSync());
            return 'Instant sync is off. Asana changes arrive with the scheduled poll.';
        });
    }

    async handleRefreshInstant() {
        await this.run(async () => {
            this.apply(await getStatus());
            return null;
        });
    }

    handleUserTermChange(event) {
        this.userTerm = event.target.value;
    }

    handleUserTermKeyUp(event) {
        if (event.key === 'Enter') {
            this.handleSearchUsers();
        }
    }

    async handleSearchUsers() {
        await this.run(async () => {
            this.userResults = await searchUsers({ term: this.userTerm });
            this.selectedUserIds = [];
            return null;
        });
    }

    handleUserSelect(event) {
        const id = event.target.dataset.id;
        const others = this.selectedUserIds.filter((x) => x !== id);
        this.selectedUserIds = event.target.checked ? [...others, id] : others;
    }

    async handleGrantUsers() {
        const userIds = [...this.selectedUserIds];
        await this.run(async () => {
            const assigned = await grantUserAccess({ userIds });
            this.userResults = await searchUsers({ term: this.userTerm });
            this.selectedUserIds = [];
            await this.load();
            return assigned === 1 ? 'Asana User given to 1 user.' : `Asana User given to ${assigned} users.`;
        });
    }

    async handleSyncToggle(event) {
        const enabled = event.target.checked;
        await this.run(async () => {
            this.apply(await setSyncEnabled({ enabled }));
            return enabled ? 'Sync is on.' : 'Sync is off.';
        });
    }

    async handleSubtaskToggle(event) {
        const enabled = event.target.checked;
        await this.run(async () => {
            this.apply(await setSubtaskSync({ enabled }));
            return enabled ? 'Subtasks now sync with Copado tasks.' : 'Subtasks no longer sync.';
        });
    }

    async handlePollingChange(event) {
        const value = event.detail.value;
        const minutes = value === OFF ? null : Number(value);
        await this.run(async () => {
            this.apply(await setPolling({ intervalMinutes: minutes }));
            return minutes ? `Polling Asana ${this.pollingLabel}.` : 'Polling is off.';
        });
    }

    async handleScheduleNightly() {
        const time = parseTime(this.nightlyTime);
        if (!time) {
            this.toast('Error', 'Pick a time first.', 'error');
            return;
        }
        await this.run(async () => {
            this.apply(await setNightlyCheck({ hour: time.hour, minute: time.minute }));
            return `Nightly check scheduled for ${this.status.nightlyCheckTime}.`;
        });
    }

    async handleUnscheduleNightly() {
        await this.run(async () => {
            this.apply(await setNightlyCheck({ hour: null, minute: null }));
            return 'The nightly check is off.';
        });
    }

    async handleRunPoll() {
        await this.run(async () => {
            await runPollNow();
            return 'A sync has started. It runs in the background; Refresh shows its results.';
        });
    }

    async handleRunNightly() {
        await this.run(async () => {
            await runNightlyCheckNow();
            return 'The nightly check has started. It runs in the background.';
        });
    }

    /**
     * Runs one action: shows the spinner and turns a thrown Apex error into a toast. `action`
     * returns the message to show when it worked (or nothing).
     */
    async run(action) {
        this.busy = true;
        try {
            const message = await action();
            if (message) {
                this.toast('Success', message, 'success');
            }
        } catch (error) {
            this.toast('Error', reduceError(error), 'error');
        }
        this.busy = false;
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
