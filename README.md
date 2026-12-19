# asana-copado-sync

Two-way sync between **Asana** tasks and **Copado** user stories, installable in any Salesforce org
that runs Copado. It is configured entirely from one Salesforce tab, **Asana Sync Setup**, so installing it
takes clicks, not a command line.

- **Asana → Copado:** tasks in the mapped Asana projects become user stories in the matching Copado
  projects. Title, description, status (a section or a single-select field), assignee and any
  mapped custom field all sync. Polling runs every few minutes, and a nightly check repairs
  anything a poll missed.
- **Instant sync** (optional): Asana webhooks bring Asana changes into Copado within seconds,
  through a Salesforce Site that can only ring the sync (signed calls, no record access). Polling
  stays as the safety net.
- **Copado → Asana:** story edits reach the task within seconds. The task also gets a
  **Copado Story** field (story number and status) and a link back to the story.
- **Stories that start in Copado:** "Send to Asana" works with Asana's own Salesforce rule. The
  sync adopts the task the rule creates, with no duplicates.
- **Subtasks ↔ Copado user story tasks** (optional): first-level subtasks and the stories' Copado
  tasks sync both ways, including new ones on either side. Changes are found through the Asana
  Events API, and the nightly check repairs anything missed.
- **Sprints and releases** (optional): an Asana single-select field mapped to the story's Sprint
  or Release makes each option a Copado record. Options and records are created and renamed both
  ways, and picking an option sets the story's lookup.
- **On every user story:** an **Asana Links** card links straight to the task and lists the
  story's User Story Tasks, each linked to Copado and to its Asana subtask, with **New task**; an
  **Asana** panel shows the linked task, the sync state and the history, with
  **Sync now** and **Send to Asana** buttons.

## Documentation

| Guide | For |
|---|---|
| [docs/INSTALL.md](docs/INSTALL.md) | Installing and connecting it (about 15 minutes) |
| [docs/ADMIN-GUIDE.md](docs/ADMIN-GUIDE.md) | How it works, mappings, permission sets, the intake rule, troubleshooting, data and privacy |
| [docs/USER-GUIDE.md](docs/USER-GUIDE.md) | Everyday use in Asana and in Copado |
| [docs/PACKAGING.md](docs/PACKAGING.md) | Building, testing and promoting package versions; customizing and upgrading |

## Repository layout

```
force-app/main/default/   Salesforce metadata: Apex, LWC, objects, permission sets, credentials, tab
docs/                     Install, admin and user guides
scripts/                  Contract check against live Asana, privacy guard
config/                   Scratch org definition
```

Everything is in one package directory, **Asana Copado Sync**, which depends only on Copado
(Copado Deployer). It works with or without Copado Connect.

## Development

Prerequisites: Node 18+ and the Salesforce CLI (`sf`). Then run:

```bash
npm ci
```

| Command | What it does |
|---|---|
| `npm run lint` | Checks Prettier formatting of the Apex and the LWC code |
| `npm run format` | Applies Prettier formatting |
| `npm run test:lwc` | Runs the LWC Jest tests |
| `npm run check:privacy` | Fails when names, emails, org ids, My Domain hosts or real Asana gids appear in anything that ships |
| `npm run verify:api -- --project <gid>` | Contract check against live Asana. It writes only to the project you name, which must be private |

`verify:api` reads the Asana token from `ASANA_TOKEN`, either in the environment or in a git-ignored
`.env` file. For the privacy guard, you can list extra private strings (your own names, hosts or
gids), one per line, in a git-ignored `.privacy-denylist` file.

To deploy to a sandbox and run every Apex test that ships with the sync (add `--dry-run` to only
validate):

```bash
scripts/deploy.sh <alias>
```

The Apex tests make no real callouts and don't depend on org data. While polling or the nightly
check is scheduled, Salesforce refuses to redeploy the two scheduler classes (`AsanaPollSchedule`,
`AsanaNightlyCheckSchedule`), even when they haven't changed. The script then leaves them out;
nothing else depends on them being redeployed.

To build a package version from the Dev Hub that owns the package, and to promote it once it is
verified (see [docs/PACKAGING.md](docs/PACKAGING.md)):

```bash
scripts/release.sh <dev hub alias>
```

```bash
scripts/release.sh <dev hub alias> --promote <04t version id>
```

## Status

Phase 1 (tasks ↔ user stories, the setup tab, the story panel and the docs), Phase 2 (subtasks ↔
user story tasks) and Phase 3 (single-select fields ↔ sprints and releases) are built, their tests
pass, and each has been checked end to end in a sandbox. Version **0.3.1** (the redesigned Setup
tab: health tiles, guided setup stages and a split-view mapping editor, on top of 0.2.0's instant
sync and Asana Links card; 0.3.1 fixes the setup stages' layout inside Lightning) is released
as an unlocked package (no namespace, Copado Deployer 27.26 or later): install links are in
[docs/INSTALL.md](docs/INSTALL.md#1-install-the-package). It upgrades 0.1.0, 0.2.0 and 0.3.0 in
place.

Possible next steps:

- **Epics.** Copado epics have auto-numbered names, so they need a different design.
- **Instant sync without a Site.** Copado's own event relay, which Copado Connect uses for Jira
  webhooks, could replace the Site if it can answer Asana's webhook handshake. That is not confirmed
  yet; the receiver would stay the same, with the relay's events ringing the sync instead of the
  Site.
