/**
 * @description Nightly Schedulable wrapper for FinOpsStorageRetentionBatch.
 *              Keeps MeterWard's Salesforce Data Storage footprint bounded automatically.
 */
public with sharing class FinOpsStorageRetentionScheduler implements Schedulable {

    public static final String DEFAULT_NIGHTLY_CRON = '0 15 2 * * ?';
    public static final String DEFAULT_JOB_NAME = 'MeterWard_Nightly_Storage_Retention';

    private final Integer retentionDays;

    /**
     * @description Default constructor using FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS.
     */
    public FinOpsStorageRetentionScheduler() {
        this(FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS);
    }

    /**
     * @description Constructs a scheduler with an explicit INFO telemetry retention window.
     * @param infoRetentionDays Number of days to retain INFO telemetry logs before pruning.
     */
    public FinOpsStorageRetentionScheduler(Integer infoRetentionDays) {
        this.retentionDays = (infoRetentionDays == null)
            ? FinOpsStorageRetentionBatch.DEFAULT_INFO_RETENTION_DAYS
            : infoRetentionDays;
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
     * @param infoRetentionDays Retention window in days for INFO telemetry rows.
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
