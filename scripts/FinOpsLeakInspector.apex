// FinOpsLeakInspector.apex — Read-Only Salesforce FinOps Diagnostic (v2.5.1)
// License: MIT — see LICENSE-MIT-CLI.txt (covers standalone CLI/Apex diagnostic
//          utilities ONLY; force-app/ 2GP managed package is proprietary).
// Zero DML | Zero Callouts | Paste in Developer Console -> Execute Anonymous
Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
List<String> out = new List<String>();
Organization org = [SELECT Name, IsSandbox FROM Organization LIMIT 1];
out.add('====================================================================');
out.add('  AGENTFORCE & DATA 360 FINOPS DIAGNOSTIC v2.5.1 (100% READ-ONLY)');
out.add('  Org: ' + org.Name + ' | Sandbox: ' + org.IsSandbox + ' | 0 DML / 0 Callouts');
out.add('  License: MIT CLI (LICENSE-MIT-CLI.txt) | Per-Resource Coverage Mode');
out.add('====================================================================');

// NOTE (MW-15): Never infer global org protection from class names (FinOps/Guardrail/CircuitBreaker).
// Guardrail class presence is informational only; every resource below is evaluated individually.
Set<String> frameworkTriggers = new Set<String>{
    'FinOpsCircuitTripTrigger',
    'FinOpsUsagePulseTrigger'
};
Integer candidateGuardrailClasses = [
    SELECT COUNT()
    FROM ApexClass
    WHERE Name IN ('FinOpsGuardrailService', 'FinOpsGuardrailFacade')
];
out.add('[INFO] Candidate MeterWard guardrail service classes installed: ' + candidateGuardrailClasses
    + ' (presence alone does NOT verify any individual Bot, Flow, or Trigger calls them).');

// 1. Active BotVersions — SOQL cannot read bound action call graphs -> classify each as UNVERIFIED
Integer activeBots = 0;
List<String> unverifiedBots = new List<String>();
if (gd.containsKey('botversion')) {
    try {
        for (SObject b : Database.query('SELECT Id, BotDefinition.DeveloperName, VersionNumber FROM BotVersion WHERE Status = \'Active\' LIMIT 100')) {
            activeBots++;
            SObject d = b.getSObject('BotDefinition');
            String label = (d != null ? String.valueOf(d.get('DeveloperName')) : String.valueOf(b.get('Id'))) + ' v' + b.get('VersionNumber');
            unverifiedBots.add(label + ' [UNVERIFIED]');
        }
    } catch (Exception e) {
        out.add('[NOT_EVALUATED] BotVersion query skipped: ' + e.getMessage());
    }
}
if (activeBots > 0) {
    out.add('[UNVERIFIED] Active BotVersions: ' + activeBots + ' (0 verified protected / ' + activeBots + ' unverified in SOQL): ' + String.join(unverifiedBots, ', '));
    out.add('             Action: Export Bot/Flow/Apex metadata and run sf-credit-leak-scanner.mjs --project-dir for per-agent coverage.');
} else {
    out.add('[INFO] Active BotVersions: 0');
}

