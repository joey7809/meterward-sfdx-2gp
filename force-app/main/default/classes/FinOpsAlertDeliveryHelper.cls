/**
 * @description Low-level native Salesforce delivery helper for FinOpsAlertDispatcher.
 *              Resolves the MeterWard_FinOps_Alert CustomNotificationType and FinOps_Guard_Admin
 *              recipients under strict with sharing, WITH USER_MODE, and Security.stripInaccessible,
 *              and delivers in-org Bell notifications and internal SingleEmailMessage batches fail-softly.
 *              100% On-Platform Zero-Egress (zero HTTP callouts).
 */
public with sharing class FinOpsAlertDeliveryHelper {

    private static final Integer MAX_EMAIL_RECIPIENTS_PER_ALERT = 10;
    private static final Integer MAX_EMAILS_PER_TX = 50;

    /**
     * @description Test-safe delivery configuration passed from FinOpsAlertDispatcher.
     */
    public class DeliveryConfig {
        public Boolean skipDelivery = false;
        public Boolean forceUnavailable = false;
        public Id notifTypeIdOverride;
    }

    /**
     * @description Per-invocation delivery telemetry counters returned to FinOpsAlertDispatcher.
     */
    public class DeliveryStats {
        public Integer bellSent = 0;
        public Integer emailsSent = 0;
        public Integer errors = 0;
    }

    /**
     * @description Shared transaction context for batching native Bell and Email alert delivery.
     */
    public class DeliveryContext {
        public DeliveryConfig config;
        public DeliveryStats stats = new DeliveryStats();
        public Id notifTypeId;
        public Set<String> recipients = new Set<String>();
        public List<Messaging.SingleEmailMessage> emailBatch = new List<Messaging.SingleEmailMessage>();
    }

    /**
     * @description Resolves the CustomNotificationType Id for MeterWard_FinOps_Alert under USER_MODE.
     * @param config DeliveryConfig supplying optional test overrides.
     * @param stats  DeliveryStats receiving any fail-soft error count.
     * @return CustomNotificationType Id, or null when unavailable.
     */
    public static Id resolveNotificationTypeId(DeliveryConfig config, DeliveryStats stats) {
        if (Test.isRunningTest() && config != null) {
            if (config.forceUnavailable == true) {
                return null;
            }
            if (config.notifTypeIdOverride != null) {
                return config.notifTypeIdOverride;
            }
        }
        return queryOrgNotificationTypeId(stats);
    }

    private static Id queryOrgNotificationTypeId(DeliveryStats stats) {
        if (!Schema.sObjectType.CustomNotificationType.isAccessible()) {
            return null;
        }
        try {
            List<CustomNotificationType> rows = [
                SELECT Id
                FROM CustomNotificationType
                WHERE DeveloperName = 'MeterWard_FinOps_Alert'
                WITH USER_MODE
                LIMIT 1
            ];
            return rows.isEmpty() ? null : rows[0].Id;
        } catch (Exception ex) {
            stats.errors += 1;
            return null;
        }
    }

    /**
     * @description Resolves active FinOps_Guard_Admin user Ids under USER_MODE, falling back to running user.
     * @param stats DeliveryStats receiving any fail-soft error count.
     * @return Non-empty set of Salesforce User Id strings.
     */
    public static Set<String> resolveAdminRecipientIds(DeliveryStats stats) {
        Set<String> recipients = new Set<String>();
        if (Schema.sObjectType.PermissionSetAssignment.isAccessible()) {
            try {
                List<PermissionSetAssignment> assignments = [
                    SELECT AssigneeId
                    FROM PermissionSetAssignment
                    WHERE PermissionSet.Name = 'FinOps_Guard_Admin'
                      AND Assignee.IsActive = true
                    WITH USER_MODE
                    LIMIT 50
                ];
                SObjectAccessDecision readDecision = Security.stripInaccessible(
                    AccessType.READABLE,
                    assignments
                );
                for (SObject rec : readDecision.getRecords()) {
                    PermissionSetAssignment psa = (PermissionSetAssignment) rec;
                    recipients.add(String.valueOf(psa.AssigneeId));
                }
            } catch (Exception ex) {
                stats.errors += 1;
            }
        }
        if (recipients.isEmpty()) {
            recipients.add(String.valueOf(UserInfo.getUserId()));
        }
        return recipients;
    }

    /**
     * @description Sends a single native Messaging.CustomNotification fail-softly and records stats.
     * @param payload AlertPayload containing title, body, and target record metadata.
     * @param ctx     Active DeliveryContext with resolved NotificationType Id and recipients.
     * @return 1 when dispatched successfully; 0 otherwise.
     */
    public static Integer sendBellNotification(
        FinOpsAlertDispatcher.AlertPayload payload,
        DeliveryContext ctx
    ) {
        if (ctx.notifTypeId == null) {
            return 0;
        }
        if (Test.isRunningTest() && ctx.config.skipDelivery == true) {
            ctx.stats.bellSent += 1;
            return 1;
        }
        try {
            Messaging.CustomNotification notif = new Messaging.CustomNotification();
            notif.setNotificationTypeId(ctx.notifTypeId);
            notif.setTitle((payload.title == null ? 'MeterWard FinOps Alert' : payload.title).left(250));
            notif.setBody((payload.body == null ? 'MeterWard anomaly alert triggered.' : payload.body).left(750));
            notif.setTargetId(payload.targetRecordId == null ? UserInfo.getUserId() : payload.targetRecordId);
            notif.send(ctx.recipients);
            ctx.stats.bellSent += 1;
            return 1;
        } catch (Exception ex) {
            ctx.stats.errors += 1;
            return 0;
        }
    }

    /**
     * @description Appends internal Admin SingleEmailMessage instances for eligible payloads up to tx cap.
     * @param payload AlertPayload requesting email escalation.
     * @param ctx     Active DeliveryContext accumulating emails for a single bulk send.
     */
    public static void appendAlertEmails(
        FinOpsAlertDispatcher.AlertPayload payload,
        DeliveryContext ctx
    ) {
        if (payload.sendEmail != true || ctx.emailBatch.size() >= MAX_EMAILS_PER_TX) {
            return;
        }
        Integer perAlertCount = 0;
        for (String recipientId : ctx.recipients) {
            if (perAlertCount >= MAX_EMAIL_RECIPIENTS_PER_ALERT || ctx.emailBatch.size() >= MAX_EMAILS_PER_TX) {
                break;
            }
            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTargetObjectId(Id.valueOf(recipientId));
            mail.setSaveAsActivity(false);
            mail.setSubject(('[MeterWard ' + payload.severity + '] ' + payload.title).left(250));
            mail.setPlainTextBody(payload.body);
            ctx.emailBatch.add(mail);
            perAlertCount += 1;
        }
    }

    /**
     * @description Sends the accumulated internal Admin email batch once outside loops, fail-softly.
     * @param ctx Active DeliveryContext holding the accumulated email batch and stats.
     */
    public static void deliverEmailBatch(DeliveryContext ctx) {
        if (ctx.emailBatch.isEmpty()) {
            return;
        }
        if (Test.isRunningTest() && ctx.config.skipDelivery == true) {
            ctx.stats.emailsSent += ctx.emailBatch.size();
            return;
        }
        if (Limits.getEmailInvocations() >= Limits.getLimitEmailInvocations()) {
            return;
        }
        try {
            Messaging.sendEmail(ctx.emailBatch, false);
            ctx.stats.emailsSent += ctx.emailBatch.size();
        } catch (Exception ex) {
            ctx.stats.errors += 1;
        }
    }
}
