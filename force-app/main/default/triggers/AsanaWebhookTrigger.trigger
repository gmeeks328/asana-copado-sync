/** Instant sync: an Asana webhook rang (see AsanaWebhooks). Runs as the Automated Process user. */
trigger AsanaWebhookTrigger on Asana_Webhook__e(after insert) {
    AsanaWebhooks.onRing(Trigger.new);
}
