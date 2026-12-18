/**
 * Copado sprints and releases <-> the options of an Asana single-select field. A field mapping
 * whose Copado field is the story's Sprint or Release lookup (copado__Sprint__c,
 * copado__Release__c) makes each option of the Asana field stand for one record of that object
 * in the story's Copado project:
 *  - Asana -> Copado (Resolver): the option picked on a task sets the story's lookup. The record
 *    is the one linked to the option (Asana_Option_Gid__c) in the story's project, else an
 *    unlinked record there with the same name (now linked), else a new record. An option renamed
 *    in Asana renames its records.
 *  - Copado -> Asana (Options): a new record adds an option, a renamed one renames its option.
 *    Asana refuses two options with one name, so a record always takes an existing option of its
 *    name first (re-enabling it if it was disabled).
 * Copado-only data (dates, version, status) is never touched.
 */
public without sharing class AsanaPlanning {
    /** The Copado objects whose records can stand for options. */
    public static final Set<String> TARGETS = new Set<String>{ 'copado__sprint__c', 'copado__release__c' };
    /** Outbox marker: create (or find) the record's Asana option. */
    public static final String CREATE = '#create';
    @TestVisible
    private static final Integer NAME_MAX = 80;

    /** Whether a story field is a Sprint or Release lookup. */
    public static Boolean isPlanningField(Schema.DescribeFieldResult d) {
        return targetOf(d) != null;
    }

    /** The lower-case object name a planning lookup points at, or null. */
    public static String targetOf(Schema.DescribeFieldResult d) {
        if (d == null || d.getType() != Schema.DisplayType.REFERENCE) {
            return null;
        }
        for (Schema.SObjectType target : d.getReferenceTo()) {
            String name = String.valueOf(target).toLowerCase();
            if (TARGETS.contains(name)) {
                return name;
            }
        }
        return null;
    }

    /** "sprint" or "release", for log messages. */
    public static String noun(String target) {
        return target == null ? 'record' : target.toLowerCase().contains('sprint') ? 'sprint' : 'release';
    }

    /** Single-select field mappings onto a Sprint or Release lookup of the story. */
    public static List<AsanaSyncConfig.FieldMapping> mappings(AsanaSyncConfig cfg) {
        List<AsanaSyncConfig.FieldMapping> result = new List<AsanaSyncConfig.FieldMapping>();
        Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        for (AsanaSyncConfig.FieldMapping m : cfg.fields) {
            Schema.SObjectField token = m.copadoField == null ? null : storyFields.get(m.copadoField.toLowerCase());
            if (
                m.isCustomField() &&
                m.customFieldType == 'enum' &&
                token != null &&
                isPlanningField(token.getDescribe())
            ) {
                result.add(m);
            }
        }
        return result;
    }

    /** The planning mapping for an object (lower-case name), or null. */
    public static AsanaSyncConfig.FieldMapping mappingFor(AsanaSyncConfig cfg, String target) {
        Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        for (AsanaSyncConfig.FieldMapping m : mappings(cfg)) {
            if (targetOf(storyFields.get(m.copadoField.toLowerCase()).getDescribe()) == target) {
                return m;
            }
        }
        return null;
    }

    public static SObject newRecord(String target) {
        return Schema.getGlobalDescribe().get(target).newSObject();
    }

    /** Records of an object by id, with what the sync needs. */
    public static Map<Id, SObject> load(String target, Set<Id> ids) {
        return new Map<Id, SObject>(
            Database.query(
                'SELECT Id, Name, Asana_Option_Gid__c, copado__Project__c, copado__Project__r.Name FROM ' +
                    String.escapeSingleQuotes(target) +
                    ' WHERE Id IN :ids'
            )
        );
    }

    // ------------------------------------------------------------------ Asana -> Copado

    /** What a task's option means for its story's lookup. */
    public class Resolution {
        /** Leave the lookup alone (with a note when there is a reason). */
        public Boolean skip = false;
        /** The record to point at; null with skip false clears the lookup. */
        public Id recordId;
        /** A record created in this run: the lookup is set once it is saved. */
        public SObject pending;
    }

    /**
     * Resolves options to records for one batch of tasks. Call resolve() per story and mapping
     * while applying fields, then commitPending() before saving the stories: it saves new and
     * renamed records and points the stories at them.
     */
    public class Resolver {
        private final String logDirection;
        private final Map<String, Schema.SObjectField> storyFields = Schema.SObjectType.copado__User_Story__c.fields.getMap();
        /** target|projectId|optionGid and target|projectId|name:<lower name> -> record */
        private final Map<String, SObject> known = new Map<String, SObject>();
        private final Map<String, SObject> created = new Map<String, SObject>();
        private final Map<Id, SObject> linked = new Map<Id, SObject>();
        private final Map<Id, SObject> renamed = new Map<Id, SObject>();
        private final List<Object[]> assignments = new List<Object[]>();
        private final List<AsanaSyncConfig.FieldMapping> planningMappings;
        private final Set<String> planningFields = new Set<String>();
        /** Only compares: options with no record yet are skipped, and nothing is ever saved. */
        public Boolean dryRun = false;

        public Resolver(AsanaSyncConfig cfg, String logDirection) {
            this.logDirection = logDirection;
            this.planningMappings = mappings(cfg);
            for (AsanaSyncConfig.FieldMapping m : planningMappings) {
                planningFields.add(m.copadoField.toLowerCase());
            }
        }

        public Boolean handles(AsanaSyncConfig.FieldMapping m) {
            return m.copadoField != null && planningFields.contains(m.copadoField.toLowerCase());
        }

        /** Loads the records the tasks' options may name, in the given Copado projects. */
        public void preload(List<AsanaTask> tasks, Set<Id> projectIds) {
            projectIds.remove(null);
            if (planningMappings.isEmpty() || projectIds.isEmpty()) {
                return;
            }
            for (AsanaSyncConfig.FieldMapping m : planningMappings) {
                Set<String> gids = new Set<String>();
                Set<String> names = new Set<String>();
                for (AsanaTask task : tasks) {
                    AsanaTask.CustomFieldValue value = task.customFields.get(m.customFieldGid);
                    if (value != null && value.enumGid != null) {
                        gids.add(value.enumGid);
                        if (value.enumName != null) {
                            names.add(value.enumName.abbreviate(NAME_MAX));
                        }
                    }
                }
                if (gids.isEmpty()) {
                    continue;
                }
                String target = targetOf(storyFields.get(m.copadoField.toLowerCase()).getDescribe());
                for (
                    SObject record : Database.query(
                        'SELECT Id, Name, Asana_Option_Gid__c, copado__Project__c FROM ' +
                            String.escapeSingleQuotes(target) +
                            ' WHERE copado__Project__c IN :projectIds AND (Asana_Option_Gid__c IN :gids OR Name IN :names)' +
                            ' ORDER BY CreatedDate'
                    )
                ) {
                    remember(target, record);
                }
            }
        }

        private void remember(String target, SObject record) {
            String prefix = target + '|' + record.get('copado__Project__c') + '|';
            String gid = (String) record.get('Asana_Option_Gid__c');
            if (gid != null && !known.containsKey(prefix + gid)) {
                known.put(prefix + gid, record);
            }
            String byName = prefix + 'name:' + ((String) record.get('Name')).toLowerCase();
            if (gid == null && !known.containsKey(byName)) {
                known.put(byName, record);
            }
        }

        /** The record the story's lookup should name, given the task's option. */
        public Resolution resolve(
            copado__User_Story__c story,
            AsanaSyncConfig.FieldMapping m,
            AsanaTask task,
            List<String> notes
        ) {
            Resolution r = new Resolution();
            AsanaTask.CustomFieldValue value = task.customFields.get(m.customFieldGid);
            if (value == null) {
                r.skip = true; // the field is not on this task's project: nothing to read
                return r;
            }
            if (value.enumGid == null) {
                return r; // no option picked: clear the lookup
            }
            String target = targetOf(storyFields.get(m.copadoField.toLowerCase()).getDescribe());
            Id projectId = (Id) story.get('copado__Project__c');
            if (projectId == null) {
                r.skip = true;
                notes.add('The story has no Copado project, so its ' + noun(target) + ' was not set.');
                return r;
            }
            String optionName = value.enumName == null ? value.enumGid : value.enumName.abbreviate(NAME_MAX);
            String prefix = target + '|' + projectId + '|';
            SObject record = known.get(prefix + value.enumGid);
            if (record == null) {
                record = created.get(prefix + value.enumGid);
                if (record != null) {
                    r.pending = record;
                    r.skip = dryRun;
                    return r;
                }
            }
            if (record == null) {
                record = known.remove(prefix + 'name:' + optionName.toLowerCase());
                if (record != null) {
                    record.put('Asana_Option_Gid__c', value.enumGid);
                    known.put(prefix + value.enumGid, record);
                    linked.put(record.Id, record);
                }
            }
            if (record == null && dryRun) {
                r.skip = true;
                return r;
            }
            if (record == null) {
                record = newRecord(target);
                record.put('Name', optionName);
                record.put('copado__Project__c', projectId);
                record.put('Asana_Option_Gid__c', value.enumGid);
                record.put('Asana_Last_Synced__c', Datetime.now());
                created.put(prefix + value.enumGid, record);
                r.pending = record;
                return r;
            }
            if (!((String) record.get('Name')).equals(optionName) && !linked.containsKey(record.Id)) {
                record.put('Name', optionName); // the option was renamed in Asana
                renamed.put(record.Id, record);
            }
            r.recordId = record.Id;
            return r;
        }

        /** Points the story's lookup at a record created in this run, once it is saved. */
        public void assign(copado__User_Story__c story, String field, SObject record) {
            assignments.add(new List<Object>{ story, field, record });
        }

        /**
         * Saves new, linked and renamed records (renames waiting to go to Asana are left alone),
         * then points the stories at the new ones. Run with inbound sync in progress.
         */
        public void commitPending() {
            if (dryRun || created.isEmpty() && linked.isEmpty() && renamed.isEmpty()) {
                return;
            }
            Map<Id, Set<String>> waiting = AsanaOutbox.waitingFields(renamed.keySet());
            List<SObject> updates = new List<SObject>();
            for (SObject record : linked.values()) {
                record.put('Asana_Last_Synced__c', Datetime.now());
                updates.add(record);
            }
            for (SObject record : renamed.values()) {
                if (!waiting.containsKey(record.Id)) {
                    record.put('Asana_Last_Synced__c', Datetime.now());
                    updates.add(record);
                }
            }
            List<SObject> inserts = created.values();
            Database.SaveResult[] insertResults = Database.insert(inserts, false);
            Database.SaveResult[] updateResults = Database.update(updates, false);
            for (Integer i = 0; i < inserts.size(); i++) {
                logResult(inserts[i], insertResults[i], 'Created Copado ');
            }
            for (Integer i = 0; i < updates.size(); i++) {
                logResult(
                    updates[i],
                    updateResults[i],
                    linked.containsKey(updates[i].Id) ? 'Linked Copado ' : 'Renamed Copado '
                );
            }
            for (Object[] a : assignments) {
                SObject record = (SObject) a[2];
                if (record.Id != null) {
                    ((copado__User_Story__c) a[0]).put((String) a[1], record.Id);
                }
            }
            created.clear();
            linked.clear();
            renamed.clear();
            assignments.clear();
        }

        private void logResult(SObject record, Database.SaveResult result, String verb) {
            String what = noun(String.valueOf(record.getSObjectType()).toLowerCase()) + ' "' + record.get('Name') + '"';
            if (result.isSuccess()) {
                AsanaSyncLogger.log(
                    logDirection,
                    AsanaSyncLogger.SUCCESS,
                    (String) record.get('Asana_Option_Gid__c'),
                    result.getId(),
                    verb +
                        what +
                        (verb == 'Created Copado '
                            ? ' from its Asana option.'
                            : verb == 'Linked Copado '
                                  ? ' to the Asana option of the same name.'
                                  : ' after its Asana option.')
                );
            } else {
                AsanaSyncLogger.log(
                    logDirection,
                    AsanaSyncLogger.ERROR,
                    (String) record.get('Asana_Option_Gid__c'),
                    null,
                    'Could not save Copado ' + what + ': ' + result.getErrors()[0].getMessage()
                );
            }
        }
    }

    // ------------------------------------------------------------------ Copado -> Asana

    /** The options of single-select fields, read once per field and kept current as they change. */
    public class Options {
        private final AsanaClient client;
        /** field gid -> lower-case name -> option */
        private final Map<String, Map<String, Map<String, Object>>> byName = new Map<String, Map<String, Map<String, Object>>>();
        /** field gid -> option gid -> option */
        private final Map<String, Map<String, Map<String, Object>>> byGid = new Map<String, Map<String, Map<String, Object>>>();

        public Options(AsanaClient client) {
            this.client = client;
        }

        /** Every option of the field, enabled or not, as Asana returns them (gid, name, enabled). */
        public List<Map<String, Object>> all(String fieldGid) {
            load(fieldGid, false);
            return byGid.get(fieldGid).values();
        }

        public Map<String, Object> byGid(String fieldGid, String optionGid) {
            load(fieldGid, false);
            return optionGid == null ? null : byGid.get(fieldGid).get(optionGid);
        }

        /**
         * The gid of the field's option with this name: an existing one (enabled again if it was
         * disabled), or a new one.
         */
        public String ensure(String fieldGid, String name) {
            load(fieldGid, false);
            Map<String, Object> option = byName.get(fieldGid).get(name.toLowerCase());
            if (option == null) {
                try {
                    option = (Map<String, Object>) client.send(
                        'POST',
                        '/custom_fields/' + fieldGid + '/enum_options',
                        new Map<String, Object>{ 'name' => name }
                    );
                } catch (AsanaClient.AsanaException e) {
                    // Someone (or this run) made an option of that name since the options were read.
                    load(fieldGid, true);
                    option = byName.get(fieldGid).get(name.toLowerCase());
                    if (option == null) {
                        throw e;
                    }
                }
                put(fieldGid, option);
            }
            if (option.get('enabled') == false) {
                client.send('PUT', '/enum_options/' + option.get('gid'), new Map<String, Object>{ 'enabled' => true });
                option.put('enabled', true);
            }
            return (String) option.get('gid');
        }

        /** Enables a disabled option again: Asana sets only enabled options on tasks. */
        public void enable(String fieldGid, String optionGid) {
            Map<String, Object> option = byGid(fieldGid, optionGid);
            if (option != null && option.get('enabled') == false) {
                client.send('PUT', '/enum_options/' + optionGid, new Map<String, Object>{ 'enabled' => true });
                option.put('enabled', true);
            }
        }

        /** Renames an option. Returns false when no option has that gid any more. */
        public Boolean rename(String fieldGid, String optionGid, String name) {
            Map<String, Object> option = byGid(fieldGid, optionGid);
            if (option == null) {
                return false;
            }
            if (!name.equals(option.get('name'))) {
                client.send('PUT', '/enum_options/' + optionGid, new Map<String, Object>{ 'name' => name });
                byName.get(fieldGid).remove(((String) option.get('name')).toLowerCase());
                option.put('name', name);
                put(fieldGid, option);
            }
            return true;
        }

        private void load(String fieldGid, Boolean force) {
            if (byGid.containsKey(fieldGid) && !force) {
                return;
            }
            byGid.put(fieldGid, new Map<String, Map<String, Object>>());
            byName.put(fieldGid, new Map<String, Map<String, Object>>());
            Map<String, Object> field = client.getObject(
                '/custom_fields/' +
                    fieldGid +
                    AsanaClient.query(
                        new Map<String, String>{ 'opt_fields' => 'enum_options.name,enum_options.enabled' }
                    )
            );
            Object optionList = field == null ? null : field.get('enum_options');
            for (Object item : optionList instanceof List<Object> ? (List<Object>) optionList : new List<Object>()) {
                put(fieldGid, (Map<String, Object>) item);
            }
        }

        private void put(String fieldGid, Map<String, Object> option) {
            byGid.get(fieldGid).put((String) option.get('gid'), option);
            if (option.get('name') != null) {
                byName.get(fieldGid).put(((String) option.get('name')).toLowerCase(), option);
            }
        }
    }
}
