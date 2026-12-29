// FinOpsLeakInspector.apex — 60-Second Read-Only Credit Leak Diagnostic (MIT)
// Zero DML | Zero Callouts | Paste in Developer Console -> Execute Anonymous
Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
List<String> out = new List<String>();
Integer score = 0;
Organization org = [SELECT Name, IsSandbox FROM Organization LIMIT 1];
out.add('====================================================================');
out.add('  AGENTFORCE & DATA 360 CREDIT LEAK INSPECTOR (100% READ-ONLY)');
out.add('  Org: ' + org.Name + ' | Sandbox: ' + org.IsSandbox + ' | 0 DML / 0 Callouts');
out.add('====================================================================');

// 1. Active BotVersion vs Guardrail Wrapper Check (max +25 pts)
Integer guards = [SELECT COUNT() FROM ApexClass WHERE Name LIKE '%Guardrail%' OR Name LIKE '%CircuitBreaker%' OR Name LIKE '%FinOps%'];
Integer bots = 0;
List<String> botNames = new List<String>();
if (gd.containsKey('botversion')) {
    try {
        for (SObject b : Database.query('SELECT Id, BotDefinition.DeveloperName, VersionNumber FROM BotVersion WHERE Status = \'Active\' LIMIT 100')) {
            bots++;
            SObject d = b.getSObject('BotDefinition');
            botNames.add((d != null ? String.valueOf(d.get('DeveloperName')) : String.valueOf(b.get('Id'))) + ' v' + b.get('VersionNumber'));
        }
    } catch (Exception e) { out.add('[INFO] BotVersion query skipped: ' + e.getMessage()); }
}
if (bots > 0 && guards == 0) {
    Integer pts = Math.min(25, 11 + (bots * 4));
    score += pts;
    out.add('[P0 CRITICAL +' + pts + '] ' + bots + ' active BotVersion(s) with ZERO guardrail wrapper: ' + String.join(botNames, ', '));
} else {
    out.add('[OK] Active BotVersions: ' + bots + ' | Guardrail Classes: ' + guards);
}

// 2. 10x Flow & Apex Trigger Trap Surface (USD 0.01 -> USD 0.10) (max +25 pts)
Integer afterFlows = [SELECT COUNT() FROM FlowDefinitionView WHERE IsActive = true AND TriggerType = 'RecordAfterSave'];
Integer coreTrigs = [SELECT COUNT() FROM ApexTrigger WHERE Status = 'Active' AND TableEnumOrId IN ('Case','Lead','Contact','Account','Opportunity','MessagingSession')];
if ((afterFlows > 0 || coreTrigs > 0) && guards == 0) {
    Integer pts = Math.min(25, 10 + Math.min(15, (afterFlows / 3) + (coreTrigs * 2)));
    score += pts;
    out.add('[P0 CRITICAL +' + pts + '] 10x Trap Surface: ' + afterFlows + ' RecordAfterSave Flow(s), ' + coreTrigs + ' core Apex Trigger(s) unguarded.');
} else {
    out.add('[OK] RecordAfterSave Flows: ' + afterFlows + ' | Core Apex Triggers: ' + coreTrigs);
}

// 3. Digital Wallet / TenantConsumptionAlert Check (OFF by default) (max +20 pts)
Integer alerts = 0;
if (gd.containsKey('tenantconsumptionalert')) {
    try { alerts = Database.countQuery('SELECT COUNT() FROM TenantConsumptionAlert'); } catch (Exception e) {}
}
Integer walletFlows = [SELECT COUNT() FROM FlowDefinitionView WHERE IsActive = true AND (ApiName LIKE '%Consumption%' OR ApiName LIKE '%DigitalWallet%' OR ApiName LIKE '%BillingUsage%')];
if (alerts + walletFlows == 0) {
    score += 20;
    out.add('[P0 CRITICAL +20] Zero TenantConsumptionAlert/Digital Wallet Flows active (OFF by default; overages bill in arrears).');
} else {
    Integer pts = guards > 0 ? 0 : 6;
    score += pts;
    out.add((pts == 0 ? '[OK] ' : '[P2 MEDIUM +6] ') + (alerts + walletFlows) + ' native Digital Wallet alert(s) found (passive only without hard cap).');
}

// 4. Data 360 Data Streams & Calculated Insights (max +15 pts)
Integer streams = 0; Integer cxis = 0;
if (gd.containsKey('datastream')) { try { streams = Database.countQuery('SELECT COUNT() FROM DataStream'); } catch (Exception e) {} }
if (gd.containsKey('mktcalculatedinsight')) { try { cxis = Database.countQuery('SELECT COUNT() FROM MktCalculatedInsight'); } catch (Exception e) {} }
if (streams + cxis > 0) {
    Integer pts = Math.min(15, 6 + Math.min(9, (streams + cxis) * 2));
    score += pts;
    out.add('[P1 HIGH +' + pts + '] Data 360 footprint: ' + streams + ' DataStream(s), ' + cxis + ' CXI(s). Audit FULL_REFRESH / hourly idle runs.');
} else {
    out.add('[INFO] Data 360 DataStream/CXI not provisioned or inaccessible for current profile.');
}

// 5. TenantEnrichedUsageEvent__dll Data Space Mapping + Sandbox Blind Spot (max +15 pts)
Boolean dllExists = gd.containsKey('tenantenrichedusageevent__dll');
Boolean dllMapped = false;
if (gd.containsKey('dataspacemember')) {
    try { dllMapped = Database.countQuery('SELECT COUNT() FROM DataSpaceMember WHERE Name LIKE \'%TenantEnrichedUsageEvent%\'') > 0; } catch (Exception e) {}
}
if (!dllMapped) {
    score += 10;
    out.add('[P1 HIGH +10] TenantEnrichedUsageEvent__dll not mapped to Data Space (DLO present: ' + dllExists + '). Forensic SQL blocked.');
} else {
    out.add('[OK] TenantEnrichedUsageEvent__dll mapped to Data Space.');
}
if (org.IsSandbox) {
    score += 5;
    out.add('[P1 HIGH +5] SANDBOX BLIND SPOT: 16 Flex Credits (USD 0.08)/action burned while Digital Wallet is N/A in Sandboxes.');
}

Integer finalScore = Math.min(100, score);
String band = finalScore >= 75 ? 'CRITICAL' : (finalScore >= 50 ? 'HIGH' : (finalScore >= 25 ? 'MODERATE' : 'LOW'));
out.add('--------------------------------------------------------------------');
out.add('  FINOPS RISK SCORE: ' + finalScore + ' / 100 (' + band + ' EXPOSURE)');
out.add('  Rate Card: USD 500/100k Flex Credits | 20 Cr = USD 0.10 | Sandbox = 16 Cr (USD 0.08)');
out.add('====================================================================');
System.debug(LoggingLevel.INFO, '\n' + String.join(out, '\n'));
