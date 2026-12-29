#!/usr/bin/env node
/**
 * Pre-Deploy CI/CD Credit-Diff Estimator (MeterWard v2 Anti-Sherlocking Moat #1)
 * ------------------------------------------------------------------------
 * 100% Local Zero-Egress Static Analyzer for Salesforce Agentforce & Data 360 PRs.
 * Zero external npm dependencies (pure Node.js >= 20 ESM).
 *
 * Detects before deployment:
 *  1. RULE-01-TRIGGER-TRAP-10X      : Simple Action (2 Flex Credits / USD 0.01) ->
 *                                     Trigger/Flow Cascade (20 Flex Credits / USD 0.10 = 10x explosion)
 *  2. RULE-02-ASYNC-RECURSION-LOOP  : Queueable self-chaining, Platform Events in loops,
 *                                     Flow loops calling Prompt Builder / GenAI actions
 *  3. RULE-03-AGGRESSIVE-DATASTREAM : High-frequency FULL_REFRESH Data 360 streams burning idle credits 24/7
 *  4. RULE-04-MISSING-GUARDRAIL     : Credit-burning Apex/Flow/GenAiFunction/Prompt missing
 *                                     FinOpsGuardrailService.checkBudget() inline protection (<50ms, 0 extra credits)
 *
 * Calibrated to Salesforce Official 2026 Flex Credits Rate Card:
 *  - USD 500 per 100,000 Flex Credits (USD 0.005 / credit)
 *  - Simple Action: 2 credits (USD 0.01) | Triggered/Flow Action: 20 credits (USD 0.10)
 *  - Voice Action: 30 credits (USD 0.15) | Sandbox Action: 16 credits (USD 0.08 - invisible in Digital Wallet)
 */

import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const RATE_CARD = Object.freeze({
    USD_PER_CREDIT: 0.005, // USD 500 per 100,000 Flex Credits
    SIMPLE_ACTION_CREDITS: 2,
    TRIGGER_TRAP_ACTION_CREDITS: 20,
    TRIGGER_TRAP_DELTA_CREDITS: 18, // 2 -> 20 (10x)
    SANDBOX_ACTION_CREDITS: 16, // Blind in native Digital Wallet
    PROMPT_LOOP_AVG_ITERATIONS: 25,
    PROMPT_ACTION_CREDITS: 20,
    ASYNC_RECURSION_RUNAWAY_FACTOR: 40,
    DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN: 180,
    DATASTREAM_INCREMENTAL_CREDITS_PER_RUN: 25
});

const SUPPORTED_SUFFIXES = [
    '.flow-meta.xml',
    '.cls',
    '.trigger',
    '.genAiFunction-meta.xml',
    '.promptTemplate-meta.xml',
    '.dataStream-meta.xml'
];

const SEVERITY_RANK = Object.freeze({ PASS: 0, WARN: 1, BLOCK: 2 });

function formatNumber(num, decimals = 0) {
    return Number(num || 0).toLocaleString('en-US', {
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals
    });
}

function formatUsd(amount) {
    return `USD ${formatNumber(amount, 2)}`;
}

function isSupportedMetadataFile(filePath) {
    const normalized = filePath.toLowerCase();
    return SUPPORTED_SUFFIXES.some((suffix) => normalized.endsWith(suffix.toLowerCase()));
}

function getMetadataKind(filePath) {
    const lower = filePath.toLowerCase();
    if (lower.endsWith('.flow-meta.xml')) return 'Flow';
    if (lower.endsWith('.cls')) return 'ApexClass';
    if (lower.endsWith('.trigger')) return 'ApexTrigger';
    if (lower.endsWith('.genaifunction-meta.xml')) return 'GenAiFunction';
    if (lower.endsWith('.prompttemplate-meta.xml')) return 'PromptTemplate';
    if (lower.endsWith('.datastream-meta.xml')) return 'DataStream';
    return 'Unknown';
}

function collectFilesRecursively(targetDir) {
    const results = [];
    if (!fs.existsSync(targetDir)) return results;
    const entries = fs.readdirSync(targetDir, { withFileTypes: true });
    for (const entry of entries) {
        if (entry.name === 'node_modules' || entry.name === '.git' || entry.name === '.sfdx') {
            continue;
        }
        const fullPath = path.join(targetDir, entry.name);
        if (entry.isDirectory()) {
            results.push(...collectFilesRecursively(fullPath));
        } else if (entry.isFile() && isSupportedMetadataFile(fullPath)) {
            results.push(fullPath);
        }
    }
    return results.sort();
}

function validateGitRef(baseRef) {
    if (
        !baseRef ||
        baseRef.startsWith('-') ||
        !/^[a-zA-Z0-9._/^~@{}-]{1,128}$/.test(baseRef)
    ) {
        throw new Error(
            `Invalid --git-diff base ref "${baseRef}". Must not start with '-' and may contain only safe Git ref characters.`
        );
    }
}

function collectGitDiffFiles(baseRef, cwd) {
    validateGitRef(baseRef);
    try {
        const output = execFileSync(
            'git',
            ['diff', '--name-only', '--diff-filter=ACMR', `${baseRef}...HEAD`, '--'],
            { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }
        );
        return output
            .split(/\r?\n/)
            .map((line) => line.trim())
            .filter(Boolean)
            .filter(isSupportedMetadataFile)
            .map((rel) => path.resolve(cwd, rel))
            .filter((abs) => fs.existsSync(abs));
    } catch (err) {
        throw new Error(`Unable to compute git diff against "${baseRef}": ${err.message}`);
    }
}

