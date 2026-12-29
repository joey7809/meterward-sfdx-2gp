/**
 * @description Centralized @IsTest data factory, mocks for IBotActivationGateway and
 *              ISqlQueryGateway, and least-privilege User/PermissionSet builders for
 *              deterministic >90% test coverage with zero SeeAllData=true.
 */
@IsTest
public class FinOpsTestDataFactory {

    /**
     * @description Parameter object defining fields for an in-memory FinOps_Budget_Policy__mdt record.
     */
    public class PolicySpec {
        public String devName;
        public String botApiName;
        public String costCenter;
        public Decimal dailyCap;
        public Decimal hourlyCap;
        public String actionMode;
        public Boolean autoKill = false;
    }

    /**
     * @description Parameter object defining fields for an in-memory Flex_Credit_Rate_Card__mdt record.
     */
    public class RateCardSpec {
        public String devName;
        public String actionType;
        public Decimal creditsPerUnit;
        public Decimal unitPriceUsd;
        public Decimal triggerMultiplier;
        public Boolean isSandbox = false;
    }

    /**
     * @description Deterministic mock for IBotActivationGateway avoiding live ConnectApi calls.
     */
    public class MockBotActivationGateway implements IBotActivationGateway {
        public Boolean allowManageBots = true;
        public Boolean shouldSucceed = true;
        public String errorMessage = 'Simulated ConnectApi outage';
        public List<Id> deactivatedVersionIds = new List<Id>();
        public List<String> deactivatedBotNames = new List<String>();

        /**
         * @description Simulates Layer 2 BotVersion deactivation and records invocation arguments.
         * @param botVersionId Target BotVersion Id.
         * @param botApiName   Target Bot API name.
         * @return Simulated BotActivationResult outcome.
         */
        public BotActivationResult deactivateBotVersion(Id botVersionId, String botApiName) {
            this.deactivatedVersionIds.add(botVersionId);
            this.deactivatedBotNames.add(botApiName);

            BotActivationResult res = new BotActivationResult();
            res.botVersionId = botVersionId == null ? null : String.valueOf(botVersionId);
            res.botApiName = botApiName;
            res.latencyMs = 1420;
            if (this.shouldSucceed) {
                res.success = true;
                res.previousStatus = 'Active';
                res.newStatus = 'InActive';
            } else {
                res.success = false;
                res.errorMessage = this.errorMessage;
            }
            return res;
        }

        /**
         * @description Returns the configured mock Manage Bots permission state.
         * @param userId User Id being evaluated.
         * @return Configured allowManageBots flag.
         */
        public Boolean hasManageBotsPermission(Id userId) {
            return this.allowManageBots;
        }
    }

    /**
     * @description Deterministic mock for ISqlQueryGateway avoiding Data 360 / Digital Wallet org coupling.
     */
    public class MockSqlQueryGateway implements ISqlQueryGateway {
        public List<Map<String, Object>> mockRows = new List<Map<String, Object>>();
        public Map<String, Object> mockWalletOutput = new Map<String, Object>{
            'available' => true,
            'entitledCredits' => 5000000,
            'consumedCredits' => 1250000,
            'statusNote' => 'Mock Digital Wallet Snapshot'
        };
        public Boolean dloAccessible = true;
        public List<String> capturedSqlQueries = new List<String>();

        /**
         * @description Validates SQL against DefaultSqlQueryGateway allowlist and returns mock rows.
         * @param sqlQuery   Read-only ANSI SQL query to validate and capture.
         * @param bindParams Optional query bind metadata.
         * @return Configured list of mock telemetry rows.
         */
        public List<Map<String, Object>> executeDataCloudSql(String sqlQuery, Map<String, Object> bindParams) {
            DefaultSqlQueryGateway.validateReadOnlyTelemetrySql(sqlQuery);
            this.capturedSqlQueries.add(sqlQuery);
            return this.mockRows;
        }

        /**
         * @description Returns configured mock Digital Wallet computeConsumption outputs.
         * @param inputs Invocation parameters for computeConsumption.
         * @return Configured mockWalletOutput map.
         */
        public Map<String, Object> invokeComputeConsumption(Map<String, Object> inputs) {
            return this.mockWalletOutput;
        }

        /**
         * @description Returns configured mock DLO accessibility flag.
         * @return Configured dloAccessible flag.
         */
        public Boolean isTelemetryDloAccessible() {
            return this.dloAccessible;
        }
    }

