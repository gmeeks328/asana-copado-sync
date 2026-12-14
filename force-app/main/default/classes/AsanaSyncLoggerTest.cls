@IsTest
private class AsanaSyncLoggerTest {
    @IsTest
    static void buffersRowsUntilFlushed() {
        AsanaSyncLogger.log(AsanaSyncLogger.POLL, AsanaSyncLogger.SUCCESS, '4'.repeat(40), null, 'Checked.');

        Assert.areEqual(1, AsanaSyncLogger.pendingCount());
        Assert.areEqual(0, [SELECT COUNT() FROM Asana_Sync_Log__c], 'no DML before callouts are done');
        AsanaSyncLogger.flush();
        AsanaSyncLogger.flush();

        Asana_Sync_Log__c log = [SELECT Direction__c, Asana_Task_Gid__c, Message__c FROM Asana_Sync_Log__c];
        Assert.areEqual(AsanaSyncLogger.POLL, log.Direction__c);
        Assert.areEqual(32, log.Asana_Task_Gid__c.length(), 'long values are shortened to fit');
        Assert.areEqual(0, AsanaSyncLogger.pendingCount());
    }

    @IsTest
    static void logsImmediatelyWithAJobId() {
        AsanaSyncLogger.logNow(
            AsanaSyncLogger.CONFIG,
            AsanaSyncLogger.ERROR,
            '0Af000000000001AAA',
            'Saving mappings failed.'
        );

        Asana_Sync_Log__c log = [SELECT Job_Id__c, Status__c, Message__c FROM Asana_Sync_Log__c];
        Assert.areEqual('0Af000000000001AAA', log.Job_Id__c);
        Assert.areEqual(AsanaSyncLogger.ERROR, log.Status__c);
    }
}