function escapeMdCell(value) {
    return String(value ?? '')
        .replace(/`/g, "'")
        .replace(/\|/g, '\\|')
        .replace(/[\r\n]+/g, ' ');
}

function findLineNumber(content, regex) {
    const match = regex.exec(content);
    if (!match) return { line: 1, excerpt: '' };
    const prefix = content.slice(0, match.index);
    const line = prefix.split(/\r?\n/).length;
    const lines = content.split(/\r?\n/);
    const excerpt = (lines[line - 1] || '').trim().slice(0, 140);
    return { line, excerpt };
}

function stripCommentsAndDescriptions(content, kind) {
    if (kind === 'ApexClass' || kind === 'ApexTrigger') {
        return content
            .replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\r\n]/g, ' '))
            .replace(/\/\/[^\r\n]*/g, (m) => ' '.repeat(m.length));
    }
    // Strip XML comments and <description> metadata prose while preserving line numbers
    return content
        .replace(/<!--[\s\S]*?-->/g, (m) => m.replace(/[^\r\n]/g, ' '))
        .replace(/<description>[\s\S]*?<\/description>/gi, (m) => m.replace(/[^\r\n]/g, ' '));
}

function hasGuardrailWrapper(content, kind) {
    const executable = stripCommentsAndDescriptions(content, kind);
    if (kind === 'ApexClass' || kind === 'ApexTrigger') {
        return /\bFinOpsGuardrailService\s*\.\s*(checkBudget|checkBudgetBulk|evaluateGuardrail)\s*\(/i.test(
            executable
        );
    }
    if (kind === 'Flow') {
        return (
            /<actionName>[^<]*(FinOpsGuardrail|evaluateGuardrail|FinOps_Guardrail)[^<]*<\/actionName>/i.test(
                executable
            ) ||
            /<flowName>[^<]*(FinOps_Guardrail|MeterWard_Budget_Check)[^<]*<\/flowName>/i.test(executable)
        );
    }
    if (kind === 'GenAiFunction' || kind === 'PromptTemplate') {
        return /<(invocationTarget|templateDataProviders|content)>[\s\S]*?(FinOpsGuardrailService|FinOps_Guardrail|evaluateGuardrail)/i.test(
            executable
        );
    }
    return false;
}

function isTestApexClass(content, filePath) {
    const base = path.basename(filePath).toLowerCase();
    return /@isTest\b/i.test(content) || base.endsWith('test.cls');
}

const CORE_FRAMEWORK_FILES = new Set([
    'agentkillswitchhelper.cls',
    'agentkillswitchqueueable.cls',
    'botactivationresult.cls',
    'cfochargebackmodelhelper.cls',
    'cfochargebackqueueable.cls',
    'cfochargebackrolluphelper.cls',
    'connectapibotactivationgateway.cls',
    'defaultsqlquerygateway.cls',
    'digitalwallettelemetryhelper.cls',
    'digitalwallettelemetryservice.cls',
    'finopsalertdeliveryhelper.cls',
    'finopsalertdispatcher.cls',
    'finopsanomalywatchdogscheduler.cls',
    'finopscircuittriptrigger.trigger',
    'finopscircuittriptriggerhandler.cls',
    'finopscommandaudithelper.cls',
    'finopscommandcircuithelper.cls',
    'finopscommandcontroller.cls',
    'finopscommandfinancehelper.cls',
    'finopscommandsummaryhelper.cls',
    'finopsguardrailcachehelper.cls',
    'finopsguardrailcontrolhelper.cls',
    'finopsguardraildecisionhelper.cls',
    'finopsguardrailevaluator.cls',
    'finopsguardrailpolicyhelper.cls',
    'finopsguardrailruntimehelper.cls',
    'finopsguardrailservice.cls',
    'finopspostinstallhandler.cls',
    'finopsstorageretentionbatch.cls',
    'finopsstorageretentionscheduler.cls',
    'finopsusagepulsetrigger.trigger',
    'finopsusagepulsetriggerhandler.cls',
    'finopswatchdoghelper.cls',
    'ibotactivationgateway.cls',
    'invoicedisputeaudithelper.cls',
    'invoicedisputeauditservice.cls',
    'invoicedisputeevidencehelper.cls',
    'isqlquerygateway.cls'
]);

function isFinOpsFrameworkFile(relPath) {
    const base = path.basename(relPath).toLowerCase();
    return CORE_FRAMEWORK_FILES.has(base);
}

function analyzeApexClass(content, relPath, options) {
    const findings = [];
    if (isTestApexClass(content, relPath)) {
        return {
            file: relPath,
            kind: 'ApexClass (Test)',
            guardrailProtected: true,
            findings: [],
            monthlyDeltaCredits: 0,
            monthlyDeltaUsd: 0,
            sandboxTestRunCredits: 0,
            severity: 'PASS'
        };
    }
    if (isFinOpsFrameworkFile(relPath)) {
        return {
            file: relPath,
            kind: 'ApexClass (FinOps Core)',
            guardrailProtected: true,
            findings: [],
            monthlyDeltaCredits: 0,
            monthlyDeltaUsd: 0,
            sandboxTestRunCredits: 0,
            severity: 'PASS'
        };
    }

    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'ApexClass');
    const hasGuardrail = hasGuardrailWrapper(content, 'ApexClass');
    const isInvocable = /@InvocableMethod\b/i.test(executable);
    const isQueueable = /implements\s+[^{]*\bQueueable\b/i.test(executable);
    const isPureInterface = /^\s*(global|public)\s+interface\s+/im.test(executable);
    if (isPureInterface) {
        return {
            file: relPath,
            kind: 'ApexClass (Interface)',
            guardrailProtected: true,
            findings: [],
            monthlyDeltaCredits: 0,
            monthlyDeltaUsd: 0,
            sandboxTestRunCredits: 0,
            severity: 'PASS'
        };
    }
    const strippedZeroCredit = executable.replace(
        /createStandardAction\s*\(\s*['"]computeConsumption['"]\s*\)/gi,
        ''
    );
    const usesLlmOrAgent = /(ConnectApi\.EinsteinLLM|generateMessagesForPromptTemplate|AiAgentRuntime|Invocable\.Action\.createCustomAction|createStandardAction\s*\(\s*['"](generatePromptResponse|createAiAgent|runAgent))/i.test(
        strippedZeroCredit
    );
    const hasDml = /\b(insert|update|upsert|delete)\s+[a-zA-Z_]|Database\.(insert|update|upsert|delete)\s*\(/i.test(
        executable
    );
    const hasEnqueueJob = /System\.enqueueJob\s*\(/i.test(executable);
    const hasEventPublish = /EventBus\.publish\s*\(/i.test(executable);
    const hasLoop = /\b(for|while)\s*\(/i.test(executable);

    // RULE-01: 10x Trigger/Flow Trap on @InvocableMethod Agent Actions
    if (isInvocable && (hasDml || hasEventPublish || /Flow\.Interview/i.test(executable))) {
        const loc = findLineNumber(
            executable,
            /\b(insert|update|upsert|delete)\s+[a-zA-Z_]|Database\.(insert|update|upsert|delete)|EventBus\.publish|Flow\.Interview/i
        );
        const deltaCredits = monthlyVol * RATE_CARD.TRIGGER_TRAP_DELTA_CREDITS;
        findings.push({
            ruleId: 'RULE-01-TRIGGER-TRAP-10X',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: '10x Trigger/Flow Credit Trap in @InvocableMethod Agent Action',
            detail:
                `Invocable Agentforce action executes DML/EventBus directly, escalating metering from simple action ` +
                `(${RATE_CARD.SIMPLE_ACTION_CREDITS} Flex Credits / USD 0.01) to cascading Flow/Trigger automation ` +
                `(${RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS} Flex Credits / USD 0.10 per invocation = 10x burn).`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Gate DML/cascade behind FinOpsGuardrailService.checkBudget(req) using GuardrailRequest (botApiName, actionUnits = requests.size()) ` +
                `and aggregate writes asynchronously via bulkified handlers.`
        });
    }

    // RULE-02: Async Recursion / Queueable Chaining / Loop-driven Event or AI Calls
    const asyncChainingRisk =
        (isQueueable && hasEnqueueJob) ||
        (isInvocable && hasEnqueueJob) ||
        (hasLoop && (hasEnqueueJob || hasEventPublish || usesLlmOrAgent));

    if (asyncChainingRisk) {
        const loc = findLineNumber(
            executable,
            /System\.enqueueJob|EventBus\.publish|ConnectApi\.EinsteinLLM|generateMessagesForPromptTemplate/i
        );
        const runawayCredits =
            Math.round(monthlyVol * 0.25) *
            RATE_CARD.PROMPT_ACTION_CREDITS *
            (hasGuardrail ? 2 : RATE_CARD.ASYNC_RECURSION_RUNAWAY_FACTOR / 4);
        findings.push({
            ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Unbounded Async Fan-Out / Queueable Chaining Risk',
            detail:
                `Async execution (${hasEnqueueJob ? 'System.enqueueJob' : 'EventBus/LLM loop'}) can spawn runaway ` +
                `execution cascades outside Digital Wallet's hours-long alerting latency, burning thousands of Flex Credits before human intervention.`,
            monthlyDeltaCredits: runawayCredits,
            monthlyDeltaUsd: runawayCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Enforce a max recursion depth counter AND invoke FinOpsGuardrailService.checkBudget(req) (GuardrailRequest with botApiName & actionUnits) ` +
                `at the start of execute(QueueableContext) so Layer 1 halts runaway chains in <50ms at 0 extra Flex Credits.`
        });
    }

    // RULE-04: Missing FinOpsGuardrailService.checkBudget() wrapper
    const isCreditBearingApex = isInvocable || usesLlmOrAgent || (isQueueable && (hasDml || hasEnqueueJob));
    if (isCreditBearingApex && !hasGuardrail) {
        const loc = findLineNumber(executable, /@InvocableMethod|implements\s+[^{]*Queueable|ConnectApi\.EinsteinLLM/i);
        const unguardedCredits = Math.round(monthlyVol * 0.5) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS;
        findings.push({
            ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
            severity: 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Missing Inline FinOpsGuardrailService.checkBudget() Wrapper',
            detail:
                `Credit-consuming Apex entry point lacks Layer 1 inline guardrail protection. ` +
                `Without checkBudget(), Salesforce Digital Wallet will NOT stop execution at 100% and will bill overages in arrears.`,
            monthlyDeltaCredits: unguardedCredits,
            monthlyDeltaUsd: unguardedCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Add at method entry: FinOpsGuardrailService.GuardrailRequest req = new FinOpsGuardrailService.GuardrailRequest(); req.botApiName = 'Bot_Api_Name'; req.actionUnits = requests.size(); FinOpsGuardrailService.GuardrailDecision decision = FinOpsGuardrailService.checkBudget(req); if (!decision.allowed) { return blockedResponse; }`
        });
    }

    return summarizeFileResult(relPath, 'ApexClass', hasGuardrail, findings, isCreditBearingApex ? monthlyVol : 0);
}

