@IsTest
private class AsanaPollGateTest {
    private static Id holder() {
        String value = [SELECT Poll_Job_Id__c FROM Asana_Integration_Settings__c LIMIT 1]?.Poll_Job_Id__c;
        return value == null ? null : Id.valueOf(value);
    }

    @IsTest
    static void startsOnePollAtATime() {
        AsanaTestFactory.config().syncEnabled = false; // the queued polls do nothing if they run
        Test.startTest();
        Id first = AsanaPollGate.start();
        Assert.isNotNull(first);
        Assert.areEqual(first, holder());
        Assert.isNull(AsanaPollGate.start(), 'A poll is queued.');
        Assert.isNull(new AsanaPollGate().call('start', null), 'Started by name too.');
        Assert.areEqual(1, AsanaPollGate.started);
        Test.stopTest();

        Assert.isNotNull(AsanaPollGate.start(), 'The first poll has finished.');
    }

    @IsTest
    static void finishingFreesTheGateOrPollsAgainAfterARing() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.syncEnabled = false;
        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = 'https://example.my.salesforce-sites.com';
        Datetime runStartedAt = Datetime.now().addMinutes(-1);
        Test.startTest();
        Id first = AsanaPollGate.start();

        Assert.isNull(AsanaPollGate.finish(first, runStartedAt), 'No ring during the run.');
        Assert.isNull(holder(), 'The gate is free.');

        Id second = AsanaPollGate.start();
        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Last_Ring_At__c = Datetime.now()
        );
        Assert.isNull(AsanaPollGate.finish(first, runStartedAt), 'Another poll holds the gate.');
        Assert.areEqual(second, holder());

        Id third = AsanaPollGate.finish(second, runStartedAt);
        Assert.isNotNull(third, 'A ring during the run polls again.');
        Assert.areEqual(third, holder());
        Test.stopTest();
    }

    @IsTest
    static void aContinuingRunKeepsTheGate() {
        AsanaTestFactory.config().syncEnabled = false;
        Test.startTest();
        AsanaPollGate.start();
        Id next = AsanaPollGate.handOff(new AsanaPollJob());
        Assert.areEqual(next, holder());
        Test.stopTest();
    }

    @IsTest
    static void onlyQueuedOrRunningJobsHoldTheGate() {
        Assert.isFalse(AsanaPollGate.isActive(null));
        Assert.isFalse(AsanaPollGate.isActive('not an id'));
        Assert.isFalse(AsanaPollGate.isActive(UserInfo.getUserId()));
        try {
            new AsanaPollGate().call('stop', null);
            Assert.fail('accepted an unknown action');
        } catch (IllegalArgumentException e) {
            Assert.isTrue(e.getMessage().contains('stop'));
        }
    }

    @IsTest
    static void aScheduledPollChecksInBeforeItsFirstPage() {
        AsanaTestFactory.config().syncEnabled = false;
        Test.startTest();
        AsanaPollJob job = new AsanaPollJob();
        Assert.isTrue(AsanaPollGate.admit(job, null), 'Run directly.');

        Id running = AsanaPollGate.start();
        Assert.isTrue(AsanaPollGate.admit(job, running), 'The holder is admitted.');

        Id scheduled = System.enqueueJob(new AsanaPollJob());
        Assert.isFalse(AsanaPollGate.admit(job, scheduled), 'Yields to the running poll.');
        Assert.areEqual(running, holder());

        AsanaPollGate.finish(running, Datetime.now());
        Assert.isFalse(AsanaPollGate.admit(job, scheduled), 'Claims the free gate for its next job.');
        Assert.isNotNull(holder());
        Assert.areNotEqual(scheduled, holder());
        Test.stopTest();
    }

    @IsTest
    static void withNoJobSlotLeftARingStartsThePollInstead() {
        AsanaSyncConfig cfg = AsanaTestFactory.config();
        cfg.syncEnabled = false;
        cfg.instantSyncSite = 'Asana Webhooks';
        cfg.instantSyncUrl = 'https://example.my.salesforce-sites.com';
        insert new Asana_Project_State__c(
            Project_Gid__c = AsanaTestFactory.PROJECT_GID,
            Last_Ring_At__c = Datetime.now()
        );
        AsanaPollGate.slotFreeOverride = false;

        Assert.isNull(AsanaPollGate.finish(null, Datetime.now().addMinutes(-1)));
        Assert.isTrue(AsanaWebhooks.rangAgain);
        Assert.isNull(AsanaPollGate.start(), 'No slot to start in either.');
        Assert.areEqual(0, AsanaPollGate.started);
    }
}
