# Installing the Asana Copado Sync

The Asana Copado Sync keeps Asana tasks and Copado user stories in step, in both directions. Tasks in
the Asana projects you choose become user stories in the matching Copado projects. Changes on either
side reach the other: title, description, status, assignee and any field you map.

Installing it takes about 15 minutes and needs no command line. Everything is set up from one tab,
**Asana Sync Setup**, which walks you through it in five stages.

## Before you start

You need:

- **Copado** (Copado Deployer) **27.26 or later** installed in the org, with at least one Copado
  project.
- A **Salesforce admin** with *Customize Application* and *Modify All Data* (the System
  Administrator profile has both).
- An **Asana user for the sync**, with a personal access token. A dedicated user (for example
  "Copado Sync") is best: its name appears on every change the sync makes in Asana. It must be a
  member of each Asana project you sync.
- An **Asana plan with custom fields** (Asana's paid plans): the sync keeps the story number in a
  custom field on each task. The optional intake rule also needs Asana's Salesforce integration.

To create the token, sign in to Asana as that user, then open the profile picture menu →
**Settings** → **Apps** → **Developer apps** (or **View developer console**) → **Create new token**.
Copy it: Asana shows it once.

## 1. Install the package

Log into the org as an admin, open the install link and choose **Install for Admins Only**. You give
users access later, from the tab.

| Org | Install link (version 0.2.0) |
|---|---|
| Production or Developer Edition | https://login.salesforce.com/packaging/installPackage.apexp?p0=04tgL000000plxlQAA |
| Sandbox | https://test.salesforce.com/packaging/installPackage.apexp?p0=04tgL000000plxlQAA |

It is an **unlocked package**: every component can be seen and changed in your org.

- **Upgrading:** open the link of the newer version and install it over the old one. Your settings,
  mappings, Asana token, schedules and sync history stay. Upgrading replaces the package's own
  components with the new version's, so changes made directly to them are lost; add your own
  components alongside instead (see [Packaging](PACKAGING.md#what-customers-should-know-about-customizing)).
  If the install stops because scheduled Apex jobs are pending, set polling and the nightly check
  to **Off** on the Asana Sync Setup tab, install, then schedule them again.
- **Installing from source** instead: from a checkout of the repository, run
  `sf project deploy start --source-dir force-app --target-org <your org>`. The result is the same,
  without upgrades by link.

## 2. Follow the setup stages

Open the **App Launcher**, search for **Asana Sync Setup** and open it. At the top, four tiles show
the sync's health: **Sync**, **Last poll**, **Outbox** and **Instant sync**. Below them, **Setup**
walks you through five stages: **Connect** (steps 1–3), **Map** (4–5), **Schedule** (6–7), **Go
live** (8–9) and the optional **Extras** (10–11). It opens on the first stage with work left; click
any stage to jump to it. Each step has its own button or picker, so you never leave the tab.

1. **Give yourself Asana Sync Admin.** One click. It lets your session use the Asana credential.
2. **Connect Asana.** Paste the token and choose **Save and connect**. The token is stored encrypted
   in the *Asana* external credential and never shown again. The panel then shows whom Asana
   recognized.
3. **Choose the Asana workspace.** This is picked for you if the token reaches only one.
4. **Map Asana projects to Copado projects.** **Go to mappings** scrolls down to **Mappings**. Choose
   **Add Asana project**, pick the project, then its Copado project. The project list on the left
   marks any project that still needs something; the selected project's statuses are on the right. Each section of the Asana project gets a
   suggested Copado status; adjust the suggestions as needed.
5. **Choose the fields to sync.** Task name, description, status and assignee are suggested. Add any
   Asana custom field you want. Then choose **Save**. Saving adds a **Copado Story** text field to
   each mapped Asana project (the sync writes the story number there) and stores the mappings as
   custom metadata. Saving takes a few seconds.
6. **Poll Asana on a schedule.** Every 15 minutes is a good default. Polling runs as you.
7. **Schedule the nightly check.** It repairs anything the regular sync missed, in both directions.
8. **Turn the sync on.** Then choose **Run a sync now** for the first import. It reads every task in
   the mapped projects; **Show recent activity** shows what it did. Below **Sync enabled**,
   **Subtasks ↔ Copado tasks** (off by default) also syncs Asana subtasks with the stories' Copado
   tasks: see *Subtasks* in the [admin guide](ADMIN-GUIDE.md#subtasks).
   To sync Copado sprints and releases, give the Asana project a single-select field for each and
   map it to the story's *Sprint* or *Release* in step 5: see *Sprints and releases* in the
   [admin guide](ADMIN-GUIDE.md#sprints-and-releases).
9. *(Optional, recommended)* **Give Copado users Asana User.** Search for users and select them. Their
   changes then reach Asana within seconds instead of at the next poll, and they get the Asana panel
   on user stories.
10. *(Optional)* **Create Asana tasks from Copado.** See *Sending stories to Asana* in the
    [admin guide](ADMIN-GUIDE.md#sending-stories-to-asana-intake).
11. *(Optional)* **Instant sync.** Asana changes then reach Copado within seconds instead of at the
    next poll. It needs a Salesforce Site (**Setup → Sites**, a few clicks); then pick the Site and
    choose **Turn on instant sync**. See *Instant sync* in the
    [admin guide](ADMIN-GUIDE.md#instant-sync-optional), which also explains what the Site can and
    cannot do.

When every required step is done, Setup folds into one green **Setup complete** line. Click a
stage in it, or **Edit setup**, to open it again.

## 3. Add the Asana cards to the user story page

1. Open any user story, then the gear menu → **Edit Page**.
2. Drag the components (under *Custom*) onto the page, for example into the sidebar:
   - **Asana Links**: a quick link to the story's Asana task, and the story's User Story Tasks
     with links to each one in Copado and in Asana, plus **New task**.
   - **Asana**: the full panel, with the linked task, when it last synced, anything waiting to be
     sent and the story's sync history, plus **Sync now**, and **Send to Asana** for stories
     without a task.

   Use either or both. Many teams put **Asana Links** at the top of the sidebar for everyone and
   the **Asana** panel lower down.
3. **Save**, and activate the page if asked.

## Checking that it works

- Move a task to another section in Asana. Within one polling interval (or within seconds, with
  instant sync), the story's status changes.
- Change a story's status in Copado. Within seconds (or at the next poll, for users without Asana
  User), the task moves to the mapped section.
- **Asana Sync Setup** → **Show recent activity** lists every sync action, and *things to check*
  names any configuration problem. The **Outbox** tile turns amber when a change failed to send;
  its **Review** link opens both lists.

## Turning it off or removing it

- **Pause:** switch **Sync enabled** off. Nothing is read from or written to Asana. Copado changes
  wait in the outbox and are sent when you switch it back on.
- **Remove:** turn off instant sync if it is on, set polling to **Off**, turn off the nightly check,
  then uninstall the package. The
  Asana tasks and the **Copado Story** fields stay in Asana.