// 2. Per-Trigger Unfiltered DML-to-AI Fan-Out Inspection (evaluates each trigger Body individually!)
Integer protectedTriggers = 0;
Integer unprotectedTriggers = 0;
Integer unverifiedTriggers = 0;
Integer frameworkTrigCount = 0;
List<String> triggerFindings = new List<String>();
for (ApexTrigger t : [
    SELECT Name, TableEnumOrId, Body
    FROM ApexTrigger
    WHERE Status = 'Active'
    AND TableEnumOrId IN ('Case', 'Lead', 'Contact', 'Account', 'Opportunity', 'Order', 'MessagingSession', 'Task')
    LIMIT 200
]) {
    if (frameworkTriggers.contains(t.Name)) {
        frameworkTrigCount++;
        continue;
    }
    String body = t.Body;
    if (String.isBlank(body) || body.trim() == '(hidden)') {
        unverifiedTriggers++;
        triggerFindings.add(t.Name + ' (' + t.TableEnumOrId + ') [UNVERIFIED - hidden body]');
        continue;
    }
    String lowerBody = body.toLowerCase();
    Boolean invokesGuardrail = lowerBody.contains('finopsguardrailservice.checkbudget')
        || lowerBody.contains('finopsguardrailservice.evaluateguardrail')
        || lowerBody.contains('finopsguardrailfacade.checkbudget')
        || lowerBody.contains('finopsguardrailfacade.evaluateguardrail');
    Boolean dispatchesAsyncOrAi = lowerBody.contains('system.enqueuejob')
        || lowerBody.contains('eventbus.publish')
        || lowerBody.contains('einsteinllm')
        || lowerBody.contains('generatepromptresponse')
        || lowerBody.contains('invocable.action');
    if (invokesGuardrail) {
        protectedTriggers++;
    } else if (dispatchesAsyncOrAi) {
        unprotectedTriggers++;
        triggerFindings.add(t.Name + ' (' + t.TableEnumOrId + ') [UNPROTECTED - DML-to-AI/Async fan-out risk]');
    } else {
        unverifiedTriggers++;
    }
}
out.add('[PER-RESOURCE TRIGGERS] Protected: ' + protectedTriggers
    + ' | Unprotected (AI/Async fan-out): ' + unprotectedTriggers
    + ' | Unverified/Standard: ' + unverifiedTriggers
    + ' | Framework: ' + frameworkTrigCount);
if (!triggerFindings.isEmpty()) {
    out.add('  Trigger details: ' + String.join(triggerFindings, '; '));
}

// 3. Per-Class Customer AI/Invocable Apex Inspection (Body-level check; excludes @IsTest & framework)
Integer protectedApex = 0;
Integer unprotectedApex = 0;
Integer unverifiedApex = 0;
List<String> unprotectedApexNames = new List<String>();
for (ApexClass cls : [
    SELECT Name, Body
    FROM ApexClass
    WHERE NamespacePrefix = null
    AND Status = 'Active'
    LIMIT 200
]) {
    if (cls.Name.startsWith('FinOps') || cls.Name.startsWith('CfoChargeback') || cls.Name.startsWith('InvoiceDispute') || cls.Name.startsWith('DigitalWallet') || cls.Name.startsWith('AgentKillSwitch') || cls.Name.endsWith('Test')) {
        continue;
    }
    String body = cls.Body;
    if (String.isBlank(body) || body.trim() == '(hidden)') {
        continue;
    }
    String lowerBody = body.toLowerCase();
    if (lowerBody.contains('@istest')) {
        continue;
    }
    Boolean callsAiOrInvocable = lowerBody.contains('connectapi.einsteinllm')
        || lowerBody.contains('generatemessagesforprompttemplate')
        || lowerBody.contains('@invocablemethod');
    if (!callsAiOrInvocable) {
        continue;
    }
    Boolean invokesGuardrail = lowerBody.contains('finopsguardrailservice.checkbudget')
        || lowerBody.contains('finopsguardrailservice.evaluateguardrail')
        || lowerBody.contains('finopsguardrailfacade.checkbudget')
        || lowerBody.contains('finopsguardrailfacade.evaluateguardrail');
    if (invokesGuardrail) {
        protectedApex++;
    } else {
        unprotectedApex++;
        unprotectedApexNames.add(cls.Name + ' [UNPROTECTED]');
    }
}
out.add('[PER-RESOURCE AI/INVOCABLE APEX] Protected: ' + protectedApex
    + ' | Unprotected: ' + unprotectedApex
    + ' | Unverified: ' + unverifiedApex);
if (!unprotectedApexNames.isEmpty()) {
    out.add('  Unprotected classes: ' + String.join(unprotectedApexNames, ', '));
}

// 4. RecordAfterSave Flows — FlowDefinitionView cannot inspect XML entry filters or loops -> UNVERIFIED surface
Integer afterFlows = [SELECT COUNT() FROM FlowDefinitionView WHERE IsActive = true AND TriggerType = 'RecordAfterSave'];
out.add('[FAN-OUT SURFACE] Active RecordAfterSave Flows: ' + afterFlows
    + ' [UNVERIFIED — high-frequency candidate surface != proven wasted spend; verify entry filters/ISCHANGED and guardrails in local Flow XML].');

