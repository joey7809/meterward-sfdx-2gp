/**
 * @description Nightly Schedulable wrapper for FinOpsStorageRetentionBatch.
 *              Keeps MeterWard's Salesforce Data Storage footprint bounded while honoring
 *              the 35-day minimum INFO retention floor and financial-close / dispute holds.
 */
public with sharing class FinOpsStorageRetentionScheduler implements Schedulable {

    public static final String DEFAULT_NIGHTLY_CRON = '0 15 2 * * ?';
    public static final String DEFAULT_JOB_NAME = 'MeterWard_Nightly_Storage_Retention';

    private final Integer retentionDays;

    /**
     * @description Default constructor using FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS (35d).
     */
    public FinOpsStorageRetentionScheduler() {
        this(FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS);
    }

    /**
     * @description Constructs a scheduler with an explicit INFO telemetry retention window (clamped >= 35d).
     * @param infoRetentionDays Number of days to retain INFO telemetry logs before pruning.
     */
    public FinOpsStorageRetentionScheduler(Integer infoRetentionDays) {
        Integer requested = (infoRetentionDays == null)
            ? FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            : infoRetentionDays;
        this.retentionDays = Math.max(FinOpsStorageRetentionBatch.MIN_INFO_RETENTION_DAYS, requested);
    }

    /**
     * @description Executes the nightly storage retention batch job in chunks of 200 records.
     * @param sc SchedulableContext supplied by the Salesforce scheduler runtime.
     */
    public void execute(SchedulableContext sc) {
        Database.executeBatch(new FinOpsStorageRetentionBatch(this.retentionDays), 200);
    }

    /**
     * @description Convenience helper to schedule nightly storage pruning at 02:15 org time.
     * @param infoRetentionDays Retention window in days for INFO telemetry rows (enforced >= 35d).
     * @return CronTrigger job Id.
     */
    public static Id scheduleNightly(Integer infoRetentionDays) {
        return System.schedule(
            DEFAULT_JOB_NAME,
            DEFAULT_NIGHTLY_CRON,
            new FinOpsStorageRetentionScheduler(infoRetentionDays)
        );
    }
}
