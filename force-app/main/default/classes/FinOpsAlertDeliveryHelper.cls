/**
 * @description Low-level native Salesforce delivery helper for FinOpsAlertDispatcher.
 *              Resolves MeterWard_FinOps_Alert CustomNotificationType and FinOps_Guard_Admin
 *              recipients under strict with sharing, WITH USER_MODE, and Security.stripInaccessible,
 *              and inspects every Messaging.SendEmailResult.isSuccess() individually.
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
        public List<Boolean> simulatedEmailResults;
    }

    /**
     * @description Per-invocation delivery telemetry counters returned to FinOpsAlertDispatcher.
     */
    public class DeliveryStats {
        public Integer bellAttempted = 0;
        public Integer bellSent = 0;
        public Integer bellFailed = 0;
        public Integer emailsAttempted = 0;
        public Integer emailsSent = 0;
        public Integer emailsFailed = 0;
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
     * @description Delegates alert text minimization to FinOpsAlertSanitizer.
     * @param raw      Candidate alert string.
     * @param fallback Safe default string.
     * @param maxLen   Maximum character length.
     * @return Sanitized operational string.
     */
    public static String sanitizeAlertText(String raw, String fallback, Integer maxLen) {
        return FinOpsAlertSanitizer.sanitizeAlertText(raw, fallback, maxLen);
    }

    /**
     * @description Delegates delivery status computation to FinOpsAlertSanitizer.
     * @param stats Completed DeliveryStats for the dispatch batch.
     * @return 'NOT_ATTEMPTED', 'DELIVERED', 'PARTIAL_FAILURE', or 'FAILED'.
     */
    public static String computeDeliveryStatus(DeliveryStats stats) {
        return FinOpsAlertSanitizer.computeDeliveryStatus(stats);
    }

    /**
     * @description Resolves the CustomNotificationType Id for MeterWard_FinOps_Alert under USER_MODE.
     * @param config DeliveryConfig supplying optional test overrides.
     * @param stats  DeliveryStats receiving any fail-soft error count.
     * @return CustomNotificationType Id, or null when unavailable.
     */
    public static Id resolveNotificationTypeId(DeliveryConfig config, DeliveryStats stats) {
        if (Test.isRunningTest() && config != null && config.forceUnavailable == true) {
            return null;
        }
        Id overrideId = FinOpsAlertSanitizer.resolveTestNotificationOverride(config);
        return overrideId != null ? overrideId : queryOrgNotificationTypeId(stats);
    }

    /**
     * @description Resolves active FinOps_Guard_Admin user Ids under USER_MODE, falling back to running user.
     * @param stats DeliveryStats receiving any fail-soft error count.
     * @return Non-empty set of Salesforce User Id strings.
     */
    public static Set<String> resolveAdminRecipientIds(DeliveryStats stats) {
        Set<String> recipients = new Set<String>();
        if (Schema.sObjectType.PermissionSetAssignment.isAccessible()) {
            queryAdminAssignees(recipients, stats);
        }
        if (recipients.isEmpty()) {
            recipients.add(String.valueOf(UserInfo.getUserId()));
        }
        return recipients;
    }

    /**
     * @description Sends a single native Messaging.CustomNotification fail-softly with minimized text.
     * @param payload AlertPayload containing title, body, and target record metadata.
     * @param ctx     Active DeliveryContext with resolved NotificationType Id and recipients.
     * @return 1 when dispatched successfully; 0 otherwise.
     */
    public static Integer sendBellNotification(
        FinOpsAlertDispatcher.AlertPayload payload,
        DeliveryContext ctx
    ) {
        ctx.stats.bellAttempted += 1;
        if (ctx.notifTypeId == null) {
            ctx.stats.bellFailed += 1;
            return 0;
        }
        if (Test.isRunningTest() && ctx.config != null && ctx.config.skipDelivery == true) {
            ctx.stats.bellSent += 1;
            return 1;
        }
        return executeBellSend(payload, ctx);
    }

    /**
     * @description Appends sanitized internal Admin SingleEmailMessage instances up to tx cap.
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
        String subject = ('[MeterWard ' + sanitizeAlertText(payload.severity, 'WARNING', 20).toUpperCase() + '] '
            + sanitizeAlertText(payload.title, 'MeterWard FinOps Alert', 200)).left(250);
        String safeBody = sanitizeAlertText(payload.body, 'MeterWard FinOps operational alert.', 500);
        Integer perAlertCount = 0;

        for (String recipientId : ctx.recipients) {
            if (perAlertCount >= MAX_EMAIL_RECIPIENTS_PER_ALERT || ctx.emailBatch.size() >= MAX_EMAILS_PER_TX) {
                break;
            }
            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTargetObjectId(Id.valueOf(recipientId));
            mail.setSaveAsActivity(false);
            mail.setSubject(subject);
            mail.setPlainTextBody(safeBody);
            ctx.emailBatch.add(mail);
            perAlertCount += 1;
        }
    }

    /**
     * @description Sends the accumulated internal Admin email batch once outside loops and
     *              inspects EVERY Messaging.SendEmailResult.isSuccess() individually.
     * @param ctx Active DeliveryContext holding the accumulated email batch and stats.
     */
    public static void deliverEmailBatch(DeliveryContext ctx) {
        if (ctx.emailBatch.isEmpty()) {
            return;
        }
        ctx.stats.emailsAttempted += ctx.emailBatch.size();
        if (FinOpsAlertSanitizer.handleTestEmailMode(ctx)) {
            return;
        }
        sendLiveEmailBatch(ctx);
    }

    private static void sendLiveEmailBatch(DeliveryContext ctx) {
        if (Limits.getEmailInvocations() >= Limits.getLimitEmailInvocations()) {
            ctx.stats.emailsFailed += ctx.emailBatch.size();
            ctx.stats.errors += ctx.emailBatch.size();
            return;
        }
        try {
            for (Messaging.SendEmailResult sr : Messaging.sendEmail(ctx.emailBatch, false)) {
                if (sr.isSuccess()) {
                    ctx.stats.emailsSent += 1;
                } else {
                    ctx.stats.emailsFailed += 1;
                    ctx.stats.errors += 1;
                }
            }
        } catch (Exception ex) {
            ctx.stats.emailsFailed += ctx.emailBatch.size();
            ctx.stats.errors += 1;
        }
    }

    private static Integer executeBellSend(
        FinOpsAlertDispatcher.AlertPayload payload,
        DeliveryContext ctx
    ) {
        try {
            Messaging.CustomNotification notif = new Messaging.CustomNotification();
            notif.setNotificationTypeId(ctx.notifTypeId);
            notif.setTitle(sanitizeAlertText(payload.title, 'MeterWard FinOps Alert', 250));
            notif.setBody(sanitizeAlertText(payload.body, 'MeterWard anomaly alert triggered.', 500));
            notif.setTargetId(payload.targetRecordId == null ? UserInfo.getUserId() : payload.targetRecordId);
            notif.send(ctx.recipients);
            ctx.stats.bellSent += 1;
            return 1;
        } catch (Exception ex) {
            ctx.stats.bellFailed += 1;
            ctx.stats.errors += 1;
            return 0;
        }
    }

    private static void queryAdminAssignees(Set<String> recipients, DeliveryStats stats) {
        try {
            List<PermissionSetAssignment> assignments = [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE PermissionSet.Name = 'FinOps_Guard_Admin'
                  AND Assignee.IsActive = true
                WITH USER_MODE
                LIMIT 50
            ];
            for (SObject rec : Security.stripInaccessible(AccessType.READABLE, assignments).getRecords()) {
                recipients.add(String.valueOf(((PermissionSetAssignment) rec).AssigneeId));
            }
        } catch (Exception ex) {
            stats.errors += 1;
        }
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
}
