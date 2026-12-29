/**
 * @description Zero-Touch 15-Minute Asynchronous Watchdog Scheduler for MeterWard FinOps Guard.
 *              Scans Digital Wallet / Data 360 telemetry across ALL active agents (including
 *              unwrapped Flows and Prompt Templates that bypassed Layer 1 inline checks),
 *              matching burn-rate anomalies against FinOps_Budget_Policy__mdt to alert safely
 *              in Observe-Only / Allowlist modes or auto-trip Layer 2 in armed HARD_STOP_AND_KILL.
 *              100% On-Platform Zero-Egress (zero HTTP callouts).
 */
public with sharing class FinOpsAnomalyWatchdogScheduler implements Schedulable {

    public static final String JOB_NAME_PREFIX = 'MeterWard_Watchdog_';
    public static final String HOURLY_JOB_NAME = 'MeterWard_Watchdog_Hourly';
    public static final Decimal DEFAULT_BASELINE_CREDITS = 5000;

    @TestVisible
    private static DigitalWalletTelemetryService testTelemetryServiceOverride;

    /**
     * @description Schedulable entry point executing a single bulkified watchdog anomaly scan.
     * @param sc Salesforce SchedulableContext supplied by the scheduler runtime.
     */
    public void execute(SchedulableContext sc) {
        executeWatchdogScan();
    }

    /**
     * @description Executes a single bulkified watchdog scan across all active agents and returns
     *              the count of evaluated burn-rate anomalies.
     * @return Number of evaluated anomalies processed during the scan.
     */
    public static Integer executeWatchdogScan() {
        DigitalWalletTelemetryService telemetrySvc = resolveTelemetryService();
        Date todayUtc = Date.today();
        List<DigitalWalletTelemetryService.TelemetryUsageRow> rows =
            telemetrySvc.getUsageTelemetryFromDlo(todayUtc.addDays(-1), todayUtc, null);
        List<DigitalWalletTelemetryService.BurnRateAnomaly> anomalies =
            telemetrySvc.detectBurnRateAnomalies(rows, DEFAULT_BASELINE_CREDITS);
        return FinOpsWatchdogHelper.processDetectedAnomalies(anomalies);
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
