/**
 * @description 100% Zero-Egress native Salesforce alert dispatcher for MeterWard FinOps Guard.
 *              Sends minimized in-org Salesforce Bell/Mobile alerts via Messaging.CustomNotification
 *              (MeterWard_FinOps_Alert) and optional internal Admin emails via Messaging.SingleEmailMessage
 *              with severity-preserving per-bot deduplication (CRITICAL > HIGH > WARNING > INFO),
 *              per-result email verification, and independent lastDeliveryStatus tracking.
 *              Zero HTTP callouts, zero Remote Site Settings, strict with sharing and WITH USER_MODE.
 */
public with sharing class FinOpsAlertDispatcher {

    public static final String NOTIFICATION_TYPE_DEV_NAME = 'MeterWard_FinOps_Alert';

    private static final Map<String, Integer> SEVERITY_RANK = new Map<String, Integer>{
        'INFO' => 1,
        'WARNING' => 2,
        'HIGH' => 3,
        'CRITICAL' => 4
    };

    @TestVisible
    private static Boolean testSkipDelivery = false;
    @TestVisible
    private static Id testNotificationTypeIdOverride;
    @TestVisible
    private static Boolean testForceNotificationTypeUnavailable = false;
    @TestVisible
    private static List<Boolean> testSimulatedEmailResults;
    @TestVisible
    private static Integer testBellNotificationsSent = 0;
    @TestVisible
    private static Integer testEmailsSent = 0;
    @TestVisible
    private static Integer testEmailsFailed = 0;
    @TestVisible
    private static Integer testDeliveryErrors = 0;
    @TestVisible
    private static String lastDeliveryStatus = 'NOT_ATTEMPTED';
    @TestVisible
    private static Set<String> dispatchedBotsInTx = new Set<String>();
    @TestVisible
    private static Map<String, Integer> dispatchedSeverityByBotInTx = new Map<String, Integer>();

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
     *              Does NOT mutate lastDeliveryStatus (availability is tracked independently from delivery).
     * @return True when native Bell/Mobile notification metadata is present.
     */
    public static Boolean isNotificationTypeAvailable() {
        FinOpsAlertDeliveryHelper.DeliveryStats stats = new FinOpsAlertDeliveryHelper.DeliveryStats();
        Id resolvedId = FinOpsAlertDeliveryHelper.resolveNotificationTypeId(buildDeliveryConfig(), stats);
        testDeliveryErrors += stats.errors;
        return resolvedId != null;
    }

    /**
     * @description Returns the delivery outcome of the most recent alert dispatch attempt
     *              (DELIVERED, PARTIAL_FAILURE, FAILED, or NOT_ATTEMPTED), tracked independently
     *              from CustomNotificationType metadata availability.
     * @return Delivery status token.
     */
    public static String getLastDeliveryStatus() {
        return lastDeliveryStatus;
    }

    /**
     * @description Dispatches native alerts for delivered FinOps_Circuit_Trip__e Platform Events.
     * @param trips Batch of delivered FinOps_Circuit_Trip__e records.
     * @return Count of deduplicated Bell notifications dispatched in this transaction.
     */
    public static Integer notifyTrips(List<FinOps_Circuit_Trip__e> trips) {
        if (trips == null || trips.isEmpty()) {
            lastDeliveryStatus = 'NOT_ATTEMPTED';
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
     * @description Dispatches severity-preserving deduplicated native Bell notifications and
     *              optional internal Admin emails (CRITICAL > HIGH > WARNING > INFO).
     * @param payloads List of AlertPayload objects describing anomalies or circuit trips.
     * @return Count of deduplicated Bell notifications dispatched in this transaction.
     */
    public static Integer notifyAnomalies(List<AlertPayload> payloads) {
        if (payloads == null || payloads.isEmpty()) {
            lastDeliveryStatus = 'NOT_ATTEMPTED';
            return 0;
        }

        List<AlertPayload> winners = selectHighestSeverityPerBot(payloads);
        if (winners.isEmpty()) {
            lastDeliveryStatus = 'NOT_ATTEMPTED';
            return 0;
        }

        FinOpsAlertDeliveryHelper.DeliveryContext ctx = new FinOpsAlertDeliveryHelper.DeliveryContext();
        ctx.config = buildDeliveryConfig();
        ctx.notifTypeId = FinOpsAlertDeliveryHelper.resolveNotificationTypeId(ctx.config, ctx.stats);
        ctx.recipients = FinOpsAlertDeliveryHelper.resolveAdminRecipientIds(ctx.stats);

        Integer dispatched = 0;
        for (AlertPayload winner : winners) {
            dispatched += FinOpsAlertDeliveryHelper.sendBellNotification(winner, ctx);
            FinOpsAlertDeliveryHelper.appendAlertEmails(winner, ctx);
        }

        FinOpsAlertDeliveryHelper.deliverEmailBatch(ctx);
        lastDeliveryStatus = FinOpsAlertDeliveryHelper.computeDeliveryStatus(ctx.stats);
        testBellNotificationsSent += ctx.stats.bellSent;
        testEmailsSent += ctx.stats.emailsSent;
        testEmailsFailed += ctx.stats.emailsFailed;
        testDeliveryErrors += ctx.stats.errors;
        return dispatched;
    }

    private static List<AlertPayload> selectHighestSeverityPerBot(List<AlertPayload> payloads) {
        Map<String, AlertPayload> bestByBot = new Map<String, AlertPayload>();
        for (AlertPayload payload : payloads) {
            if (payload == null) {
                continue;
            }
            String botKey = normalizeBotKey(payload.botApiName);
            AlertPayload current = bestByBot.get(botKey);
            if (current == null || isHigherPriority(payload, current)) {
                bestByBot.put(botKey, payload);
            }
        }

        List<AlertPayload> approved = new List<AlertPayload>();
        for (String botKey : bestByBot.keySet()) {
            AlertPayload candidate = bestByBot.get(botKey);
            Integer rank = severityRankOf(candidate.severity);
            Integer priorRank = dispatchedSeverityByBotInTx.get(botKey);
            Boolean notDispatchedOrEscalated = (!dispatchedBotsInTx.contains(botKey))
                || (priorRank == null)
                || (rank > priorRank);
            if (notDispatchedOrEscalated) {
                dispatchedBotsInTx.add(botKey);
                dispatchedSeverityByBotInTx.put(botKey, rank);
                approved.add(candidate);
            }
        }
        return approved;
    }

    private static Boolean isHigherPriority(AlertPayload candidate, AlertPayload existing) {
        Integer candRank = severityRankOf(candidate.severity);
        Integer curRank = severityRankOf(existing.severity);
        if (candRank != curRank) {
            return candRank > curRank;
        }
        return candidate.sendEmail == true && existing.sendEmail != true;
    }

    private static Integer severityRankOf(String rawSeverity) {
        if (String.isBlank(rawSeverity)) {
            return 0;
        }
        Integer rank = SEVERITY_RANK.get(rawSeverity.trim().toUpperCase());
        return rank == null ? 0 : rank;
    }

    private static String normalizeBotKey(String botApiName) {
        return String.isBlank(botApiName) ? 'unspecified_bot' : botApiName.trim().toLowerCase();
    }

    private static AlertPayload buildTripPayload(FinOps_Circuit_Trip__e trip) {
        String botName = String.isBlank(trip.Bot_Api_Name__c) ? 'UNSPECIFIED_BOT' : trip.Bot_Api_Name__c.trim();
        Boolean isHardKill = (trip.Auto_Kill_Requested__c == true || trip.Action_Mode__c == 'HARD_STOP_AND_KILL');
        String safeReason = FinOpsAlertDeliveryHelper.sanitizeAlertText(
            trip.Trip_Reason__c,
            'Budget threshold exceeded.',
            160
        );
        AlertPayload payload = new AlertPayload();
        payload.botApiName = botName;
        payload.severity = isHardKill ? 'CRITICAL' : 'WARNING';
        payload.title = ('MeterWard Circuit Tripped: ' + botName).left(250);
        payload.body = (
            'Agent: ' + botName
            + ' | Mode: ' + String.valueOf(trip.Action_Mode__c)
            + ' | Observed/Cap: ' + String.valueOf(trip.Observed_Credits__c)
            + '/' + String.valueOf(trip.Credit_Cap__c)
            + ' | Ref: ' + String.valueOf(trip.Correlation_Id__c)
            + ' | Summary: ' + safeReason
        ).left(500);
        payload.correlationId = trip.Correlation_Id__c;
        payload.sendEmail = isHardKill;
        return payload;
    }

    private static FinOpsAlertDeliveryHelper.DeliveryConfig buildDeliveryConfig() {
        FinOpsAlertDeliveryHelper.DeliveryConfig cfg = new FinOpsAlertDeliveryHelper.DeliveryConfig();
        cfg.skipDelivery = (testSkipDelivery == true);
        cfg.forceUnavailable = (testForceNotificationTypeUnavailable == true);
        cfg.notifTypeIdOverride = testNotificationTypeIdOverride;
        cfg.simulatedEmailResults = testSimulatedEmailResults;
        return cfg;
    }
}
