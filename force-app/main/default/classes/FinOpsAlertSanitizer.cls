/**
 * @description Alert text minimization, PII/exception redaction, test-mode email handling,
 *              and delivery status calculation helper for FinOpsAlertDeliveryHelper.
 */
public with sharing class FinOpsAlertSanitizer {

    private static final Pattern EMAIL_PII_PATTERN = Pattern.compile(
        '[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}'
    );
    private static final Pattern STACK_TRACE_PATTERN = Pattern.compile(
        '(?i)(Class\\.[A-Za-z0-9_\\.]+[:\\s]+line\\s+\\d+[^\\n]*|System\\.[A-Za-z0-9_]+Exception:[^\\n]*)'
    );

    /**
     * @description Minimizes and sanitizes alert text by stripping raw exception traces and email PII.
     * @param raw      Candidate alert string.
     * @param fallback Safe default string when raw is blank.
     * @param maxLen   Maximum character length.
     * @return Sanitized operational string free of raw stack traces and email addresses.
     */
    public static String sanitizeAlertText(String raw, String fallback, Integer maxLen) {
        if (String.isBlank(raw)) {
            return fallback.left(maxLen);
        }
        String cleaned = STACK_TRACE_PATTERN.matcher(raw).replaceAll('[REDACTED_EXCEPTION]');
        cleaned = EMAIL_PII_PATTERN.matcher(cleaned).replaceAll('[REDACTED_EMAIL]');
        cleaned = cleaned.replaceAll('[\\r\\n\\t]+', ' ').trim();
        return String.isBlank(cleaned) ? fallback.left(maxLen) : cleaned.left(maxLen);
    }

    /**
     * @description Computes the overall delivery status token from Bell and Email delivery stats.
     * @param stats Completed DeliveryStats for the dispatch batch.
     * @return 'NOT_ATTEMPTED', 'DELIVERED', 'PARTIAL_FAILURE', or 'FAILED'.
     */
    public static String computeDeliveryStatus(FinOpsAlertDeliveryHelper.DeliveryStats stats) {
        if (stats == null || (stats.bellAttempted + stats.emailsAttempted) == 0) {
            return 'NOT_ATTEMPTED';
        }
        if ((stats.bellSent + stats.emailsSent) == 0) {
            return 'FAILED';
        }
        return (stats.bellFailed + stats.emailsFailed + stats.errors) > 0 ? 'PARTIAL_FAILURE' : 'DELIVERED';
    }

    /**
     * @description Handles test-mode email delivery overrides (simulated per-result flags or skip mode).
     * @param ctx Active DeliveryContext holding emailBatch and DeliveryConfig.
     * @return True when handled in test mode without invoking live Messaging.sendEmail.
     */
    public static Boolean handleTestEmailMode(FinOpsAlertDeliveryHelper.DeliveryContext ctx) {
        if (!Test.isRunningTest() || ctx.config == null) {
            return false;
        }
        if (ctx.config.simulatedEmailResults != null) {
            applySimulatedEmailResults(ctx);
            return true;
        }
        if (ctx.config.skipDelivery == true) {
            ctx.stats.emailsSent += ctx.emailBatch.size();
            return true;
        }
        return false;
    }

    /**
     * @description Resolves test override CustomNotificationType Id when running in unit tests.
     * @param config DeliveryConfig supplying test flags.
     * @return Override Id if provided, or null.
     */
    public static Id resolveTestNotificationOverride(FinOpsAlertDeliveryHelper.DeliveryConfig config) {
        Boolean useOverride = (Test.isRunningTest() && config != null && config.forceUnavailable != true);
        return useOverride ? config.notifTypeIdOverride : null;
    }

    private static void applySimulatedEmailResults(FinOpsAlertDeliveryHelper.DeliveryContext ctx) {
        List<Boolean> sim = ctx.config.simulatedEmailResults;
        for (Integer i = 0; i < ctx.emailBatch.size(); i++) {
            if (i < sim.size() && sim[i] == true) {
                ctx.stats.emailsSent += 1;
            } else {
                ctx.stats.emailsFailed += 1;
                ctx.stats.errors += 1;
            }
        }
    }
}