    /**
     * @description Creates a test User with appropriate profile (System Administrator for FinOps_Guard_Admin
     *              to mirror real Org Default Custom Setting administration, and Minimum Access - Salesforce
     *              for least-privilege FinOps_Guard_Auditor verification) and assigns the Permission Set.
     * @param aliasTag          Short alias prefix (max 4 chars).
     * @param permissionSetName API name of PermissionSet ('FinOps_Guard_Admin' or 'FinOps_Guard_Auditor').
     * @return Inserted User ready for System.runAs().
     */
    public static User createUserWithPermissionSet(String aliasTag, String permissionSetName) {
        Boolean isAdminSet = (permissionSetName == 'FinOps_Guard_Admin');
        List<Profile> profiles = isAdminSet
            ? [SELECT Id, Name FROM Profile WHERE Name = 'System Administrator' LIMIT 1]
            : [
                SELECT Id, Name
                FROM Profile
                WHERE Name IN ('Minimum Access - Salesforce', 'Standard User')
                ORDER BY Name ASC
                LIMIT 2
            ];
        Id chosenProfileId = profiles[0].Id;
        if (!isAdminSet) {
            for (Profile p : profiles) {
                if (p.Name == 'Minimum Access - Salesforce') {
                    chosenProfileId = p.Id;
                    break;
                }
            }
        }

        String uniqueToken = String.valueOf(Crypto.getRandomInteger()).replace('-', '').left(8);
        User testUser = new User(
            FirstName = 'FinOps',
            LastName = aliasTag + uniqueToken,
            Alias = (aliasTag + uniqueToken).left(8),
            Email = aliasTag + '.' + uniqueToken + '@finopsguard.test.invalid',
            Username = aliasTag + '.' + uniqueToken + '@finopsguard.test.invalid',
            TimeZoneSidKey = 'America/New_York',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            ProfileId = chosenProfileId
        );

        // Isolate setup object DML to avoid MIXED_DML_OPERATION with custom objects in caller tests
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert testUser;
            if (String.isNotBlank(permissionSetName)) {
                List<PermissionSet> permSets = [
                    SELECT Id
                    FROM PermissionSet
                    WHERE Name = :permissionSetName
                    LIMIT 1
                ];
                if (!permSets.isEmpty()) {
                    insert new PermissionSetAssignment(
                        AssigneeId = testUser.Id,
                        PermissionSetId = permSets[0].Id
                    );
                }
            }
        }
        return testUser;
    }

    /**
     * @description Builds an in-memory FinOps_Budget_Policy__mdt record via JSON deserialization.
     * @param spec PolicySpec defining policy metadata fields.
     * @return Deserialized FinOps_Budget_Policy__mdt test record.
     */
    public static FinOps_Budget_Policy__mdt buildPolicy(PolicySpec spec) {
        PolicySpec safe = (spec == null) ? new PolicySpec() : spec;
        Map<String, Object> raw = new Map<String, Object>{
            'DeveloperName' => safe.devName,
            'MasterLabel' => safe.devName,
            'Target_Bot_Api_Name__c' => safe.botApiName,
            'Department_Cost_Center__c' => safe.costCenter,
            'Daily_Credit_Cap__c' => safe.dailyCap,
            'Hourly_Action_Cap__c' => safe.hourlyCap,
            'Action_Mode__c' => safe.actionMode,
            'Auto_Kill_Enabled__c' => safe.autoKill,
            'Is_Active__c' => true,
            'Monthly_Budget_USD__c' => 6000.00,
            'Warning_Threshold_Pct__c' => 80.00
        };
        return (FinOps_Budget_Policy__mdt) JSON.deserialize(
            JSON.serialize(raw),
            FinOps_Budget_Policy__mdt.class
        );
    }

    /**
     * @description Builds an in-memory Flex_Credit_Rate_Card__mdt record via JSON deserialization.
     * @param spec RateCardSpec defining rate card metadata fields.
     * @return Deserialized Flex_Credit_Rate_Card__mdt test record.
     */
    public static Flex_Credit_Rate_Card__mdt buildRateCard(RateCardSpec spec) {
        RateCardSpec safe = (spec == null) ? new RateCardSpec() : spec;
        Map<String, Object> raw = new Map<String, Object>{
            'DeveloperName' => safe.devName,
            'MasterLabel' => safe.devName,
            'Action_Type__c' => safe.actionType,
            'Credits_Per_Unit__c' => safe.creditsPerUnit,
            'Unit_Price_USD__c' => safe.unitPriceUsd,
            'Trigger_Multiplier__c' => safe.triggerMultiplier,
            'Is_Sandbox_Rate__c' => safe.isSandbox
        };
        return (Flex_Credit_Rate_Card__mdt) JSON.deserialize(
            JSON.serialize(raw),
            Flex_Credit_Rate_Card__mdt.class
        );
    }

    /**
     * @description Returns a syntactically valid 18-char fake BotVersion Id (prefix 0X9).
     * @param seq Positive sequence number padded to form a unique BotVersion Id.
     * @return Syntactically valid Salesforce Id with prefix 0X9.
     */
    public static Id fakeBotVersionId(Integer seq) {
        String padded = String.valueOf(seq).leftPad(12, '0');
        return Id.valueOf('0X9' + padded);
    }
}
