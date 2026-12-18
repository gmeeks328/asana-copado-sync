# Asana Copado Sync: user guide

Your team plans work in Asana and delivers it with Copado. The Asana Copado Sync keeps the two in
step, so you can work in whichever tool suits the moment.

## What stays in sync

Each task in a synced Asana project has a Copado user story, and the two share:

- **Title** and **description** (formatting included),
- **Status**: the task's section (or status field) and the story's status move together,
- **Assignee** and **Developer** (matched by email address),
- any other fields your admin mapped.

A change on either side reaches the other: from Copado usually within seconds, from Asana within a
few minutes (at the next scheduled sync), or within seconds if your admin turned on instant sync.

Each task also shows its story number and status in a **Copado Story** field, and has a link to the
story in its attachments.

## Working in Asana

- **New task:** create it in a synced project. A user story is created for it at the next sync (or
  within seconds, with instant sync).
- **Status:** move the task to another section (or change its status field). The story follows.
- **Done:** completing the task gives the story the status your admin chose for completed work.

## Working in Copado

- **Status:** change the story's status as usual. The task moves to the matching section. Copado
  often has finer statuses than Asana has sections (for example *Ready for Testing* and *Testing In
  Progress* may both be *Review* in Asana). Your status is kept, even one that has no Asana section:
  the sync changes it only when someone changes the task's status in Asana.
- **Edits:** title, description, developer and other mapped fields reach Asana.

## Subtasks and Copado tasks

If your admin switched subtasks on, the subtasks of a story's Asana task and the story's Copado
**user story tasks** stay in step: name ↔ Subject, description ↔ Comments, and completed ↔ Status.
Add a subtask in Asana, or a task on the story in Copado, and it appears on the other side. Copado's
finer statuses (*In Progress*, *Waiting on someone else*, *Deferred*) are kept while the subtask is
open. Deleting a subtask in Asana keeps the Copado task, which is then no longer linked. Only
first-level subtasks sync, not subtasks of subtasks.

## Sprints and releases

If your admin mapped Asana single-select fields to Copado's **Sprint** and **Release**, each option
of those fields is a Copado sprint (or release) in the story's Copado project. Pick an option on a
task and the story gets that sprint; set the story's sprint in Copado and the task's field follows.
A new option used in Asana creates the sprint in Copado, and a new sprint in Copado adds an option.
Renaming a sprint in Copado renames its option; renaming an option in Asana renames the sprint
overnight. Dates, status and the other sprint details stay in Copado.

## Asana Links on a user story

The **Asana Links** card keeps both sides of a story's work in one place:

- **Task** opens the story's Asana task in a new tab.
- **User Story Tasks** lists every Copado task on the story with its status. The name opens the
  task in Copado; the arrow beside it opens its Asana subtask in a new tab. Completed tasks have a
  check, and tasks that are only in Copado say *not in Asana*. The oldest task comes first, as in
  the related list, which **View all** opens.
- **New task** opens a new User Story Task with the story filled in. If subtasks sync with Copado
  tasks, the sync adds it to Asana too.

The card reloads when you come back to the tab, or click its refresh button. It shows the story's
tasks even when the story isn't linked to Asana.

## The Asana panel on a user story

The **Asana** panel on the user story page shows:

- the linked task (**Open in Asana**) and its project,
- when the story last synced, and when the task last changed in Asana,
- anything still waiting to reach Asana, and why a send failed, if one did,
- the story's sync history.

Its badge sums it up: **Synced**, **Waiting to send**, **Send failed**, **Not linked** or
**Requested in Asana**.

**Sync now** re-reads the task from Asana and sends anything waiting. Use it when you don't want to
wait for the next scheduled sync, or to retry a failed send.

**Send to Asana** appears on stories that have no task, if your team uses it. It asks Asana to create
a task for the story. A moment later the task appears in Asana, and at the next sync it is linked
to the story and moved to the right Asana project.

## When something looks wrong

- **The panel says Waiting to send:** your change is queued and goes out within a few minutes.
- **The panel says Send failed:** the error under it says why (for example, the Asana project's
  sync user lost access). Choose **Sync now** to try again, or ask your Salesforce admin.
- **A change in Asana has not arrived:** wait for the next sync, or choose **Sync now**.
- **The assignee did not carry over:** the person's email address in Asana and in Salesforce must
  match.
