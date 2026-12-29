/**
 * @description 100% Zero-Egress native Salesforce alert dispatcher for MeterWard FinOps Guard.
 *              Sends in-org Salesforce Bell/Mobile alerts via Messaging.CustomNotification
 *              (MeterWard_FinOps_Alert) and optional internal Admin emails via Messaging.SingleEmailMessage
 *              to active FinOps_Guard_Admin assignees with automatic per-bot transaction deduplication.
 *              Zero HTTP callouts, zero Remote Site Settings, strict with sharing and WITH USER_MODE.
 */
public with sharing class FinOpsAlertDispatcher {

    public static final String NOTIFICATION_TYPE_DEV_NAME = 'MeterWard_FinOps_Alert';

    @TestVisible
    private static Boolean testSkipDelivery = false;
    @TestVisible
    private static Id testNotificationTypeIdOverride;
    @TestVisible
    private static Boolean testForceNotificationTypeUnavailable = false;
    @TestVisible
    private static Integer testBellNotificationsSent = 0;
    @TestVisible
    private static Integer testEmailsSent = 0;
    @TestVisible
    private static Integer testDeliveryErrors = 0;
    @TestVisible
    private static Set<String> dispatchedBotsInTx = new Set<String>();

    /**
     * @description Parameter object encapsulating a native Zero-Egress alert dispatch request.
     */
    public class AlertPayload {
        public String botApiName;
        public String severity;
        public String title;
        public String body;
        public Id targetRecordId;
        public String correlationId;
        public Boolean sendEmail = false;
    }

    /**
     * @description Checks whether the MeterWard_FinOps_Alert CustomNotificationType is deployed and accessible.
     * @return True when native Bell/Mobile notification delivery is ready.
     */
    public static Boolean isNotificationTypeAvailable() {
        FinOpsAlertDeliveryHelper.DeliveryStats stats = new FinOpsAlertDeliveryHelper.DeliveryStats();
        Id resolvedId = FinOpsAlertDeliveryHelper.resolveNotificationTypeId(buildDeliveryConfig(), stats);
        testDeliveryErrors += stats.errors;
        return resolvedId != null;
    }

    /**
     * @description Dispatches native alerts for delivered FinOps_Circuit_Trip__e Platform Events.
     * @param trips Batch of delivered FinOps_Circuit_Trip__e records.
     * @return Count of deduplicated Bell notifications dispatched in this transaction.
     */
    public static Integer notifyTrips(List<FinOps_Circuit_Trip__e> trips) {
        if (trips == null || trips.isEmpty()) {
            return 0;
        }
        List<AlertPayload> payloads = new List<AlertPayload>();
        for (FinOps_Circuit_Trip__e trip : trips) {
            if (trip != null) {
                payloads.add(buildTripPayload(trip));
            }
        }
        return notifyAnomalies(payloads);
    }

    /**
     * @description Dispatches deduplicated native Bell notifications and optional internal Admin emails.
     * @param payloads List of AlertPayload objects describing anomalies or circuit trips.
     * @return Count of deduplicated Bell notifications dispatched in this transaction.
     */
    public static Integer notifyAnomalies(List<AlertPayload> payloads) {
        if (payloads == null || payloads.isEmpty()) {
            return 0;
        }
        FinOpsAlertDeliveryHelper.DeliveryContext ctx = new FinOpsAlertDeliveryHelper.DeliveryContext();
        ctx.config = buildDeliveryConfig();
        ctx.notifTypeId = FinOpsAlertDeliveryHelper.resolveNotificationTypeId(ctx.config, ctx.stats);
        ctx.recipients = FinOpsAlertDeliveryHelper.resolveAdminRecipientIds(ctx.stats);

        Integer dispatched = 0;
        for (AlertPayload payload : payloads) {
            if (!claimBotSlot(payload)) {
                continue;
            }
            dispatched += FinOpsAlertDeliveryHelper.sendBellNotification(payload, ctx);
            FinOpsAlertDeliveryHelper.appendAlertEmails(payload, ctx);
        }

        FinOpsAlertDeliveryHelper.deliverEmailBatch(ctx);
        testBellNotificationsSent += ctx.stats.bellSent;
        testEmailsSent += ctx.stats.emailsSent;
        testDeliveryErrors += ctx.stats.errors;
        return dispatched;
    }

    private static Boolean claimBotSlot(AlertPayload payload) {
        if (payload == null) {
            return false;
        }
        String botKey = String.isBlank(payload.botApiName)
            ? 'unspecified_bot'
            : payload.botApiName.trim().toLowerCase();
        return dispatchedBotsInTx.add(botKey);
    }

    private static AlertPayload buildTripPayload(FinOps_Circuit_Trip__e trip) {
        String botName = String.isBlank(trip.Bot_Api_Name__c) ? 'UNSPECIFIED_BOT' : trip.Bot_Api_Name__c.trim();
        Boolean isHardKill = (trip.Auto_Kill_Requested__c == true || trip.Action_Mode__c == 'HARD_STOP_AND_KILL');
        AlertPayload payload = new AlertPayload();
        payload.botApiName = botName;
        payload.severity = isHardKill ? 'CRITICAL' : 'WARNING';
        payload.title = ('MeterWard Circuit Tripped: ' + botName).left(250);
        payload.body = (
            'Agent ' + botName + ' tripped MeterWard guardrail (' + trip.Action_Mode__c
            + '). Observed: ' + trip.Observed_Credits__c + ' credits / Cap: ' + trip.Credit_Cap__c
            + '. Reason: ' + trip.Trip_Reason__c + ' [Ref: ' + trip.Correlation_Id__c + ']'
        ).left(750);
        payload.correlationId = trip.Correlation_Id__c;
        payload.sendEmail = isHardKill;
        return payload;
    }

    private static FinOpsAlertDeliveryHelper.DeliveryConfig buildDeliveryConfig() {
        FinOpsAlertDeliveryHelper.DeliveryConfig cfg = new FinOpsAlertDeliveryHelper.DeliveryConfig();
        cfg.skipDelivery = (testSkipDelivery == true);
        cfg.forceUnavailable = (testForceNotificationTypeUnavailable == true);
        cfg.notifTypeIdOverride = testNotificationTypeIdOverride;
        return cfg;
    }
}
