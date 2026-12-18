/**
 * Keeps Copado user story tasks (copado__User_Story_Task__c) in step with the first-level Asana
 * subtasks of their story's task. The subtasks listed under a story's task are the complete set,
 * so one read of GET /tasks/{gid}/subtasks covers new, changed and removed subtasks alike. Used by
 * the poll (for the parents named in a project's events) and the nightly check (for every linked
 * story with subtasks or tasks). Only runs when Sync_Subtasks__c is on.
 *
 * Rules:
 *  - A subtask linked to a Copado task (Asana_Task_Gid__c) updates it; an unchanged modified_at
 *    means it is already in sync. Copado fields with a change still waiting in the outbox are left
 *    alone, and an unchanged subtask whose values differ from Copado's is queued to Asana (Copado
 *    is newer, for example after a send that failed for good).
 *  - An unknown subtask is linked to a never-linked Copado task of the story with the same subject
 *    (one just sent from Copado, or one that exists on both sides); otherwise it creates a task.
 *  - A linked task whose subtask is no longer under the story's task (deleted in Asana, or moved)
 *    is kept and unlinked, with a log row. It is never sent to Asana again by itself.
 *  - Copado tasks that were never linked (no Asana_Last_Synced__c) are queued to be created as
 *    subtasks.
 *  - Sub-subtasks are never read, so they never sync.
 *
 * Fields: name <-> Subject, notes <-> Comments, completed <-> Status. Completing the subtask sets
 * Completed; reopening it turns Completed back into Not Started and keeps any other status (In
 * Progress, Waiting on someone else, Deferred). Copado's Completed completes the subtask; any other
 * status leaves it open.
 */
