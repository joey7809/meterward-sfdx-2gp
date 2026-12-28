/**
 * @description Logicless Platform Event trigger on FinOps_Circuit_Trip__e delegating to
 *              FinOpsCircuitTripTriggerHandler for Layer 2 asynchronous kill-switch execution.
 */
trigger FinOpsCircuitTripTrigger on FinOps_Circuit_Trip__e (after insert) {
    FinOpsCircuitTripTriggerHandler.handleAfterInsert(Trigger.new);
}