function analyzeApexTrigger(content, relPath, options) {
    const findings = [];
    if (isFinOpsFrameworkFile(relPath)) {
        return {
            file: relPath,
            kind: 'ApexTrigger (FinOps Core)',
            guardrailProtected: true,
            findings: [],
            monthlyDeltaCredits: 0,
            monthlyDeltaUsd: 0,
            sandboxTestRunCredits: 0,
            severity: 'PASS'
        };
    }
    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'ApexTrigger');
    const hasGuardrail = hasGuardrailWrapper(content, 'ApexTrigger');
    const triggersAiOrAsync =
        /(ConnectApi\.EinsteinLLM|generateMessagesForPromptTemplate|System\.enqueueJob|@future|EventBus\.publish|Invocable\.Action)/i.test(
            executable
        );
    const hasLoopCall = /\bfor\s*\([\s\S]*?\{[\s\S]*?(System\.enqueueJob|EventBus\.publish|ConnectApi)/i.test(
        executable
    );

    if (triggersAiOrAsync) {
        const loc = findLineNumber(
            executable,
            /System\.enqueueJob|EventBus\.publish|ConnectApi\.EinsteinLLM|Invocable\.Action/i
        );
        const deltaCredits = monthlyVol * RATE_CARD.TRIGGER_TRAP_DELTA_CREDITS;
        findings.push({
            ruleId: 'RULE-01-TRIGGER-TRAP-10X',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Apex Trigger Escalating DML into Agentforce/Async Credit Burn (10x Trap)',
            detail:
                `Trigger fires AI/async processing directly on DML events. Every agent record update cascades into 20 Flex Credits ` +
                `(USD 0.10) instead of 2 Flex Credits (USD 0.01) and multiplies under bulk Data Loader imports.`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Guard trigger handler with static recursion prevention AND FinOpsGuardrailService.checkBudget(req) before enqueueing AI work.`
        });
    }

    if (hasLoopCall) {
        const loc = findLineNumber(executable, /for\s*\(/i);
        const runawayCredits = monthlyVol * RATE_CARD.PROMPT_ACTION_CREDITS * 5;
        findings.push({
            ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
            severity: 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Async/AI Dispatch Inside Trigger Loop',
            detail: `Trigger dispatches async jobs or AI calls inside a record iteration loop, risking bulk amplification and runaway spend.`,
            monthlyDeltaCredits: runawayCredits,
            monthlyDeltaUsd: runawayCredits * RATE_CARD.USD_PER_CREDIT,
            remediation: `Bulkify into a single post-loop dispatch protected by FinOpsGuardrailService.checkBudget(req).`
        });
    }

    if (triggersAiOrAsync && !hasGuardrail) {
        const loc = findLineNumber(executable, /trigger\s+\w+/i);
        findings.push({
            ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
            severity: 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Apex Trigger Missing FinOpsGuardrailService.checkBudget() Gate',
            detail: `AI/Async-connected trigger has no Layer 1 inline budget check.`,
            monthlyDeltaCredits: Math.round(monthlyVol * 0.25) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS,
            monthlyDeltaUsd: Math.round(monthlyVol * 0.25) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS * RATE_CARD.USD_PER_CREDIT,
            remediation: `Route trigger logic through a Handler class invoking FinOpsGuardrailService.checkBudget(req) prior to AI/async execution.`
        });
    }

    return summarizeFileResult(relPath, 'ApexTrigger', hasGuardrail, findings, triggersAiOrAsync ? monthlyVol : 0);
}

function analyzeFlow(content, relPath, options) {
    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'Flow');
    const hasGuardrail = hasGuardrailWrapper(content, 'Flow');

    const hasLoop = /<loops>[\s\S]*?<\/loops>/i.test(executable);
    const hasPromptAction =
        /<actionType>\s*generatePromptResponse\s*<\/actionType>|<actionName>[^<]*(Prompt|Einstein|Agent|GenAi)[^<]*<\/actionName>/i.test(
            executable
        );
    const hasApexAction = /<actionType>\s*apex\s*<\/actionType>/i.test(executable);
    const hasDmlInFlow = /<(recordUpdates|recordCreates|recordDeletes)>/i.test(executable);
    const isRecordTriggered = /<triggerType>\s*Record(After|Before)Save\s*<\/triggerType>/i.test(executable);
    const isAutoLaunchedOrPrompt =
        /<processType>\s*(AutoLaunchedFlow|PromptFlow|RoutingFlow)\s*<\/processType>/i.test(executable);
    const hasFaultConnector = /<faultConnector>/i.test(executable);

    // Check if a <loops> block references an actionCall (Prompt Builder / Apex / Subflow) inside loop
    let loopCallsPromptOrAction = false;
    if (hasLoop && (hasPromptAction || hasApexAction)) {
        const loopNextTargets = [...executable.matchAll(/<nextValueConnector>[\s\S]*?<targetReference>([^<]+)<\/targetReference>/gi)].map(
            (m) => m[1].trim()
        );
        const actionNames = [...executable.matchAll(/<actionCalls>[\s\S]*?<name>([^<]+)<\/name>[\s\S]*?<\/actionCalls>/gi)].map(
            (m) => m[1].trim()
        );
        const directLoopHit = loopNextTargets.some((target) => actionNames.includes(target));
        // Also flag if loop and prompt action coexist in the same Flow without explicit loop-exit guard
        loopCallsPromptOrAction = directLoopHit || (hasLoop && hasPromptAction);
    }

    // RULE-02: Prompt Builder / GenAI Action Inside Flow Loop
    if (loopCallsPromptOrAction) {
        const loc = findLineNumber(executable, /<loops>|<actionType>\s*generatePromptResponse/i);
        const loopMonthlyCredits =
            Math.round(monthlyVol * 0.4) *
            RATE_CARD.PROMPT_LOOP_AVG_ITERATIONS *
            RATE_CARD.PROMPT_ACTION_CREDITS;
        findings.push({
            ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
            severity: 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Runaway Flow Loop Invoking Prompt Builder / AI Action',
            detail:
                `Flow contains a <loops> element wired to Prompt Builder / Apex AI execution (~${RATE_CARD.PROMPT_LOOP_AVG_ITERATIONS} avg records/run ` +
                `x ${RATE_CARD.PROMPT_ACTION_CREDITS} Flex Credits). Overnight batch or bulk record edits can burn USD 10,000+ in hours.`,
            monthlyDeltaCredits: loopMonthlyCredits,
            monthlyDeltaUsd: loopMonthlyCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `NEVER call generatePromptResponse or AI Apex actions inside a Flow loop. Aggregate records into a single prompt payload ` +
                `and place the FinOpsGuardrailService.checkBudget Invocable Action immediately before the AI step.`
        });
    }

    // RULE-01: 10x Trigger/Flow Trap (Record-Triggered Flow calling AI OR Autolaunched Agent Flow doing cascading DML)
    if ((isRecordTriggered && (hasPromptAction || hasApexAction)) || (isAutoLaunchedOrPrompt && hasDmlInFlow && (hasPromptAction || hasApexAction))) {
        const loc = findLineNumber(executable, /<recordUpdates>|<recordCreates>|<triggerType>/i);
        const deltaCredits = monthlyVol * RATE_CARD.TRIGGER_TRAP_DELTA_CREDITS;
        findings.push({
            ruleId: 'RULE-01-TRIGGER-TRAP-10X',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: '10x Trigger/Flow Trap in Automated Flow',
            detail:
                `Flow combines ${isRecordTriggered ? 'Record-Triggered automation' : 'Agent AutoLaunched DML'} with AI/Apex execution, ` +
                `multiplying metering from 2 Flex Credits (USD 0.01) to 20 Flex Credits (USD 0.10) per triggered action` +
                `${!hasFaultConnector ? ' (and lacks <faultConnector> error containment)' : ''}.`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Add strict Entry Criteria filtering, attach a <faultConnector>, and insert the FinOpsGuardrailService Invocable Action ` +
                `as Element #1 to cap hourly/daily Flex Credit spend.`
        });
    }

    // RULE-04: Missing Guardrail in AI/Agent Flow
    const isAiFlow = hasPromptAction || (isAutoLaunchedOrPrompt && hasApexAction);
    if (isAiFlow && !hasGuardrail) {
        const loc = findLineNumber(executable, /<actionCalls>|<processType>/i);
        const unguardedCredits = Math.round(monthlyVol * 0.5) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS;
        findings.push({
            ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
            severity: 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'Flow Missing FinOpsGuardrailService Pre-Execution Check',
            detail:
                `AI/Agent Flow invokes credit-bearing actions without checking FinOpsGuardrailService. ` +
                `Native Digital Wallet alerts cannot pause this Flow mid-flight.`,
            monthlyDeltaCredits: unguardedCredits,
            monthlyDeltaUsd: unguardedCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Add an Apex Action element calling FinOpsGuardrailService.checkBudget (Subflow: FinOps_Guardrail_Check) ` +
                `and route Decision "Allowed = False" to a graceful fallback screen/response.`
        });
    }

    return summarizeFileResult(relPath, 'Flow', hasGuardrail, findings, isAiFlow ? monthlyVol : 0);
}

function analyzeGenAiFunction(content, relPath, options) {
    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'GenAiFunction');
    const hasGuardrail = hasGuardrailWrapper(content, 'GenAiFunction');
    const targetTypeMatch = /<invocationTargetType>([^<]+)<\/invocationTargetType>/i.exec(executable);
    const targetType = targetTypeMatch ? targetTypeMatch[1].trim().toLowerCase() : '';

    if (targetType === 'flow' || targetType === 'apex') {
        const loc = findLineNumber(executable, /<invocationTargetType>/i);
        const deltaCredits = monthlyVol * RATE_CARD.TRIGGER_TRAP_DELTA_CREDITS;
        findings.push({
            ruleId: 'RULE-01-TRIGGER-TRAP-10X',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: `GenAiFunction Targets "${targetType}" (Potential 10x Action Multiplier)`,
            detail:
                `Agentforce GenAiFunction dispatches to "${targetType}". Verify the target does not cascade into Record-Triggered Flows ` +
                `or DML loops that escalate 2 Flex Credits (USD 0.01) to 20 Flex Credits (USD 0.10).`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaCredits * RATE_CARD.USD_PER_CREDIT,
            remediation: `Wrap the target ${targetType} with FinOpsGuardrailService.checkBudget() and document guardrail compliance in the GenAiFunction description.`
        });
    }

    if (!hasGuardrail) {
        const loc = findLineNumber(executable, /<invocationTarget>|<masterLabel>/i);
        findings.push({
            ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
            severity: 'WARN',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'GenAiFunction Unverified for FinOps Guardrail Coverage',
            detail: `No FinOpsGuardrail reference detected in GenAiFunction metadata or target specification.`,
            monthlyDeltaCredits: Math.round(monthlyVol * 0.2) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS,
            monthlyDeltaUsd: Math.round(monthlyVol * 0.2) * RATE_CARD.TRIGGER_TRAP_ACTION_CREDITS * RATE_CARD.USD_PER_CREDIT,
            remediation: `Ensure the backing Apex/Flow invokes FinOpsGuardrailService.checkBudget() and annotate FinOpsGuardrail policy coverage.`
        });
    }

    return summarizeFileResult(relPath, 'GenAiFunction', hasGuardrail, findings, monthlyVol);
}

function analyzePromptTemplate(content, relPath, options) {
    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const noXmlComments = content.replace(/<!--[\s\S]*?-->/g, (m) => m.replace(/[^\r\n]/g, ' '));
    const hasGuardrail = hasGuardrailWrapper(content, 'PromptTemplate');
    const usesFlowOrApexGrounding = /\{\!\$(Flow|Apex):/i.test(noXmlComments) || /<templateDataProviders>/i.test(noXmlComments);
    const hasRelatedListUnbounded = /\{\!\$Input:[^}]*\.\w+s\b|\bRelatedList\b/i.test(noXmlComments);

    if (usesFlowOrApexGrounding || hasRelatedListUnbounded) {
        const loc = findLineNumber(noXmlComments, /\{\!\$(Flow|Apex):|<templateDataProviders>|RelatedList/i);
        const deltaCredits = Math.round(monthlyVol * 0.5) * RATE_CARD.PROMPT_ACTION_CREDITS;
        findings.push({
            ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
            severity: hasGuardrail ? 'WARN' : 'BLOCK',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'PromptTemplate Grounding Invokes Unbounded Flow/Apex or Related List',
            detail:
                `Prompt Template invokes dynamic Flow/Apex data providers or unbounded related lists on every prompt render, ` +
                `inflating token payload and risking cascading Data 360 / Flex Credit burn.`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaCredits * RATE_CARD.USD_PER_CREDIT,
            remediation:
                `Cap grounding records (LIMIT 10) inside an Apex provider guarded by FinOpsGuardrailService.checkBudget().`
        });
    }

    if (!hasGuardrail && usesFlowOrApexGrounding) {
        const loc = findLineNumber(noXmlComments, /<masterLabel>|<templateVersions>/i);
        findings.push({
            ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
            severity: 'WARN',
            line: loc.line,
            excerpt: loc.excerpt,
            title: 'PromptTemplate Missing FinOpsGuardrail Annotation/Wrapper',
            detail: `Dynamic Prompt Template does not reference FinOpsGuardrail protection.`,
            monthlyDeltaCredits: Math.round(monthlyVol * 0.25) * RATE_CARD.PROMPT_ACTION_CREDITS,
            monthlyDeltaUsd: Math.round(monthlyVol * 0.25) * RATE_CARD.PROMPT_ACTION_CREDITS * RATE_CARD.USD_PER_CREDIT,
            remediation: `Route PromptTemplate execution through a guarded Apex/Flow wrapper calling FinOpsGuardrailService.checkBudget().`
        });
    }

    return summarizeFileResult(relPath, 'PromptTemplate', hasGuardrail, findings, monthlyVol);
}

function analyzeDataStream(content, relPath) {
    const findings = [];
    const executable = stripCommentsAndDescriptions(content, 'DataStream');
    const freqMatch = /<refreshFrequency>([^<]+)<\/refreshFrequency>/i.exec(executable);
    const modeMatch = /<refreshMode>([^<]+)<\/refreshMode>/i.exec(executable);
    const freq = (freqMatch ? freqMatch[1] : '').trim().toUpperCase();
    const mode = (modeMatch ? modeMatch[1] : '').trim().toUpperCase();

    const runsPerMonthByFreq = {
        REAL_TIME: 43200,
        EVERY_5_MINUTES: 8640,
        EVERY_15_MINUTES: 2880,
        EVERY_30_MINUTES: 1440,
        HOURLY: 720,
        DAILY: 30,
        WEEKLY: 4
    };

    const runsPerMonth = runsPerMonthByFreq[freq] || 0;
    const isAggressiveFreq = ['REAL_TIME', 'EVERY_5_MINUTES', 'EVERY_15_MINUTES', 'EVERY_30_MINUTES', 'HOURLY'].includes(
        freq
    );
    const isFullRefresh = mode === 'FULL_REFRESH' || mode === 'REPLACE';

    if (isAggressiveFreq && (isFullRefresh || runsPerMonth >= 1440)) {
        const loc = findLineNumber(executable, /<refreshFrequency>|<refreshMode>/i);
        const creditsPerRun = isFullRefresh
            ? RATE_CARD.DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN
            : RATE_CARD.DATASTREAM_INCREMENTAL_CREDITS_PER_RUN;
        // Compare against sensible DAILY incremental baseline (30 runs * 25 credits = 750 credits)
        const baselineCredits = 30 * RATE_CARD.DATASTREAM_INCREMENTAL_CREDITS_PER_RUN;
        const deltaCredits = Math.max(0, runsPerMonth * creditsPerRun - baselineCredits);
        const deltaUsd = deltaCredits * RATE_CARD.USD_PER_CREDIT;

        findings.push({
            ruleId: 'RULE-03-AGGRESSIVE-DATASTREAM',
            severity: isFullRefresh || deltaUsd >= 1500 ? 'BLOCK' : 'WARN',
            line: loc.line,
            excerpt: loc.excerpt,
            title: `Aggressive Data 360 DataStream Schedule (${freq || 'HIGH_FREQ'} / ${mode || 'DEFAULT'})`,
            detail:
                `DataStream executes ~${formatNumber(runsPerMonth)} runs/month` +
                `${isFullRefresh ? ' using FULL_REFRESH (re-ingesting full dataset every cycle)' : ''}, ` +
                `burning idle Data 360 Flex Credits 24/7 including nights & weekends.`,
            monthlyDeltaCredits: deltaCredits,
            monthlyDeltaUsd: deltaUsd,
            remediation:
                `Switch <refreshMode> to UPSERT (incremental watermark) and throttle <refreshFrequency> to DAILY or business-hours-only scheduling.`
        });
    }

    return summarizeFileResult(relPath, 'DataStream', findings.length === 0, findings, 0);
}

function summarizeFileResult(file, kind, guardrailProtected, findings, monthlyInvocations) {
    // Deduplicate overlapping risk rules per file using max exposure rather than double-counting
    let monthlyDeltaCredits = 0;
    let severity = 'PASS';
    for (const f of findings) {
        if (f.monthlyDeltaCredits > monthlyDeltaCredits) {
            monthlyDeltaCredits = f.monthlyDeltaCredits;
        }
        if (SEVERITY_RANK[f.severity] > SEVERITY_RANK[severity]) {
            severity = f.severity;
        }
    }
    const monthlyDeltaUsd = monthlyDeltaCredits * RATE_CARD.USD_PER_CREDIT;
    // Sandbox test run projection applies only to flagged files with unmitigated credit risk (0 on PASS)
    const sandboxTestRunCredits =
        severity !== 'PASS' && monthlyInvocations > 0 ? 1000 * RATE_CARD.SANDBOX_ACTION_CREDITS : 0;

    return {
        file,
        kind,
        guardrailProtected,
        findings,
        monthlyDeltaCredits,
        monthlyDeltaUsd,
        sandboxTestRunCredits,
        sandboxTestRunUsd: sandboxTestRunCredits * RATE_CARD.USD_PER_CREDIT,
        severity
    };
}

function analyzeFile(absPath, baseCwd, options) {
    const content = fs.readFileSync(absPath, 'utf8');
    const relPath = path.relative(baseCwd, absPath).replace(/\\/g, '/');
    const kind = getMetadataKind(absPath);

    switch (kind) {
        case 'ApexClass':
            return analyzeApexClass(content, relPath, options);
        case 'ApexTrigger':
            return analyzeApexTrigger(content, relPath, options);
        case 'Flow':
            return analyzeFlow(content, relPath, options);
        case 'GenAiFunction':
            return analyzeGenAiFunction(content, relPath, options);
        case 'PromptTemplate':
            return analyzePromptTemplate(content, relPath, options);
        case 'DataStream':
            return analyzeDataStream(content, relPath);
        default:
            return summarizeFileResult(relPath, kind, true, [], 0);
    }
}

function computeOverallVerdict(results, options) {
    const totalMonthlyCredits = results.reduce((sum, r) => sum + r.monthlyDeltaCredits, 0);
    const totalMonthlyUsd = totalMonthlyCredits * RATE_CARD.USD_PER_CREDIT;
    const totalSandboxCredits = results.reduce((sum, r) => sum + r.sandboxTestRunCredits, 0);
    const totalSandboxUsd = totalSandboxCredits * RATE_CARD.USD_PER_CREDIT;

    let maxSeverity = 'PASS';
    let blockCount = 0;
    let warnCount = 0;
    for (const r of results) {
        for (const f of r.findings) {
            if (f.severity === 'BLOCK') blockCount += 1;
            if (f.severity === 'WARN') warnCount += 1;
            if (SEVERITY_RANK[f.severity] > SEVERITY_RANK[maxSeverity]) {
                maxSeverity = f.severity;
            }
        }
    }

    if (totalMonthlyUsd >= options.blockUsd) {
        maxSeverity = 'BLOCK';
    } else if (totalMonthlyUsd >= options.warnUsd && maxSeverity === 'PASS') {
        maxSeverity = 'WARN';
    }

    return {
        verdict: maxSeverity,
        exitCode: maxSeverity === 'BLOCK' || (options.strict && maxSeverity === 'WARN') ? 1 : 0,
        filesScanned: results.length,
        blockCount,
        warnCount,
        totalMonthlyCredits,
        totalMonthlyUsd,
        annualizedRiskUsd: totalMonthlyUsd * 12,
        totalSandboxCredits,
        totalSandboxUsd
    };
}

function renderMarkdownReport(summary, results, options) {
    const badgeMap = {
        PASS: '[PASS] Safe to Deploy',
        WARN: '[WARN] Review Required Before Merge',
        BLOCK: '[BLOCK] Deployment Halted - High Flex Credit Burn Risk'
    };

    const lines = [];
    lines.push('<!-- meterward-finops-credit-diff -->');
    lines.push(`# Pre-Deploy CI/CD FinOps Credit-Diff Report — ${badgeMap[summary.verdict]}`);
    lines.push('');
    lines.push(
        `> **Verdict:** \`${summary.verdict}\` | **CI Exit Code:** \`${summary.exitCode}\` | ` +
            `**Baseline Volume:** ${formatNumber(options.monthlyVolume)} invocations/month | ` +
            `**Rate Card:** USD 500 / 100,000 Flex Credits (USD 0.005/credit)`
    );
    lines.push('');
    lines.push('## Executive Financial Impact Summary');
    lines.push('');
    lines.push('| Metric | Projected Value | Notes |');
    lines.push('| :--- | ---: | :--- |');
    lines.push(
        `| **Estimated Monthly Delta (Flex Credits)** | **+${formatNumber(summary.totalMonthlyCredits)} credits/mo** | Incremental risk over guarded baseline |`
    );
    lines.push(
        `| **Estimated Monthly Cost Delta (USD)** | **+${formatUsd(summary.totalMonthlyUsd)}/mo** | Block threshold: ${formatUsd(options.blockUsd)}/mo |`
    );
    lines.push(
        `| **Annualized Unmitigated Exposure** | **+${formatUsd(summary.annualizedRiskUsd)}/yr** | Overages billed in arrears (no native SF hard stop) |`
    );
    lines.push(
        `| **Sandbox QA Run Projection (1,000 tests)** | **${formatNumber(summary.totalSandboxCredits)} credits (${formatUsd(summary.totalSandboxUsd)})** | 16 credits/action — invisible in Salesforce Digital Wallet |`
    );
    lines.push(
        `| **Findings Breakdown** | **${summary.blockCount} BLOCK / ${summary.warnCount} WARN** | ${summary.filesScanned} Salesforce metadata files scanned |`
    );
    lines.push('');
    lines.push('## File-by-File Credit-Diff Matrix');
    lines.push('');
    lines.push('| Metadata File | Type | Inline Guardrail (`<50ms`) | Monthly Delta Credits | Monthly Delta USD | Status |');
    lines.push('| :--- | :--- | :---: | ---: | ---: | :---: |');

    for (const r of results) {
        const guardIcon = r.guardrailProtected ? 'PROTECTED' : 'MISSING';
        const creditStr = r.monthlyDeltaCredits > 0 ? `+${formatNumber(r.monthlyDeltaCredits)}` : '0';
        const usdStr = r.monthlyDeltaUsd > 0 ? `+${formatUsd(r.monthlyDeltaUsd)}` : 'USD 0.00';
        lines.push(
            `| \`${escapeMdCell(r.file)}\` | ${escapeMdCell(r.kind)} | \`${guardIcon}\` | ${creditStr} | ${usdStr} | **${r.severity}** |`
        );
    }

    lines.push('');
    const allFindings = results.flatMap((r) => r.findings.map((f) => ({ ...f, file: r.file, kind: r.kind })));

    if (allFindings.length === 0) {
        lines.push('## Detailed Findings');
        lines.push('');
        lines.push('All scanned metadata files passed FinOps Credit-Diff checks with zero unmitigated Flex Credit explosion risks.');
    } else {
        lines.push('## Detailed Findings & Remediation');
        lines.push('');
        allFindings.forEach((f, idx) => {
            lines.push(`### ${idx + 1}. [${f.severity}] \`${f.ruleId}\` — ${f.title}`);
            lines.push(`- **File:** \`${escapeMdCell(f.file)}\` (Line ${f.line}, ${escapeMdCell(f.kind)})`);
            if (f.excerpt) {
                lines.push(`- **Matched Code/XML:** \`${escapeMdCell(f.excerpt)}\``);
            }
            lines.push(
                `- **Estimated Delta:** +${formatNumber(f.monthlyDeltaCredits)} Flex Credits/month (**+${formatUsd(f.monthlyDeltaUsd)}/month**)`
            );
            lines.push(`- **Root Cause:** ${f.detail}`);
            lines.push(`- **Recommended Fix:** ${f.remediation}`);
            lines.push('');
        });
    }

    lines.push('---');
    lines.push(
        '_Generated locally by **MeterWard FinOps Guard Pre-Deploy CI/CD Credit-Diff Estimator** (Zero-Egress Static Analysis — 0 bytes sent to external APIs)._'
    );
    return lines.join('\n');
}

function parseCliArgs(argv) {
    const options = {
        files: [],
        dirs: [],
        gitDiff: null,
        output: null,
        jsonOutput: null,
        monthlyVolume: 25000,
        blockUsd: 1500,
        warnUsd: 250,
        strict: false,
        help: false
    };

    function requireValue(argvList, index, flagName) {
        const nextVal = argvList[index + 1];
        if (!nextVal || nextVal.startsWith('-')) {
            throw new Error(`Missing or invalid value for ${flagName}.`);
        }
        return nextVal;
    }

    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        if (arg === '--help' || arg === '-h') {
            options.help = true;
        } else if (arg === '--dir') {
            options.dirs.push(requireValue(argv, i, '--dir'));
            i += 1;
        } else if (arg === '--files') {
            options.files.push(...requireValue(argv, i, '--files').split(',').map((s) => s.trim()).filter(Boolean));
            i += 1;
        } else if (arg === '--git-diff') {
            options.gitDiff = requireValue(argv, i, '--git-diff');
            i += 1;
        } else if (arg === '--output') {
            options.output = requireValue(argv, i, '--output');
            i += 1;
        } else if (arg === '--json') {
            options.jsonOutput = requireValue(argv, i, '--json');
            i += 1;
        } else if (arg === '--monthly-volume') {
            options.monthlyVolume = Math.max(100, Number(requireValue(argv, i, '--monthly-volume')) || 25000);
            i += 1;
        } else if (arg === '--block-usd') {
            options.blockUsd = Math.max(1, Number(requireValue(argv, i, '--block-usd')) || 1500);
            i += 1;
        } else if (arg === '--warn-usd') {
            options.warnUsd = Math.max(1, Number(requireValue(argv, i, '--warn-usd')) || 250);
            i += 1;
        } else if (arg === '--strict') {
            options.strict = true;
        } else if (!arg.startsWith('-')) {
            if (fs.existsSync(arg) && fs.statSync(arg).isDirectory()) {
                options.dirs.push(arg);
            } else {
                options.files.push(arg);
            }
        } else {
            throw new Error(`Unknown CLI argument: ${arg}`);
        }
    }
    return options;
}

function printUsage() {
    console.log(`
MeterWard Pre-Deploy CI/CD Credit-Diff Estimator (Zero-Egress Pure Node.js CLI)
Usage:
  node scripts/cicd-credit-diff.mjs --dir samples --output SAMPLE_PR_CREDIT_DIFF_REPORT.md
  node scripts/cicd-credit-diff.mjs --files samples/trigger-trap-action.cls,samples/safe-wrapped-action.cls
  node scripts/cicd-credit-diff.mjs --git-diff origin/main --output pr-comment.md --json report.json

Options:
  --dir <path>             Recursively scan Salesforce metadata files in directory
  --files <csv>            Comma-separated list of metadata files to analyze
  --git-diff <baseRef>     Scan only metadata files modified vs <baseRef>...HEAD
  --output <path>          Write Markdown PR comment report to file
  --json <path>            Write machine-readable JSON report to file
  --monthly-volume <num>   Estimated monthly invocations per action (default: 25000)
  --block-usd <num>        Monthly USD delta threshold to BLOCK PR (default: 1500)
  --warn-usd <num>         Monthly USD delta threshold to WARN PR (default: 250)
  --strict                 Also exit with code 1 on WARN
  -h, --help               Show this help text
`.trim());
}

function main() {
    const cwd = process.cwd();
    const options = parseCliArgs(process.argv.slice(2));

    if (options.help) {
        printUsage();
        process.exit(0);
    }

    const fileSet = new Set();
    if (options.gitDiff) {
        for (const f of collectGitDiffFiles(options.gitDiff, cwd)) {
            fileSet.add(f);
        }
    }
    for (const dir of options.dirs) {
        const absDir = path.resolve(cwd, dir);
        for (const f of collectFilesRecursively(absDir)) {
            fileSet.add(f);
        }
    }
    for (const f of options.files) {
        const absFile = path.resolve(cwd, f);
        if (!fs.existsSync(absFile)) {
            console.error(`[ERROR] Metadata file not found: ${absFile}`);
            process.exit(2);
        }
        if (isSupportedMetadataFile(absFile)) {
            fileSet.add(absFile);
        }
    }

    if (fileSet.size === 0 && !options.gitDiff && options.dirs.length === 0 && options.files.length === 0) {
        const defaultDir = path.resolve(cwd, 'force-app');
        if (fs.existsSync(defaultDir)) {
            for (const f of collectFilesRecursively(defaultDir)) {
                fileSet.add(f);
            }
        }
    }

    const targets = Array.from(fileSet).sort();
    const results = targets.map((absPath) => analyzeFile(absPath, cwd, options));
    const summary = computeOverallVerdict(results, options);
    const markdown = renderMarkdownReport(summary, results, options);

    console.log(markdown);

    if (options.output) {
        const outAbs = path.resolve(cwd, options.output);
        fs.mkdirSync(path.dirname(outAbs), { recursive: true });
        fs.writeFileSync(outAbs, markdown + '\n', 'utf8');
    }

    if (options.jsonOutput) {
        const jsonAbs = path.resolve(cwd, options.jsonOutput);
        fs.mkdirSync(path.dirname(jsonAbs), { recursive: true });
        fs.writeFileSync(jsonAbs, JSON.stringify({ summary, results }, null, 2) + '\n', 'utf8');
    }

    process.exit(summary.exitCode);
}

main();
