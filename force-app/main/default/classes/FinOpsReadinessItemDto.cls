/**
 * @description Governance and runtime readiness checklist item DTO derived from real org checks.
 *              Top-level LWC-compatible DTO promoted out of FinOpsCommandSummaryHelper (MW-22, MW-23).
 *              Includes server-side evaluation helpers querying real CronTrigger, policy posture,
 *              Platform Cache health, and MeterWard_FinOps_Alert metadata.
 */
public with sharing class FinOpsReadinessItemDto {
    /** @description Stable readiness item key. */
    @AuraEnabled public String id { get; set; }
    /** @description Human-readable checklist item title. */
    @AuraEnabled public String title { get; set; }
    /** @description Verified status token (READY, WARNING, NOT_SCHEDULED, or UNVERIFIED). */
    @AuraEnabled public String status { get; set; }
    /** @description Actionable description of the live verification outcome. */
    @AuraEnabled public String detail { get; set; }
    /** @description UTC timestamp when this readiness item was checked. */
    @AuraEnabled public Datetime lastCheckedAt { get; set; }
    /** @description Next scheduled CronTrigger execution time when applicable. */
    @AuraEnabled public Datetime nextScheduledRun { get; set; }

    /**
     * @description Evaluates the 5 live governance readiness items from real org metadata and
     *              CronTrigger queries, reporting UNVERIFIED or NOT_SCHEDULED honestly.
     * @param summary      Populated FinOpsCommandSummaryDto.
     * @param cachePosture Cache health token ('HEALTHY', 'FALLBACK', or 'UNVERIFIED').
     * @return Ordered list of 5 verified FinOpsReadinessItemDto items.
     */
    public static List<FinOpsReadinessItemDto> evaluateChecklist(
        FinOpsCommandSummaryDto summary,
        String cachePosture
    ) {
        Datetime nowUtc = Datetime.now();
        FinOpsReadinessItemDto egress = makeItem(
            'zero-egress-security',
            '1. Zero-Egress Core & AppExchange Review',
            'UNVERIFIED'
        );
        egress.detail = 'Apex/LWC core contains 0 outbound HTTP callouts; AppExchange Security Review and org egress perimeter require external confirmation.';
        egress.lastCheckedAt = nowUtc;

        return new List<FinOpsReadinessItemDto>{
            egress,
            evaluatePolicies(summary, nowUtc),
            evaluateCache(cachePosture, nowUtc),
            evaluateRetention(summary, nowUtc),
            evaluateWatchdog(nowUtc)
        };
    }

    private static FinOpsReadinessItemDto evaluatePolicies(FinOpsCommandSummaryDto summary, Datetime nowUtc) {
        FinOpsCommandSummaryDto safe = summary == null ? new FinOpsCommandSummaryDto() : summary;
        Integer total = safeInt(safe.activePoliciesCount);
        Integer enforced = safeInt(safe.enforcedHardStopCount);
        Integer observe = safeInt(safe.observeOnlyPoliciesCount);
        Integer allow = safeInt(safe.allowlistedPoliciesCount);

        FinOpsReadinessItemDto item = makeItem(
            'budget-policies',
            '2. Budget Policies & Enforcement Posture',
            (total > 0 && enforced > 0) ? 'READY' : 'WARNING'
        );
        item.lastCheckedAt = nowUtc;
        item.detail = total <= 0
            ? '0 active FinOps_Budget_Policy__mdt records detected. Add Custom Metadata policies before arming.'
            : total + ' active policy(ies): ' + enforced + ' Enforced Hard-Stop, '
                + observe + ' Observe-Only, ' + allow + ' Allowlisted.';
        return item;
    }

    private static Integer safeInt(Integer value) {
        return value == null ? 0 : value;
    }

    private static FinOpsReadinessItemDto evaluateCache(String cachePosture, Datetime nowUtc) {
        String normalizedStatus = String.isBlank(cachePosture) ? 'UNVERIFIED' : cachePosture.toUpperCase();
        String status = 'UNVERIFIED';
        String detail = 'No active agent policies inspected to verify local.FinOpsGuard Platform Cache health.';
        if (normalizedStatus == 'HEALTHY') {
            status = 'READY';
            detail = 'Platform Cache partition responded on all inspected policies (measure live latency in org).';
        } else if (normalizedStatus == 'FALLBACK') {
            status = 'WARNING';
            detail = 'Fallback counter storage active on one or more agents; verify local.FinOpsGuard Org Cache.';
        }
        FinOpsReadinessItemDto item = makeItem('cache-health', '3. Platform Cache & Guardrail Counter Health', status);
        item.lastCheckedAt = nowUtc;
        item.detail = detail;
        return item;
    }

    private static FinOpsReadinessItemDto evaluateRetention(FinOpsCommandSummaryDto summary, Datetime nowUtc) {
        List<CronTrigger> jobs = queryCronJobs(FinOpsStorageRetentionScheduler.DEFAULT_JOB_NAME);
        Integer retDays = (summary != null && summary.storageHealth != null && summary.storageHealth.retentionDays != null)
            ? summary.storageHealth.retentionDays
            : FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS;
        FinOpsReadinessItemDto item = makeItem(
            'storage-retention',
            '4. Nightly Storage Retention (>=35d Floor)',
            'UNVERIFIED'
        );
        item.lastCheckedAt = nowUtc;
        if (jobs == null) {
            item.detail = 'CronTrigger is not accessible to the running user; cannot verify nightly retention schedule.';
            return item;
        }
        if (jobs.isEmpty()) {
            item.status = 'NOT_SCHEDULED';
            item.detail = 'MeterWard_Nightly_Storage_Retention is NOT scheduled (enforces >= ' + retDays + 'd floor + close/dispute holds).';
            return item;
        }
        String health = (summary != null && summary.storageHealth != null) ? summary.storageHealth.healthStatus : 'OPTIMAL';
        item.status = 'OPTIMAL'.equalsIgnoreCase(health) ? 'READY' : 'WARNING';
        item.nextScheduledRun = jobs[0].NextFireTime;
        item.detail = 'Nightly retention scheduled (' + retDays + 'd floor with close & dispute holds; status: ' + health + ').';
        return item;
    }

    private static FinOpsReadinessItemDto evaluateWatchdog(Datetime nowUtc) {
        Boolean notifOk = FinOpsAlertDispatcher.isNotificationTypeAvailable();
        List<CronTrigger> jobs = queryCronJobs(FinOpsAnomalyWatchdogScheduler.JOB_NAME_PREFIX + '%');
        FinOpsReadinessItemDto item = makeItem(
            'watchdog-alerts',
            '5. 15-Minute Watchdog & Native Alerts',
            'UNVERIFIED'
        );
        item.lastCheckedAt = nowUtc;
        if (jobs == null) {
            item.detail = 'CronTrigger inaccessible; cannot verify Watchdog schedule. NotificationType present=' + notifOk + '.';
            return item;
        }
        if (jobs.isEmpty()) {
            item.status = 'NOT_SCHEDULED';
            item.detail = '0 active Watchdog CronTrigger jobs scheduled. NotificationType present=' + notifOk + '.';
            return item;
        }
        item.nextScheduledRun = jobs[0].NextFireTime;
        item.status = notifOk ? 'READY' : 'WARNING';
        item.detail = notifOk
            ? jobs.size() + ' Watchdog polling job(s) scheduled; MeterWard_FinOps_Alert metadata present (verify delivery in org).'
            : jobs.size() + ' Watchdog job(s) scheduled, but MeterWard_FinOps_Alert notification type is missing.';
        return item;
    }

    private static List<CronTrigger> queryCronJobs(String nameLikePattern) {
        if (!Schema.sObjectType.CronTrigger.isAccessible()) {
            return null;
        }
        return [
            SELECT Id, NextFireTime
            FROM CronTrigger
            WHERE CronJobDetail.Name LIKE :nameLikePattern
              AND State NOT IN ('DELETED', 'COMPLETE')
            WITH USER_MODE
            ORDER BY NextFireTime ASC
            LIMIT 10
        ];
    }

    private static FinOpsReadinessItemDto makeItem(String id, String title, String status) {
        FinOpsReadinessItemDto item = new FinOpsReadinessItemDto();
        item.id = id;
        item.title = title;
        item.status = status;
        return item;
    }
}
