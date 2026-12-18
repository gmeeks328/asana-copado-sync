# Asana Copado Sync: admin guide

This guide is for the Salesforce admin who installs and supports the sync. For installation, start
with [INSTALL.md](INSTALL.md). For what Copado users see, read [USER-GUIDE.md](USER-GUIDE.md).

## How the sync works

```
Asana ── poll (tasks modified since the last poll) ─────────────▶ Copado user stories
      ◀─ outbox (changed Copado fields, sent right away or at the next poll) ─┘
nightly check: re-reads every task, repairs drift in both directions, clears old log rows
optional instant sync: an Asana webhook starts the poll the moment a project changes
```

- **Asana to Copado.** On each poll the sync reads the tasks modified since the last poll in every
  mapped Asana project (and the intake project, if you use one). Each linked task updates its user
  story; each new task creates a story in the mapped Copado project. Only mapped fields are written,
  and only when they changed. The first poll reads every task, which is the initial import.
- **Copado to Asana.** Saving a user story records which mapped fields changed in an outbox, in the
  same transaction, so a change is never lost. For users with **Asana User** or **Asana Sync Admin**,
  the change is sent within seconds. Changes by anyone else (including Copado's own automation and
  flows) are sent at the next poll. Failed sends are retried with growing pauses (15 minutes, then
  30, then 60, up to 12 hours apart) and parked as **Failed** after 8 attempts (about 28 hours).
- **Linking.** Every synced task gets the story number and status in its **Copado Story** field, and
  a link to the story as an attachment. A task whose **Copado Story** field names an existing,
  unlinked story is linked to it instead of creating a duplicate.
- **Nightly check.** Reads every task of every mapped project, applies anything the polls missed,
  queues Copado values that never reached Asana, reports linked stories whose task left its project
  (it never deletes anything), and deletes sync log rows older than the retention period (30 days by
  default; *Log Retention Days* in Asana Integration Settings).