// 5. Digital Wallet / TenantConsumptionAlert Check
Integer alerts = 0;
Boolean alertsChecked = false;
if (gd.containsKey('tenantconsumptionalert')) {
    try {
        alerts = Database.countQuery('SELECT COUNT() FROM TenantConsumptionAlert');
        alertsChecked = true;
    } catch (Exception e) {
        out.add('[NOT_EVALUATED] TenantConsumptionAlert query error: ' + e.getMessage());
    }
}
Integer walletFlows = [SELECT COUNT() FROM FlowDefinitionView WHERE IsActive = true AND (ApiName LIKE '%Consumption%' OR ApiName LIKE '%DigitalWallet%' OR ApiName LIKE '%BillingUsage%')];
if (alerts + walletFlows == 0) {
    out.add((alertsChecked ? '[CONTROL GAP] ' : '[INFO] ') + 'Zero TenantConsumptionAlert/Digital Wallet threshold Flows active (native alerts are notification-only and require explicit activation).');
} else {
    out.add('[OK] ' + (alerts + walletFlows) + ' native Digital Wallet alert(s) found (verify active Default Workflow User; native alerts do not hard-stop overages).');
}

// 6. Data 360 Data Streams & Calculated Insights (tiered consumption — high frequency != proven waste)
Integer streams = 0;
Integer cxis = 0;
if (gd.containsKey('datastream')) { try { streams = Database.countQuery('SELECT COUNT() FROM DataStream'); } catch (Exception e) {} }
if (gd.containsKey('mktcalculatedinsight')) { try { cxis = Database.countQuery('SELECT COUNT() FROM MktCalculatedInsight'); } catch (Exception e) {} }
if (streams + cxis > 0) {
    out.add('[INFO] Data 360 footprint: ' + streams + ' DataStream(s), ' + cxis + ' CXI(s). Audit FULL_REFRESH / hourly schedules against actual downstream usage and contracted Data 360 tiers.');
} else {
    out.add('[NOT_EVALUATED] Data 360 DataStream/CXI not provisioned or inaccessible for current user.');
}

// 7. TenantEnrichedUsageEvent__dll Data Space Mapping + Sandbox Context
Boolean dllExists = gd.containsKey('tenantenrichedusageevent__dll');
Boolean dllMapped = false;
Boolean dsmChecked = false;
if (gd.containsKey('dataspacemember')) {
    try {
        dllMapped = Database.countQuery('SELECT COUNT() FROM DataSpaceMember WHERE Name LIKE \'%TenantEnrichedUsageEvent%\'') > 0;
        dsmChecked = true;
    } catch (Exception e) {
        out.add('[NOT_EVALUATED] DataSpaceMember query skipped: ' + e.getMessage());
    }
}
if (dsmChecked && !dllMapped) {
    out.add('[CONTROL GAP] TenantEnrichedUsageEvent__dll not mapped to Data Space (DLO present: ' + dllExists + '). Granular usage reconciliation requires Data Space mapping.');
} else if (dllMapped) {
    out.add('[OK] TenantEnrichedUsageEvent__dll mapped to Data Space.');
}
if (org.IsSandbox) {
    out.add('[SANDBOX NOTICE] Under usage-based Flex Credit plans, sandbox Agentforce actions consume 16 Flex Credits (USD 0.08 list)/action from shared tenant entitlements; verify contract and production Digital Wallet rollup.');
}

out.add('--------------------------------------------------------------------');
out.add('  EVIDENCE NOTICE: High invocation frequency / unverified metadata != proven wasted spend.');
out.add('  Illustrative List Reference (UNVERIFIED — confirm contracted Order Form rates):');
out.add('    Standard Agentforce Action: 20 cr prod / 16 cr sandbox | Voice: 30 cr prod / 24 cr sandbox (or per-min)');
out.add('    Registered External/Simple Agent metering: 2 cr where applicable | Data 360: tiered consumption');
out.add('====================================================================');
System.debug(LoggingLevel.INFO, '\n' + String.join(out, '\n'));
