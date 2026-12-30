/**
 * @description 15-Minute Asynchronous Watchdog Scheduler for MeterWard FinOps Guard.
 *              Scans Digital Wallet / Data 360 telemetry filtered strictly to the current org
 *              across active agents (including unwrapped Flows and Prompt Templates), aggregates
 *              usage per (orgId, environment, botApiName, utcDay), deduplicates processed windows
 *              durably so prior-day anomalies never repeat, and alerts safely in Observe-Only /
 *              Allowlist modes or auto-trips Layer 2 only for armed HARD_STOP_AND_KILL policies.
 *              100% On-Platform Zero-Egress (zero HTTP callouts).
 */
public with sharing class FinOpsAnomalyWatchdogScheduler implements Schedulable {

    public static final String JOB_NAME_PREFIX = 'MeterWard_Watchdog_';
    public static final String HOURLY_JOB_NAME = 'MeterWard_Watchdog_Hourly';
    public static final Decimal DEFAULT_BASELINE_CREDITS = 5000;

    @TestVisible
    private static DigitalWalletTelemetryService testTelemetryServiceOverride;

    @TestVisible
    private static Integer testPageSizeOverride;

    @TestVisible
    private static Integer testMaxPagesOverride;

    @TestVisible
    private static Integer testMaxContinuationBatchesOverride;

    /**
     * @description Schedulable entry point executing a single bulkified watchdog anomaly scan.
     * @param sc Salesforce SchedulableContext supplied by the scheduler runtime.
     */
    public void execute(SchedulableContext sc) {
        executeWatchdogScan();
    }

    /**
     * @description Executes a single bulkified org-scoped watchdog scan across active agents
     *              and returns the count of newly evaluated burn-rate or daily-cap anomalies.
     * @return Number of newly evaluated anomalies processed during the scan.
     */
    public static Integer executeWatchdogScan() {
        DigitalWalletTelemetryService telemetrySvc = resolveTelemetryService();
        Date todayUtc = DigitalWalletTelemetryService.resolveNowUtc().dateGmt();
        DigitalWalletTelemetryService.TelemetryQueryOptions opts =
            new DigitalWalletTelemetryService.TelemetryQueryOptions();
        opts.startDate = todayUtc.addDays(-1);
        opts.endDate = todayUtc;
        opts.orgIdFilter = UserInfo.getOrganizationId();
        if (Test.isRunningTest() && testPageSizeOverride != null) {
            opts.pageSize = testPageSizeOverride;
        }
        if (Test.isRunningTest() && testMaxPagesOverride != null) {
            opts.maxPages = testMaxPagesOverride;
        }
        Integer maxBatches = (Test.isRunningTest() && testMaxContinuationBatchesOverride != null)
            ? testMaxContinuationBatchesOverride
            : 4;

        // MW-10: Drain continuation pages before closing window; NEVER advance watermark if partial/truncated!
        DigitalWalletTelemetryService.TelemetryResult result =
            telemetrySvc.queryCompleteUsageTelemetry(opts, maxBatches);
        if (result.status == 'ERROR'
            || result.status == 'INSUFFICIENT_PERMISSION'
            || result.status == 'STALE_DATA') {
            FinOpsWatchdogHelper.logTelemetryDegradation(result);
            return 0;
        }
        Boolean windowComplete = (result.isComplete == true
            && result.hasMore != true
            && result.tieConsistencyVerified == true);
        if (!windowComplete) {
            FinOpsWatchdogHelper.logTelemetryDegradation(result);
        }
        return FinOpsWatchdogHelper.evaluateAndProcessRowsWithStatus(
            result.rows,
            DEFAULT_BASELINE_CREDITS,
            windowComplete ? 'COMPLETE' : 'PARTIAL'
        );
    }

    /**
     * @description Idempotently schedules 4 quarterly watchdog jobs (:00, :15, :30, :45)
     *              without throwing duplicate job exceptions on repeated invocation.
     * @return Ordered list of 4 active CronTrigger Id strings.
     */
    public static List<String> scheduleEvery15Minutes() {
        List<String> quarterMarks = new List<String>{ '00', '15', '30', '45' };
        Set<String> targetNames = new Set<String>();
        for (String mark : quarterMarks) {
            targetNames.add(JOB_NAME_PREFIX + mark);
        }

        Map<String, String> existingJobs = findActiveCronJobIds(targetNames);
        List<String> scheduledIds = new List<String>();
        for (String mark : quarterMarks) {
            String jobName = JOB_NAME_PREFIX + mark;
            String cronExp = '0 ' + Integer.valueOf(mark) + ' * * * ?';
            scheduledIds.add(scheduleSingleJob(jobName, cronExp, existingJobs));
        }
        return scheduledIds;
    }

    /**
     * @description Idempotently schedules a single hourly watchdog job at the top of each hour.
     * @return Active CronTrigger Id string for the hourly watchdog job.
     */
    public static String scheduleHourly() {
        Map<String, String> existingJobs = findActiveCronJobIds(
            new Set<String>{ HOURLY_JOB_NAME }
        );
        return scheduleSingleJob(HOURLY_JOB_NAME, '0 0 * * * ?', existingJobs);
    }

    private static Map<String, String> findActiveCronJobIds(Set<String> jobNames) {
        Map<String, String> existing = new Map<String, String>();
        if (jobNames == null || jobNames.isEmpty() || !Schema.sObjectType.CronTrigger.isAccessible()) {
            return existing;
        }
        for (CronTrigger ct : [
            SELECT Id, CronJobDetail.Name
            FROM CronTrigger
            WHERE CronJobDetail.Name IN :jobNames
              AND State NOT IN ('DELETED', 'COMPLETE')
            WITH USER_MODE
            LIMIT 50
        ]) {
            existing.put(ct.CronJobDetail.Name, String.valueOf(ct.Id));
        }
        return existing;
    }

    private static String scheduleSingleJob(
        String jobName,
        String cronExp,
        Map<String, String> existingJobs
    ) {
        if (existingJobs.containsKey(jobName)) {
            return existingJobs.get(jobName);
        }
        return String.valueOf(
            System.schedule(jobName, cronExp, new FinOpsAnomalyWatchdogScheduler())
        );
    }

    private static DigitalWalletTelemetryService resolveTelemetryService() {
        if (Test.isRunningTest() && testTelemetryServiceOverride != null) {
            return testTelemetryServiceOverride;
        }
        return new DigitalWalletTelemetryService();
    }
}