public without sharing class AsanaSubtaskSync {
    /** Outbox marker: create the Asana subtask for this Copado task. */
    public static final String CREATE = '#create';
    public static final String SUBJECT = 'copado__Subject__c';
    public static final String COMMENTS = 'copado__Comments__c';
    public static final String STATUS = 'copado__Status__c';
    /** The Copado task fields that sync, for the trigger and the sender. */
    public static final List<String> SYNCED_FIELDS = new List<String>{ SUBJECT, COMMENTS, STATUS };
    public static final String COMPLETED = 'Completed';
    public static final String NOT_STARTED = 'Not Started';
    @TestVisible
    private static final Integer SUBJECT_MAX = 255;
    @TestVisible
    private static final Integer COMMENTS_MAX = 32000;

    private static final String KIND_CREATED = 'created';
    private static final String KIND_ADOPTED = 'adopted';
    private static final String KIND_UPDATED = 'updated';
    private static final String KIND_UNLINKED = 'unlinked';

    /** One subtask as Asana lists it (AsanaClient.SUBTASK_FIELDS). */
    public class Subtask {
        public String gid;
        public String name;
        public String notes;
        public Boolean completed = false;
        public String modifiedAt;
        public String url;

        public Subtask(Map<String, Object> node) {
            gid = (String) node.get('gid');
            name = (String) node.get('name');
            notes = (String) node.get('notes');
            completed = node.get('completed') == true;
            modifiedAt = (String) node.get('modified_at');
            url = (String) node.get('permalink_url');
        }
    }

    public class Result {
        public Integer created = 0;
        public Integer updated = 0;
        public Integer unlinked = 0;
        public Integer skipped = 0;
        /** Copado task id -> fields (or CREATE) to send to Asana. */
        public Map<Id, Set<String>> outbound = new Map<Id, Set<String>>();
    }

    private class Change {
        public copado__User_Story_Task__c task;
        public Subtask subtask;
        public String kind;
        public List<String> changed = new List<String>();
    }

    private final String logDirection;

    public AsanaSubtaskSync(String logDirection) {
        this.logDirection = logDirection;
    }

    public static List<Subtask> fromList(List<Object> nodes) {
        List<Subtask> result = new List<Subtask>();
        for (Object node : nodes == null ? new List<Object>() : nodes) {
            if (node instanceof Map<String, Object>) {
                result.add(new Subtask((Map<String, Object>) node));
            }
        }
        return result;
    }

    /** Every first-level subtask of a task, paging as needed. */
    public static List<Subtask> read(AsanaClient client, String parentGid) {
        List<Subtask> result = new List<Subtask>();
        String offset;
        do {
            AsanaClient.ListPage page = client.getPage(
                '/tasks/' +
                    parentGid +
                    '/subtasks' +
                    AsanaClient.query(
                        new Map<String, String>{ 'opt_fields' => AsanaClient.SUBTASK_FIELDS, 'limit' => '100' }
                    ),
                offset
            );
            result.addAll(fromList(page.data));
            offset = page.nextOffset;
        } while (offset != null);
        return result;
    }

    /**
     * Reconciles stories with their subtasks: parent task gid -> the complete first-level list of
     * its subtasks. Parents that are not a linked story's task are ignored.
     */
    public Result reconcile(Map<String, List<Subtask>> subtasksByParent) {
        Result result = new Result();
        if (subtasksByParent == null || subtasksByParent.isEmpty()) {
            return result;
        }
        Map<String, copado__User_Story__c> stories = new Map<String, copado__User_Story__c>();
        for (copado__User_Story__c story : [
            SELECT Id, Name, Asana_Task_Gid__c
            FROM copado__User_Story__c
            WHERE Asana_Task_Gid__c IN :subtasksByParent.keySet()
        ]) {
            stories.put(story.Asana_Task_Gid__c, story);
        }
        if (stories.isEmpty()) {
            return result;
        }
        Map<Id, Set<String>> listedByStory = new Map<Id, Set<String>>();
        Set<String> subtaskGids = new Set<String>();
        for (String parentGid : stories.keySet()) {
            Set<String> listed = new Set<String>();
            for (Subtask subtask : subtasksByParent.get(parentGid)) {
                listed.add(subtask.gid);
            }
            listedByStory.put(stories.get(parentGid).Id, listed);
            subtaskGids.addAll(listed);
        }
        Set<Id> storyIds = listedByStory.keySet();
        Map<Id, copado__User_Story_Task__c> tasks = new Map<Id, copado__User_Story_Task__c>(
            [
                SELECT
                    Id,
                    Name,
                    copado__User_Story__c,
                    copado__Subject__c,
                    copado__Comments__c,
                    copado__Status__c,
                    Asana_Task_Gid__c,
                    Asana_Modified_At__c,
                    Asana_Last_Synced__c
                FROM copado__User_Story_Task__c
                WHERE copado__User_Story__c IN :storyIds OR Asana_Task_Gid__c IN :subtaskGids
                ORDER BY CreatedDate
            ]
        );
        Map<String, copado__User_Story_Task__c> byGid = new Map<String, copado__User_Story_Task__c>();
        Map<Id, List<copado__User_Story_Task__c>> byStory = new Map<Id, List<copado__User_Story_Task__c>>();
        for (copado__User_Story_Task__c task : tasks.values()) {
            if (task.Asana_Task_Gid__c != null) {
                byGid.put(task.Asana_Task_Gid__c, task);
            }
            if (!byStory.containsKey(task.copado__User_Story__c)) {
                byStory.put(task.copado__User_Story__c, new List<copado__User_Story_Task__c>());
            }
            byStory.get(task.copado__User_Story__c).add(task);
        }
        Map<Id, Set<String>> waiting = AsanaOutbox.waitingFields(tasks.keySet());

        List<Change> changes = new List<Change>();
        for (String parentGid : stories.keySet()) {
            copado__User_Story__c story = stories.get(parentGid);
            List<copado__User_Story_Task__c> storyTasks = byStory.containsKey(story.Id)
                ? byStory.get(story.Id)
                : new List<copado__User_Story_Task__c>();
            Map<String, List<copado__User_Story_Task__c>> neverLinked = neverLinkedBySubject(storyTasks);
            Set<Id> adopted = new Set<Id>();
            for (Subtask subtask : subtasksByParent.get(parentGid)) {
                copado__User_Story_Task__c task = byGid.get(subtask.gid);
                if (task != null && task.copado__User_Story__c != story.Id) {
                    Set<String> listedThere = listedByStory.get(task.copado__User_Story__c);
                    if (listedThere == null || listedThere.contains(subtask.gid)) {
                        result.skipped++;
                        AsanaSyncLogger.log(
                            logDirection,
                            AsanaSyncLogger.SKIPPED,
                            subtask.gid,
                            task.Id,
                            label(subtask) +
                                ' is now under the Asana task of ' +
                                story.Name +
                                ', but this Copado task belongs to another story; the nightly check links it once it has left that story\'s task.'
                        );
                        continue;
                    }
                    task = null; // moved here from a story in this run: that story unlinks it below
                }
                Change change = new Change();
                change.subtask = subtask;
                if (task == null) {
                    List<copado__User_Story_Task__c> sameSubject = neverLinked.get(subjectKey(subtask.name));
                    if (sameSubject != null && !sameSubject.isEmpty()) {
                        task = sameSubject.remove(0);
                        adopted.add(task.Id);
                        change.kind = KIND_ADOPTED;
                        change.changed = applyFields(subtask, task, waiting.get(task.Id));
                    } else {
                        task = new copado__User_Story_Task__c(copado__User_Story__c = story.Id);
                        change.kind = KIND_CREATED;
                        change.changed = applyFields(subtask, task, null);
                    }
                } else if (task.Asana_Modified_At__c == subtask.modifiedAt) {
                    Set<String> ahead = copadoAhead(subtask, task, waiting.get(task.Id));
                    if (!ahead.isEmpty()) {
                        result.outbound.put(task.Id, ahead);
                    }
                    result.skipped++;
                    continue;
                } else {
                    change.kind = KIND_UPDATED;
                    change.changed = applyFields(subtask, task, waiting.get(task.Id));
                }
                change.task = task;
                task.Asana_Task_Gid__c = subtask.gid;
                task.Asana_URL__c = subtask.url;
                task.Asana_Modified_At__c = subtask.modifiedAt;
                task.Asana_Last_Synced__c = Datetime.now();
                changes.add(change);
            }
            Set<String> listed = listedByStory.get(story.Id);
            for (copado__User_Story_Task__c task : storyTasks) {
                if (
                    task.Asana_Task_Gid__c != null &&
                    !listed.contains(task.Asana_Task_Gid__c) &&
                    !adopted.contains(task.Id)
                ) {
                    Change change = new Change();
                    change.kind = KIND_UNLINKED;
                    change.task = task;
                    change.changed.add(task.Asana_Task_Gid__c);
                    task.Asana_Task_Gid__c = null;
                    task.Asana_URL__c = null;
                    task.Asana_Modified_At__c = null;
                    task.Asana_Last_Synced__c = Datetime.now(); // stays set: never re-created in Asana
                    changes.add(change);
                } else if (
                    task.Asana_Task_Gid__c == null &&
                    task.Asana_Last_Synced__c == null &&
                    !adopted.contains(task.Id)
                ) {
                    result.outbound.put(task.Id, new Set<String>{ CREATE });
                }
            }
        }
        save(changes, result);
        return result;
    }

    /**
     * Whether the Asana subtask should be completed for a Copado status: only Completed completes
     * it.
     */
    public static Boolean completedFor(String copadoStatus) {
        return copadoStatus == COMPLETED;
    }

    /** The Copado status after Asana's completed flag, keeping finer statuses that agree with it. */
    public static String statusFor(Boolean isCompleted, String current) {
        if (isCompleted == true) {
            return COMPLETED;
        }
        return current == null || current == COMPLETED ? NOT_STARTED : current;
    }

    /** Copado's subject as Asana's name: the subject, or the task name when it has none. */
    public static String asanaName(copado__User_Story_Task__c task) {
        String subjectValue = (String) task.get(SUBJECT);
        return String.isNotBlank(subjectValue) ? subjectValue : task.Name == null ? '' : task.Name;
    }

    private static Map<String, List<copado__User_Story_Task__c>> neverLinkedBySubject(
        List<copado__User_Story_Task__c> storyTasks
    ) {
        Map<String, List<copado__User_Story_Task__c>> result = new Map<String, List<copado__User_Story_Task__c>>();
        for (copado__User_Story_Task__c task : storyTasks) {
            if (task.Asana_Task_Gid__c == null && task.Asana_Last_Synced__c == null) {
                String key = subjectKey(asanaName(task));
                if (!result.containsKey(key)) {
                    result.put(key, new List<copado__User_Story_Task__c>());
                }
                result.get(key).add(task);
            }
        }
        return result;
    }

    private static String subjectKey(String name) {
        return name == null ? '' : name.trim().abbreviate(SUBJECT_MAX);
    }

    /** Copies Asana's values onto the task, except fields waiting to be sent. Returns what changed. */
    private static List<String> applyFields(Subtask subtask, copado__User_Story_Task__c task, Set<String> waiting) {
        Set<String> skip = waiting == null ? new Set<String>() : waiting;
        List<String> changed = new List<String>();
        if (!skip.contains(SUBJECT)) {
            String newSubject = blankToNull(subtask.name)?.abbreviate(SUBJECT_MAX);
            if (!same(task.copado__Subject__c, newSubject)) {
                task.copado__Subject__c = newSubject;
                changed.add('subject');
            }
        }
        if (!skip.contains(COMMENTS)) {
            String newComments = blankToNull(subtask.notes)?.abbreviate(COMMENTS_MAX);
            if (!same(blankToNull(task.copado__Comments__c), newComments)) {
                task.copado__Comments__c = newComments;
                changed.add('comments');
            }
        }
        if (!skip.contains(STATUS)) {
            String newStatus = statusFor(subtask.completed, task.copado__Status__c);
            if (!same(task.copado__Status__c, newStatus)) {
                task.copado__Status__c = newStatus;
                changed.add('status');
            }
        }
        return changed;
    }

    /** Fields where Copado differs from an Asana subtask that has not changed since the last sync. */
    private static Set<String> copadoAhead(Subtask subtask, copado__User_Story_Task__c task, Set<String> waiting) {
        Set<String> ahead = new Set<String>();
        Set<String> skip = waiting == null ? new Set<String>() : waiting;
        if (
            !skip.contains(SUBJECT) &&
            !same(blankToNull(asanaName(task)), blankToNull(subtask.name)?.abbreviate(SUBJECT_MAX))
        ) {
            ahead.add(SUBJECT);
        }
        if (
            !skip.contains(COMMENTS) &&
            !same(blankToNull(task.copado__Comments__c), blankToNull(subtask.notes)?.abbreviate(COMMENTS_MAX))
        ) {
            ahead.add(COMMENTS);
        }
        if (!skip.contains(STATUS) && completedFor(task.copado__Status__c) != subtask.completed) {
            ahead.add(STATUS);
        }
        return ahead;
    }

    private void save(List<Change> changes, Result result) {
        List<copado__User_Story_Task__c> updates = new List<copado__User_Story_Task__c>();
        List<Change> updated = new List<Change>();
        List<copado__User_Story_Task__c> inserts = new List<copado__User_Story_Task__c>();
        List<Change> inserted = new List<Change>();
        for (Change c : changes) {
            if (c.task.Id == null) {
                inserts.add(c.task);
                inserted.add(c);
            } else {
                updates.add(c.task);
                updated.add(c);
            }
        }
        List<Database.SaveResult> updateResults = new List<Database.SaveResult>();
        List<Database.UpsertResult> insertResults = new List<Database.UpsertResult>();
        AsanaSyncContext.inboundInProgress = true;
        try {
            // Updates first: a subtask moved between stories is unlinked before it is linked again.
            if (!updates.isEmpty()) {
                updateResults = Database.update(updates, false);
            }
            if (!inserts.isEmpty()) {
                // Upsert on the subtask gid: two runs racing to create the same task update one record.
                insertResults = Database.upsert(inserts, copado__User_Story_Task__c.Asana_Task_Gid__c, false);
            }
        } finally {
            AsanaSyncContext.inboundInProgress = false;
        }
        for (Integer i = 0; i < updateResults.size(); i++) {
            report(
                updated[i],
                updateResults[i].isSuccess(),
                updateResults[i].getId(),
                updateResults[i].getErrors(),
                result
            );
        }
        for (Integer i = 0; i < insertResults.size(); i++) {
            report(
                inserted[i],
                insertResults[i].isSuccess(),
                insertResults[i].getId(),
                insertResults[i].getErrors(),
                result
            );
        }
    }

    private void report(Change c, Boolean success, Id taskId, List<Database.Error> errors, Result result) {
        String gid = c.subtask == null ? c.changed[0] : c.subtask.gid;
        if (!success) {
            List<String> messages = new List<String>();
            for (Database.Error e : errors) {
                messages.add(e.getMessage());
            }
            AsanaSyncLogger.log(
                logDirection,
                AsanaSyncLogger.ERROR,
                gid,
                c.task.Id != null ? c.task.Id : c.task.copado__User_Story__c,
                'Could not save the Copado task for ' +
                    (c.subtask == null ? 'Asana subtask ' + gid : label(c.subtask)) +
                    ': ' +
                    String.join(messages, '; ')
            );
            return;
        }
        String message;
        if (c.kind == KIND_CREATED) {
            result.created++;
            message = 'Created Copado task from ' + label(c.subtask) + '.';
        } else if (c.kind == KIND_ADOPTED) {
            result.updated++;
            message =
                'Linked ' +
                label(c.subtask) +
                ' to this Copado task' +
                (c.changed.isEmpty() ? '.' : ' (' + String.join(c.changed, ', ') + ' from Asana).');
        } else if (c.kind == KIND_UNLINKED) {
            result.unlinked++;
            message =
                'Asana subtask ' +
                gid +
                ' is no longer under the story\'s Asana task (deleted, or moved); the Copado task is kept and unlinked.';
        } else if (!c.changed.isEmpty()) {
            result.updated++;
            message = 'Updated Copado task from ' + label(c.subtask) + ' (' + String.join(c.changed, ', ') + ').';
        }
        if (message != null) {
            AsanaSyncLogger.log(logDirection, AsanaSyncLogger.SUCCESS, gid, taskId, message);
        }
    }

    private static String label(Subtask subtask) {
        return 'Asana subtask "' +
            (subtask.name == null ? '' : subtask.name.abbreviate(80)) +
            '" (' +
            subtask.gid +
            ')';
    }

    private static Boolean same(String a, String b) {
        return a == null ? b == null : b != null && a.equals(b);
    }

    private static String blankToNull(String value) {
        return String.isBlank(value) ? null : value;
    }
}