With **Subtasks ↔ Copado tasks** switched on, each linked story's first-level Asana subtasks also
sync with its Copado user story tasks: see [Subtasks](#subtasks). Single-select fields mapped to
**Sprint** or **Release** keep Copado's sprints and releases in step with their options: see
[Sprints and releases](#sprints-and-releases).

With [instant sync](#instant-sync-optional) on, Asana changes reach Copado within seconds instead
of at the next poll.

Polling and the nightly check run as the admin who scheduled them. If that user is deactivated, the
jobs stop: schedule them again from the tab as another admin.

## Mappings

All mappings are edited in **Asana Sync Setup** → **Mappings** and saved as custom metadata records
(`Asana Project Mapping`, `Asana Status Mapping`, `Asana Field Mapping`). Because they are metadata,
you can promote them from a sandbox to production with Copado like any other change.

### Projects and statuses

Each mapped Asana project names its Copado project, and where the status comes from:

- **Sections** (the default): each section of the Asana project means one Copado status.
- **A single-select field**: each option of a single-select custom field means one Copado status.
  Use this when the project's sections mean something else (for example, teams).

For each section (or option):

- **Copado status** is the status a story gets when its task is there. Leave it at *(not mapped)*
  and tasks there keep their story's current status.
- **Marks the task complete**: when a story reaches this status, the task is completed in Asana.
  A task completed in Asana gives its story this status.

When a story's status changes in Copado, its task moves to the first section mapped to that status.
**Other Copado statuses** (folded under the table) says where the remaining statuses send the task.
For example, *Ready for Testing* and *Testing In Progress* can both send the task to *Review*. A
finer Copado status is never overwritten by the poll: a story in *Testing In Progress* whose task sits
in *Review* keeps its status. The same goes for a status that sends the task nowhere: the story's
status changes only when someone changes the task's status in Asana (another section, field value or
completion), not when the task is edited in other ways.

### Fields

Each field mapping has a direction:

| Direction | Meaning |
|---|---|
| Both ways | Changes on either side are copied to the other. |
| Asana to Copado | Asana is the source. Copado edits are overwritten at the next change in Asana. |
| Copado to Asana | Copado is the source. Asana edits are not copied back. |

The Copado field list only offers fields that can hold the Asana value. Notes:

- **Description** maps to a rich text field (Functional Specifications by default). Formatting
  (bold, italics, lists, links) survives in both directions; anything Asana cannot show is simplified.
- **Assignee** maps to a user lookup (Developer by default). People are matched by email address,
  so a Copado user and their Asana account must share an email.
- **Custom fields** of type text, number, single-select, multi-select, date and people can be
  mapped. Single-select options are matched by name to picklist values. A single-select field can
  also map to the story's **Sprint** or **Release**: see [Sprints and releases](#sprints-and-releases).
- **Status** is mapped once, as a field mapping; its values come from the project's status table.

### Saving

Saving does two things: it adds the **Copado Story** text field to every newly mapped Asana project
(the sync user must be allowed to edit the project), and it deploys the mapping records. The
deployment finishes in a few seconds; **Show recent activity** records it.

> **Managed package installs:** saving deploys metadata from Apex. If the package is installed as a
> managed package that is not AppExchange-certified, switch on **Setup** → **Apex Settings** →
> **Deploy Metadata from Non-Certified Package Versions via Apex** first.

Removing a project or field mapping deactivates its record rather than deleting it (custom metadata
cannot be deleted from Apex). Removed records are ignored by the sync.

## Permission sets

| Permission set | For | Gives |
|---|---|---|
| **Asana Sync Admin** | Admins who set up and support the sync | The setup tab, the Asana credential, the sync log and outbox, edit access to the story's Asana fields. Their changes are sent right away. |
| **Asana User** | Copado users who work with Asana | Use of the Asana credential (they never see the token): their changes are sent right away. The Asana panel, Sync now and Send to Asana. |
| **Asana Viewer** | Anyone else who should see the Asana link | The Asana panel and sync history, read-only. Their changes reach Asana at the next poll. |
| **Asana Sync Automation** | The Automated Process user (given by instant sync) | Use of the Asana credential, for the polls instant sync starts. Nothing else. |
| **Asana Webhook Guest** | The instant sync Site's guest user (given by instant sync) | Calling the webhook receiver and publishing its event. No record access. |

Users without any of these can still edit stories: their changes reach Asana at the next poll.

## Subtasks

Switch on **Subtasks ↔ Copado tasks** under **Sync enabled** in the **Go live** stage of **Asana Sync
Setup**. It is off by
default. From then on, the first-level subtasks of every linked story's Asana task stay in step with
that story's Copado **user story tasks**:

| Asana subtask | Copado user story task |
|---|---|
| Name | Subject |
| Description | Comments (plain text) |
| Completed | Status: completing the subtask sets *Completed*. Reopening it turns *Completed* back into *Not Started* and keeps any other status (*In Progress*, *Waiting on someone else*, *Deferred*). Copado's *Completed* completes the subtask; every other status leaves it open. |

- **Both ways, both directions of creation.** A new subtask becomes a Copado task at the next poll.
  A new Copado task on a linked story becomes a subtask within seconds (for users with Asana User),
  or at the next poll. Copado tasks that existed before their story was linked, or before you
  switched subtasks on, are sent when the story is linked or at the next nightly check. A subtask
  and a never-linked Copado task with the same name are linked to each other, not duplicated.
- **How changes are found.** Editing a subtask does not change its parent task, so the poll also
  reads each project's Asana **events** feed and re-reads the subtasks of only the stories it names.
  The feed's position is kept per project in **Asana Project State** records, which the sync creates
  and updates; leave them be. On the very first poll, or if the sync was paused long enough for
  Asana's feed to expire (about a day), the feed starts again from now and the log says so: edits
  made in between are picked up by the nightly check.
- **Deleting.** The sync never deletes Copado data. A subtask deleted in Asana (or moved under
  another task) leaves its Copado task in place, unlinked, with a log row; it is not re-created in
  Asana. Deleting a Copado task does not delete its subtask.
- **Depth.** Only first-level subtasks sync. Subtasks of subtasks are ignored.
- **Assignee and hours** are not synced: Copado user story tasks have no user field, and Asana
  subtasks have no hours.
- Every action is logged on the Copado task (**Asana Sync Logs** related list) and in **Show recent
  activity**. Turning subtasks off stops all of it; queued subtask changes are dropped.

## Sprints and releases

Copado plans work in sprints and releases. In Asana, give the project a single-select field for each
(for example **Sprint** and **Release**), then in **Mappings** → **Fields** map the field to the
story's *Sprint* or *Release*. The Copado field list marks them *each option is a Copado sprint*
(or *release*). From then on, every option of the field stands for one Copado record in the story's
Copado project:

- **Picking an option** on a task sets the story's Sprint (or Release) at the next poll. The record is
  the one linked to that option in the story's Copado project; else a record there with the same name
  (case ignored), which is now linked; else a new record with the option's name. Clearing the field
  clears the story's lookup.
- **A new Copado sprint or release** in a Copado project mapped to Asana adds an option to the field
  within seconds (for users with Asana User), or at the next poll. If the field already has an option
  of that name, even a disabled one, the record takes it (and enables it) instead.
- **Setting a story's Sprint or Release** in Copado sets the task's field. A record that has no option
  yet gets one first.
- **Renaming** a record in Copado renames its option. Renaming an option in Asana renames its records
  at the **nightly check**: Asana does not mark tasks as changed when an option is renamed, so the poll
  cannot see it.
- **Only names travel.** Dates, status, version, release links and capacity stay Copado's. Removing or
  disabling an option in Asana never deletes a Copado record.
- The nightly check also links records to options of the same name and queues records that have no
  option yet, so sprints that existed before the mapping appear in Asana after one night.

Things to know:

- **One option per name.** Asana refuses two options with the same name in one field. Two Copado
  projects whose Asana projects share one field (a field from the workspace library) share its
  options: a "Sprint 1" in each project stands behind the same option, and renaming it renames both.
  Use a field that belongs to the one project (create it from the project, not the library) to keep
  them apart.
- **Renaming to a taken name** is refused by Asana. The log says so, and the rename is not retried
  until the record changes again.
- A story without a Copado project cannot get a sprint from Asana; the log notes it.
- Sprint and release actions are logged in **Show recent activity**; their log rows name the record
  rather than a story.

## Sending stories to Asana (intake)

Stories usually start in Asana. To let Copado users create the Asana task for a story that started in
Copado, use Asana's own Salesforce integration, *Salesforce in Asana*, with one rule. The sync then
links the new task to its story and moves it to the right project.

1. **Create an intake project** in Asana, for example *Copado Intake*. Add the sync user as a member.
2. In **Asana Sync Setup**, step **Create Asana tasks from Copado**, choose that project. The sync
   adds the **Copado Story** field to it.
3. In the intake project, open **Customize** → **Rules** → **Add rule** → **Create custom rule**.
4. **Trigger:** choose **Salesforce**, connect your Salesforce org if asked, and pick the
   *User Story* object (`copado__User_Story__c`), triggered when a record is updated, with the
   condition **Asana Intake** equals **Send to Asana**.
5. **Action:** **Create task** in this project. Start the task name with the story number:
   `{Name} {User Story Title}` (insert the Salesforce field values from the variable picker). If the
   action lets you set custom fields, also set **Copado Story** to `{Name}`.
6. Give the rule a name and **Publish** it.

To use it, a user opens a story and chooses **Send to Asana** on the Asana panel (or sets *Asana
Intake* to *Send to Asana*). The rule creates the task. At the next poll, the sync:

- finds the story named at the start of the task name (or in **Copado Story**),
- links the task and sets *Asana Intake* to **Linked**,
- moves the task to the Asana project mapped to the story's Copado project (if none is mapped, the
  task stays in the intake project), and empties the intake project's **Copado Story**, so the moved
  task shows only its new project's **Copado Story**, and
- writes the story's mapped fields to the task.

A story is never linked to two tasks. If the rule ever creates a second task for an already-linked
story, the sync skips it, logs why, and you can delete it in Asana.

The Asana panel offers **Send to Asana** only when an intake project is chosen and the user can edit
*Asana Intake* (Asana User or Asana Sync Admin).

## Instant sync (optional)

Without it, Asana changes reach Copado at the next poll (every few minutes). With **instant sync**,
Asana tells Salesforce the moment a synced project changes, and the change is in Copado within
seconds (in testing, 4 to 10 seconds from an edit in Asana to the story).

```
Asana webhook ─▶ Salesforce Site (public URL) ─▶ "a project changed" event ─▶ poll now ─▶ Copado
```

It needs a **Salesforce Site**: a public URL Asana can call. Some security teams prefer not to add
one, which is why instant sync is optional; everything else works the same without it.

### What the Site can do

Very little, by design. The Site's guest user gets the **Asana Webhook Guest** permission set,
which allows exactly two things: calling the webhook receiver, and publishing the internal
*Asana Webhook* event. It cannot read or change any record.

- **A call is only a doorbell.** The receiver never applies what the call says. It only starts a
  poll, which reads Asana through the normal credential and applies changes exactly as a scheduled
  poll does. A forged call can at most make the sync poll early.
- **Calls are signed.** When a webhook is registered, Asana and Salesforce agree on a secret (Asana's
  handshake). Every later call carries a signature made with that secret; calls with a missing or
  wrong signature are refused (401) and start nothing. The secret is stored in a field no user can
  see, and is only accepted during the 10 minutes after the sync registers the webhook.
- **Only synced projects.** A call for any other project is refused (410, which also tells Asana to
  drop that webhook).

The poll a ring starts runs as Salesforce's **Automated Process** user, which gets the **Asana
Sync Automation** permission set: use of the Asana credential and nothing else.

### Turning it on

1. Create a Site: **Setup → Sites**. If Salesforce asks, register a Sites domain first. Then
   **New**: any label (for example *Asana Webhooks*), any active home page (the default is fine), and
   **Active** checked. You don't need to change anything else, and you don't need to give the guest
   user any access yourself.
2. In **Asana Sync Setup** → **Extras** → **Instant sync** (or **Set up** on the **Instant sync** tile), choose **Set up instant sync**, pick
   the Site, and choose **Turn on instant sync**. The sync gives the two users their permission
   sets and registers one Asana webhook per synced project (the intake project included). This
   takes a few seconds; **Refresh** shows the result: *N of N project webhooks working*.
3. Keep polling scheduled. It is the safety net for anything a webhook misses. You can make it less
   frequent (every 30 or 60 minutes) once instant sync works.

Mapping a new project or removing one needs nothing extra: the nightly check adds or removes its
webhook.

### Health and repair

Asana deactivates a webhook that keeps failing, and deletes it after about a day of failures. The
**nightly check** looks at every webhook and re-registers any that are missing or inactive, logging
what it did. The **Instant sync** tile shows how many webhooks are working (amber when one is not), and
the **Extras** stage names any that are not and shows
when Asana last rang.

Polls never overlap, whatever starts them (a ring, the schedule or **Run a sync now**): a second one
waits until the first has finished, and a ring during a poll makes it poll once more at the end.

### Turning it off

**Instant sync** → **Turn off** deletes the webhooks in Asana and clears the Site from the settings.
The Site and its guest user stay; delete the Site in **Setup → Sites** if nothing else uses it.

## Troubleshooting

- **Asana Sync Setup** → *things to check* lists configuration problems: a mapped Copado field that no
  longer exists, a missing workspace, polling not scheduled, and so on.
- **Show recent activity** in the tab, and the **Asana Sync Logs** records, show every sync action
  and error. Errors name the task and story.
- **The outbox** (*Asana Outbox* records) holds Copado changes waiting to be sent. *Failed* rows have
  given up; their *Last Error* says why. **Sync now** on the story's Asana panel, or any new change
  to the story, tries again.
- **A Copado status change did not move the task:** the status may not be mapped to a section for
  that project (see *Other Copado statuses*), or the editing user has no Asana User and the next
  poll has not run yet.
- **A new Asana task did not create a story:** check that its project is mapped, that its Copado
  project still exists, and that the sync user is a member of the Asana project.
- **"Asana did not accept the token"** (or every call fails with 401): first check **Setup → Named
  Credentials → Asana API**. *Generate Authorization Header* must be **off** and *Allow Formulas in
  HTTP Header* must be **on**. The token travels in a formula header that Salesforce only fills in
  with those two settings. The package ships them this way, and **Asana Sync Setup** flags it if either
  one is changed. If both are right, the token was cut short, revoked, or its Asana user
  deactivated: create a new token and save it again in step 2.
- **"We couldn't access the credential"**: the running user lacks Asana Sync Admin or Asana User.
- **A sprint renamed in Asana kept its old name in Copado:** the nightly check applies option
  renames. Run it from the tab, or wait for the night.
- **Instant sync shows a webhook that is not working:** Asana must be able to reach the Site. Check
  that the Site is active and its guest user is active, then choose **Turn off** and turn it on
  again, or wait for the nightly check. A webhook stuck at *Registering* means Asana's handshake did
  not arrive within 10 minutes.
- **A subtask edit did not reach Copado:** check that **Subtasks ↔ Copado tasks** is on and the
  story is linked. If the log says the change feed *was restarted*, the nightly check applies edits
  from the gap.

Record-triggered flows that change a story's status (Copado ships several) are ordinary Copado
changes: the sync sends them to Asana like any edit.

## Data and privacy

- Only mapped fields leave Salesforce, and only to Asana (`app.asana.com`) through the **Asana_API**
  named credential. The sync also writes the story number, status and a link to the story into Asana.
- The Asana token is stored encrypted in the **Asana** external credential. No user can read it back,
  including admins. Users get access to it through the permission sets.
- With instant sync on, the Site exposes one endpoint, the webhook receiver. It accepts only signed
  calls about synced projects and only ever starts a poll (see
  [What the Site can do](#what-the-site-can-do)).
- The sync log stores task and story identifiers and short messages, and is cleared after the
  retention period.
- Nothing in the package names your org, your users or your Asana workspace: those live in your org's
  settings and mapping records, created from the setup tab.
