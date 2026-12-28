/**
 * @description Logicless Platform Event trigger on FinOps_Usage_Pulse__e delegating to
 *              FinOpsUsagePulseTriggerHandler for lock-free bulk usage aggregation.
 */
trigger FinOpsUsagePulseTrigger on FinOps_Usage_Pulse__e (after insert) {
    FinOpsUsagePulseTriggerHandler.handleAfterInsert(Trigger.new);
}
