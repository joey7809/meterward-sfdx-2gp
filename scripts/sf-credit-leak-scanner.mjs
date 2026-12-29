#!/usr/bin/env node
/**
 * sf-credit-leak-scanner.mjs
 * ============================================================================
 * 60-Second Salesforce Agentforce & Data 360 Credit Leak Scanner
 * License: MIT | Dependencies: ZERO (Node.js >= 18 built-ins only)
 * Security Architecture: 100% Local Zero-Egress, Strictly Read-Only
 *
 * ZERO-EGRESS GUARANTEE:
 *   This file does NOT import http, https, net, tls, dns, dgram, or use the Fetch API.
 *   All analysis runs locally on your workstation or via read-only local `sf` CLI
 *   queries against your own authenticated Salesforce org. Zero bytes ever leave
 *   your environment.
 *
 * Usage:
 *   node sf-credit-leak-scanner.mjs --demo
 *   node sf-credit-leak-scanner.mjs --project-dir ./force-app
 *   node sf-credit-leak-scanner.mjs --target-org my-sandbox
 *   node sf-credit-leak-scanner.mjs --target-org prod-ro --project-dir ./force-app --out audit.html
 * ============================================================================
 */

import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';

const VERSION = '1.2.0';

// Official Salesforce 2026 Flex Credit & Data 360 Rate Card Benchmarks
const RATE_CARD = Object.freeze({
  packSizeCredits: 100_000,
  packPriceUsd: 500,
  usdPerCredit: 0.005, // USD 500 / 100,000 Flex Credits
  standardActionCredits: 20, // USD 0.10 per standard Agentforce action
  voiceActionCredits: 30, // USD 0.15 per voice Agentforce action
  sandboxActionCredits: 16, // USD 0.08 per sandbox Agentforce action (unmonitored by Digital Wallet)
  simpleActionCredits: 2, // USD 0.01 baseline before 10x Trigger/Flow escalation
  escalationMultiplier: 10 // USD 0.01 -> USD 0.10 (2 -> 20 Flex Credits)
});

// ANSI terminal colors (auto-disabled if NO_COLOR is set or non-TTY)
const USE_COLOR = Boolean(process.stdout.isTTY) && !process.env.NO_COLOR;
const c = {
  reset: USE_COLOR ? '\x1b[0m' : '',
  bold: USE_COLOR ? '\x1b[1m' : '',
  dim: USE_COLOR ? '\x1b[2m' : '',
  red: USE_COLOR ? '\x1b[31m' : '',
  green: USE_COLOR ? '\x1b[32m' : '',
  yellow: USE_COLOR ? '\x1b[33m' : '',
  blue: USE_COLOR ? '\x1b[34m' : '',
  cyan: USE_COLOR ? '\x1b[36m' : '',
  white: USE_COLOR ? '\x1b[37m' : ''
};

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function formatNumber(n) {
  return new Intl.NumberFormat('en-US').format(Math.round(Number(n) || 0));
}

function formatUsd(amount) {
  const val = Math.round(Number(amount) || 0);
  return `USD ${new Intl.NumberFormat('en-US').format(val)}`;
}

function escapeHtml(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function printHelp() {
  console.log(`
${c.bold}${c.cyan}60-Second Salesforce Credit Leak Scanner v${VERSION}${c.reset}
100% Local Zero-Egress FinOps Audit for Salesforce Agentforce & Data 360
License: MIT | Zero npm dependencies | Strictly Read-Only

${c.bold}USAGE:${c.reset}
  node sf-credit-leak-scanner.mjs --demo [options]
  node sf-credit-leak-scanner.mjs --project-dir <path> [options]
  node sf-credit-leak-scanner.mjs --target-org <alias> [options]
  node sf-credit-leak-scanner.mjs --target-org <alias> --project-dir <path> [options]

${c.bold}MODES:${c.reset}
  --demo                 Run a realistic 2-second simulated mid-market org diagnostic
                         (no Salesforce org connection required).
  --project-dir <path>   Statically scan a local SFDX repository (Flows, Apex Triggers,
                         Apex Classes, BotVersions, GenAiPlannerBundles, Data Streams,
                         Calculated Insights, and Data Space mappings).
  --target-org <alias>   Execute strictly read-only 'sf' CLI SOQL / Tooling queries
                         against an authenticated Salesforce org alias or username.

${c.bold}OPTIONS:${c.reset}
  --out <file>           Output path for the self-contained HTML report
                         (default: ./credit-leak-audit-report.html).
  --json <file>          Optional path to write structured JSON findings.
  --no-delay             Skip visual step pacing in --demo mode.
  --version              Print scanner version and exit.
  --help, -h             Show this help message.

${c.bold}EXAMPLES:${c.reset}
  node sf-credit-leak-scanner.mjs --demo --out SAMPLE_CREDIT_LEAK_REPORT.html
  node sf-credit-leak-scanner.mjs --project-dir ./force-app --out sfdx-audit.html
  node sf-credit-leak-scanner.mjs --target-org prod-readonly --json audit.json
`);
}

function parseArgs(argv) {
  const opts = {
    demo: false,
    projectDir: null,
    targetOrg: null,
    outFile: 'credit-leak-audit-report.html',
    jsonFile: null,
    noDelay: false,
    help: false,
    version: false
  };

  function requireOptionValue(argvList, index, flagName) {
    const val = argvList[index + 1];
    if (!val || val.startsWith('-')) {
      throw new Error(`Missing or invalid value for ${flagName}. Run with --help for usage.`);
    }
    return val;
  }

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--demo') {
      opts.demo = true;
    } else if (arg === '--no-delay') {
      opts.noDelay = true;
    } else if (arg === '--help' || arg === '-h') {
      opts.help = true;
    } else if (arg === '--version' || arg === '-v') {
      opts.version = true;
    } else if (arg === '--project-dir') {
      opts.projectDir = requireOptionValue(argv, i, '--project-dir');
      i += 1;
    } else if (arg === '--target-org' || arg === '-o') {
      opts.targetOrg = requireOptionValue(argv, i, arg);
      i += 1;
    } else if (arg === '--out') {
      opts.outFile = requireOptionValue(argv, i, '--out');
      i += 1;
    } else if (arg === '--json') {
      opts.jsonFile = requireOptionValue(argv, i, '--json');
      i += 1;
    } else {
      throw new Error(`Unknown argument: ${arg}. Run with --help for usage.`);
    }
  }
  return opts;
}

// ============================================================================
// SAFE LOCAL FILE SYSTEM SCANNER (--project-dir)
// ============================================================================

const SKIP_DIRS = new Set([
  '.git',
  'node_modules',
  '.sfdx',
  '.sf',
  'dist',
  'build',
  'coverage',
  '.vscode'
]);

function walkFiles(dirPath, collected = []) {
  const entries = fs.readdirSync(dirPath, { withFileTypes: true });
  for (const entry of entries) {
    if (SKIP_DIRS.has(entry.name)) continue;
    const fullPath = path.join(dirPath, entry.name);
    if (entry.isDirectory()) {
      walkFiles(fullPath, collected);
    } else if (entry.isFile()) {
      collected.push(fullPath);
    }
  }
  return collected;
}

function readSafeUtf8(filePath) {
  try {
    const stat = fs.statSync(filePath);
    if (stat.size > 5 * 1024 * 1024) return ''; // skip files > 5MB
    return fs.readFileSync(filePath, 'utf8');
  } catch {
    return '';
  }
}

function stripCommentsForGuardrailCheck(content, filePath) {
  const lower = String(filePath || '').toLowerCase();
  if (lower.endsWith('.cls') || lower.endsWith('.trigger')) {
    return content
      .replace(/\/\*[\s\S]*?\*\//g, ' ')
      .replace(/\/\/[^\r\n]*/g, ' ');
  }
  return content
    .replace(/<!--[\s\S]*?-->/g, ' ')
    .replace(/<description>[\s\S]*?<\/description>/gi, ' ');
}

function scanLocalProject(projectDir) {
  const resolved = path.resolve(projectDir);
  if (!fs.existsSync(resolved) || !fs.statSync(resolved).isDirectory()) {
    throw new Error(`Project directory does not exist or is not a folder: ${resolved}`);
  }

  const allFiles = walkFiles(resolved);
  const rel = (f) => path.relative(resolved, f).replace(/\\/g, '/');

  const inventory = {
    sourceType: 'SFDX Local Metadata Scan',
    targetLabel: resolved,
    isSandbox: false,
    filesScanned: allFiles.length,
    activeBots: [],
    unwrappedBots: [],
    genAiFunctions: [],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    trap10xFlows: [],
    trap10xTriggers: [],
    trap10xApex: [],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [],
    aggressiveCalculatedInsights: [],
    dataSpaces: [],
    usageEventMapped: false,
    notes: []
  };

  const guardrailRegex = /\b(FinOpsGuardrailService|checkBudget|checkBudgetBulk|FinOps_Circuit_State__c|FinOps_Budget_Policy__mdt|CircuitBreaker|enforceCreditCap|HardCreditCap)\b/i;

  // Pass 1: Detect whether any FinOps Guardrail / Circuit-Breaker wrapper exists in executable code (comments stripped)
  for (const file of allFiles) {
    if (/\.(cls|trigger|flow-meta\.xml)$/i.test(file)) {
      const executable = stripCommentsForGuardrailCheck(readSafeUtf8(file), file);
      if (guardrailRegex.test(executable)) {
        inventory.hasGuardrailWrapper = true;
        inventory.guardrailArtifacts.push(rel(file));
      }
    }
  }

  // Pass 2: Inspect all 5 FinOps credit leak vectors
  for (const file of allFiles) {
    const lower = file.toLowerCase();
    const relPath = rel(file);
    const content = readSafeUtf8(file);
    const executable = stripCommentsForGuardrailCheck(content, file);

    // (a) Active BotVersion / GenAiPlannerBundle / GenAiFunction
    if (
      lower.endsWith('.botversion-meta.xml') ||
      lower.endsWith('.bot-meta.xml') ||
      lower.includes('genaiplanner') ||
      lower.endsWith('.genaifunction-meta.xml') ||
      lower.endsWith('.genaiplugin-meta.xml')
    ) {
      const isInactive = /<status>\s*(Inactive|InActive|Obsolete)\s*<\/status>/i.test(content);
      const nameMatch = content.match(/<(?:masterLabel|developerName|fullName)>([^<]+)<\/(?:masterLabel|developerName|fullName)>/i);
      const label = nameMatch ? nameMatch[1].trim() : path.basename(file);
      const hasGuard = guardrailRegex.test(executable);

      if (lower.endsWith('.genaifunction-meta.xml')) {
        inventory.genAiFunctions.push({ name: label, file: relPath, guarded: hasGuard });
      } else if (!isInactive) {
        const botRec = { name: label, file: relPath, guarded: hasGuard };
        inventory.activeBots.push(botRec);
        if (!hasGuard) inventory.unwrappedBots.push(botRec);
      }
    }

    // (b1) Flows exposed to 10x Trap (USD 0.01 -> USD 0.10) & loops
    if (lower.endsWith('.flow-meta.xml')) {
      const isActive = !/<status>\s*(Draft|Obsolete|InvalidDraft)\s*<\/status>/i.test(content);
      const isRecordTriggered = /<triggerType>\s*(RecordAfterSave|RecordBeforeSave|RecordBeforeDelete)\s*<\/triggerType>/i.test(content);
      const hasLoops = /<loops>/i.test(content);
      const hasActionCalls = /<actionCalls>/i.test(content);
      const hasDml = /<(recordCreates|recordUpdates|recordDeletes)>/i.test(content);
      const callsGenAi = /(generatePromptResponse|EinsteinPrompt|EinsteinLLM|GenAi|Agentforce|invokeAgent|DataCloud)/i.test(executable);
      const hasGuard = guardrailRegex.test(executable);

      if (/(TenantConsumptionAlert|DigitalWallet|ConsumptionThreshold|TenantBillingUsageEvent|computeConsumption)/i.test(content + ' ' + relPath)) {
        inventory.digitalWalletFlows.push({ name: path.basename(file, '.flow-meta.xml'), file: relPath, active: isActive });
      }

      if (isActive && !hasGuard) {
        const reasons = [];
        if (isRecordTriggered && (callsGenAi || hasActionCalls)) {
          reasons.push('Record-triggered Flow invokes Action/GenAI without budget wrapper (10x escalation risk)');
        }
        if (hasLoops && (hasActionCalls || hasDml || callsGenAi)) {
          reasons.push('Loop contains Action Call or DML inside Flow (unbounded credit multiplication)');
        }
        if (callsGenAi && !isRecordTriggered && !hasLoops) {
          reasons.push('Invokes Prompt Builder / GenAI action without FinOps guardrail subflow');
        }
        if (reasons.length > 0) {
          inventory.trap10xFlows.push({
            name: path.basename(file, '.flow-meta.xml'),
            file: relPath,
            reasons
          });
        }
      }
    }

    // (b2) Apex Triggers exposed to 10x Trap / recursive cascades
    if (lower.endsWith('.trigger')) {
      const hasRecursionGuard = /(Set<Id>|alreadyProcessed|isExecuting|TriggerHandler|hasRun|bypassTrigger|recursionGuard)/i.test(executable);
      const callsAsyncOrAi = /(System\.enqueueJob|@future|Database\.executeBatch|EventBus\.publish|EinsteinLLM|generatePromptResponse|Invocable\.Action)/i.test(executable);
      const hasAfterWrite = /after\s+(insert|update)/i.test(executable);
      const hasGuard = guardrailRegex.test(executable);

      if (!hasGuard && (callsAsyncOrAi || (hasAfterWrite && !hasRecursionGuard))) {
        const reasons = [];
        if (callsAsyncOrAi) reasons.push('Dispatches async/GenAI workload directly from Apex Trigger without credit guardrail');
        if (hasAfterWrite && !hasRecursionGuard) reasons.push('After-insert/update trigger lacks static recursion guard (agent DML cascade risk)');
        inventory.trap10xTriggers.push({
          name: path.basename(file, '.trigger'),
          file: relPath,
          reasons
        });
      }
    }

    // (b3) Apex Classes calling GenAI / Prompt / Invocable Actions without guardrail
    if (lower.endsWith('.cls') && !/Test\.cls$/i.test(file)) {
      const callsGenAi = /(ConnectApi\.EinsteinLLM|generatePromptResponse|ConnectApi\.Bots|BotVersionActivation|Invocable\.Action\.createStandardAction)/i.test(executable);
      const isInvocable = /@InvocableMethod/i.test(executable);
      const isQueueableOrBatch = /implements\s+[^{]*\b(Queueable|Database\.Batchable)\b/i.test(executable);
      const hasGuard = guardrailRegex.test(executable);

      if (!hasGuard && (callsGenAi || (isInvocable && /DML|insert\s+|update\s+|Database\./i.test(executable)))) {
        const reasons = [];
        if (callsGenAi) reasons.push('Calls EinsteinLLM / GenAI APIs without pre-flight budget check');
        if (isInvocable) reasons.push('@InvocableMethod performs DML/callout reachable by Agentforce (20 Flex Credits/call)');
        if (isQueueableOrBatch && callsGenAi) reasons.push('Async Queueable/Batch executes GenAI without circuit-breaker check (runaway loop risk)');
        inventory.trap10xApex.push({
          name: path.basename(file, '.cls'),
          file: relPath,
          reasons
        });
      }
    }

    // (c) TenantConsumptionAlert metadata
    if (lower.includes('tenantconsumptionalert') || /<TenantConsumptionAlert/i.test(content)) {
      inventory.consumptionAlerts.push({ name: path.basename(file), file: relPath });
    }

    // (d) Data 360 Data Streams & Calculated Insights with aggressive schedules
    if (lower.includes('datastream') && lower.endsWith('.xml')) {
      const freqMatch = content.match(/<(?:refreshFrequency|scheduleFrequency|frequency)>([^<]+)<\/(?:refreshFrequency|scheduleFrequency|frequency)>/i);
      const modeMatch = content.match(/<(?:refreshMode|ingestMode)>([^<]+)<\/(?:refreshMode|ingestMode)>/i);
      const freq = freqMatch ? freqMatch[1].trim() : 'UNKNOWN';
      const mode = modeMatch ? modeMatch[1].trim() : 'UNKNOWN';
      const aggressive =
        /(15|30|MINUTE|HOURLY|EVERY_HOUR|SUB_HOURLY|REALTIME)/i.test(freq) ||
        /FULL_REFRESH/i.test(mode);
      if (aggressive) {
        inventory.aggressiveDataStreams.push({
          name: path.basename(file).replace(/\.[^.]+-meta\.xml$/i, ''),
          file: relPath,
          schedule: freq,
          mode
        });
      }
    }

    if ((lower.includes('calcinsight') || lower.includes('calculatedinsight')) && lower.endsWith('.xml')) {
      const freqMatch = content.match(/<(?:schedule|refreshFrequency|interval)>([^<]+)<\/(?:schedule|refreshFrequency|interval)>/i);
      const freq = freqMatch ? freqMatch[1].trim() : 'HOURLY (default)';
      if (/(15|30|MINUTE|HOUR|ONE_HOUR|SIX_HOURS|REALTIME)/i.test(freq)) {
        inventory.aggressiveCalculatedInsights.push({
          name: path.basename(file).replace(/\.[^.]+-meta\.xml$/i, ''),
          file: relPath,
          schedule: freq
        });
      }
    }

    // (e) Data Space mapping of TenantEnrichedUsageEvent__dll
    if (lower.includes('dataspace') && lower.endsWith('.xml')) {
      inventory.dataSpaces.push(relPath);
      if (/TenantEnrichedUsageEvent__dll/i.test(content)) {
        inventory.usageEventMapped = true;
      }
    } else if (/TenantEnrichedUsageEvent__dll/i.test(content) && /DataSpace/i.test(content)) {
      inventory.usageEventMapped = true;
    }
  }

  return inventory;
}

// ============================================================================
// SAFE READ-ONLY LIVE ORG SCANNER (--target-org) via local `sf` CLI
// ============================================================================

function validateOrgAlias(alias) {
  if (!alias || alias.startsWith('-') || !/^[a-zA-Z0-9][a-zA-Z0-9._@-]{0,127}$/.test(alias)) {
    throw new Error(
      `Invalid --target-org alias "${alias}". Must start with an alphanumeric character (no leading '-') and contain only letters, numbers, '.', '_', '@', '-'.`
    );
  }
}

let cachedSfExec = null;
function resolveSfExecutable() {
  if (cachedSfExec) return cachedSfExec;
  if (process.platform !== 'win32') {
    cachedSfExec = { bin: 'sf', prefixArgs: [] };
    return cachedSfExec;
  }
  // Windows CVE-2024-27980 safe invocation: avoid executing .cmd directly with shell:false (EINVAL)
  // Resolve the underlying sf.exe or Node.js CLI entrypoint via where.exe without spawning cmd.exe.
  try {
    const found = execFileSync('where.exe', ['sf'], {
      encoding: 'utf8',
      timeout: 5_000,
      stdio: ['ignore', 'pipe', 'pipe'],
      shell: false
    })
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter(Boolean);

    for (const candidate of found) {
      const lower = candidate.toLowerCase();
      if (lower.endsWith('.exe')) {
        cachedSfExec = { bin: candidate, prefixArgs: [] };
        return cachedSfExec;
      }
      if (lower.endsWith('.cmd') || lower.endsWith('.bat')) {
        const shimDir = path.dirname(candidate);
        const candidatesJs = [
          path.join(shimDir, 'node_modules', '@salesforce', 'cli', 'bin', 'run.js'),
          path.resolve(shimDir, '..', 'client', 'bin', 'run.js'),
          path.resolve(shimDir, '..', 'bin', 'run.js')
        ];
        for (const jsEntry of candidatesJs) {
          if (fs.existsSync(jsEntry)) {
            cachedSfExec = { bin: process.execPath, prefixArgs: [jsEntry] };
            return cachedSfExec;
          }
        }
      }
    }
  } catch {
    // Fall through to clear error below
  }
  throw new Error(
    'Salesforce CLI (`sf`) was not found on PATH. Install @salesforce/cli or run --project-dir / --demo mode.'
  );
}

function runSfReadOnlyQuery(targetOrg, soql, useTooling = false) {
  const sfExec = resolveSfExecutable();
  const args = [...sfExec.prefixArgs, 'data', 'query', '--query', soql, '--target-org', targetOrg, '--json'];
  if (useTooling) args.push('--use-tooling-api');

  try {
    const stdout = execFileSync(sfExec.bin, args, {
      encoding: 'utf8',
      timeout: 30_000,
      stdio: ['ignore', 'pipe', 'pipe'],
      shell: false
    });
    const parsed = JSON.parse(stdout);
    if (parsed.status === 0 && parsed.result && Array.isArray(parsed.result.records)) {
      return { ok: true, records: parsed.result.records, totalSize: parsed.result.totalSize ?? parsed.result.records.length };
    }
    return { ok: false, records: [], error: parsed.message || 'Query returned non-zero status' };
  } catch (err) {
    const rawOut = (err.stdout || err.stderr || err.message || '').toString();
    let msg = rawOut.slice(0, 220).replace(/\s+/g, ' ').trim();
    try {
      const parsedErr = JSON.parse(rawOut);
      if (parsedErr.message) msg = parsedErr.message;
    } catch {
      // keep raw excerpt
    }
    if (/ENOENT|not recognized/i.test(msg)) {
      throw new Error(
        'Salesforce CLI (`sf`) was not found on PATH. Install @salesforce/cli or run --project-dir / --demo mode.'
      );
    }
    return { ok: false, records: [], error: msg };
  }
}

function scanLiveOrg(targetOrg) {
  validateOrgAlias(targetOrg);

  const inventory = {
    sourceType: 'Live Salesforce Org Read-Only Scan (sf CLI)',
    targetLabel: targetOrg,
    isSandbox: false,
    orgName: targetOrg,
    filesScanned: 0,
    activeBots: [],
    unwrappedBots: [],
    genAiFunctions: [],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    trap10xFlows: [],
    trap10xTriggers: [],
    trap10xApex: [],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [],
    aggressiveCalculatedInsights: [],
    dataSpaces: [],
    usageEventMapped: false,
    notes: []
  };

  // 0. Org context (IsSandbox check)
  const orgRes = runSfReadOnlyQuery(targetOrg, 'SELECT Id, Name, OrganizationType, IsSandbox FROM Organization LIMIT 1');
  if (orgRes.ok && orgRes.records.length > 0) {
    inventory.orgName = orgRes.records[0].Name || targetOrg;
    inventory.isSandbox = Boolean(orgRes.records[0].IsSandbox);
  } else {
    inventory.notes.push(`Organization query note: ${orgRes.error}`);
  }

  // 1. Guardrail wrapper presence check
  const guardRes = runSfReadOnlyQuery(
    targetOrg,
    "SELECT Name FROM ApexClass WHERE Name LIKE '%Guardrail%' OR Name LIKE '%CircuitBreaker%' OR Name LIKE '%FinOps%' LIMIT 50"
  );
  if (guardRes.ok && guardRes.records.length > 0) {
    inventory.hasGuardrailWrapper = true;
    inventory.guardrailArtifacts = guardRes.records.map((r) => `${r.Name}.cls`);
  }

  // (a) Active BotVersions & GenAiPlanner / GenAiFunctions
  const botRes = runSfReadOnlyQuery(
    targetOrg,
    "SELECT Id, BotDefinition.DeveloperName, BotDefinition.MasterLabel, Status, VersionNumber FROM BotVersion WHERE Status = 'Active' LIMIT 200"
  );
  if (botRes.ok) {
    for (const r of botRes.records) {
      const label = r.BotDefinition?.MasterLabel || r.BotDefinition?.DeveloperName || r.Id;
      const rec = {
        name: `${label} (v${r.VersionNumber ?? 1})`,
        file: `BotVersion:${r.Id}`,
        guarded: inventory.hasGuardrailWrapper
      };
      inventory.activeBots.push(rec);
      if (!inventory.hasGuardrailWrapper) inventory.unwrappedBots.push(rec);
    }
  } else {
    inventory.notes.push(`BotVersion query skipped/unavailable: ${botRes.error}`);
  }

  const plannerRes = runSfReadOnlyQuery(
    targetOrg,
    'SELECT Id, DeveloperName, MasterLabel FROM GenAiPlannerDefinition LIMIT 100',
    true
  );
  if (plannerRes.ok) {
    for (const r of plannerRes.records) {
      const rec = {
        name: `${r.MasterLabel || r.DeveloperName} (GenAiPlanner)`,
        file: `GenAiPlanner:${r.DeveloperName || r.Id}`,
        guarded: inventory.hasGuardrailWrapper
      };
      inventory.activeBots.push(rec);
      if (!inventory.hasGuardrailWrapper) inventory.unwrappedBots.push(rec);
    }
  }

  // (b) Flows & Apex Triggers exposed to 10x Trap
  const flowRes = runSfReadOnlyQuery(
    targetOrg,
    "SELECT ApiName, Label, ProcessType, TriggerType, IsActive FROM FlowDefinitionView WHERE IsActive = true AND ProcessType IN ('AutoLaunchedFlow','Flow','InvocableProcess','Workflow') LIMIT 200"
  );
  if (flowRes.ok) {
    for (const r of flowRes.records) {
      const api = r.ApiName || r.Label || 'UnnamedFlow';
      if (/(Consumption|DigitalWallet|BillingUsage|CreditAlert)/i.test(api + ' ' + (r.Label || ''))) {
        inventory.digitalWalletFlows.push({ name: api, file: `Flow:${api}`, active: true });
      }
      if (
        !inventory.hasGuardrailWrapper &&
        (r.TriggerType === 'RecordAfterSave' || /(Agent|Prompt|GenAi|Einstein|Bot|Copilot|Auto)/i.test(api))
      ) {
        inventory.trap10xFlows.push({
          name: api,
          file: `Flow:${api}`,
          reasons: [
            r.TriggerType === 'RecordAfterSave'
              ? 'Active RecordAfterSave Flow can cascade on Agentforce DML (10x credit trap risk)'
              : 'Active Autolaunched/Agentic Flow lacks detected FinOps guardrail wrapper'
          ]
        });
      }
    }
  }

  const trigRes = runSfReadOnlyQuery(
    targetOrg,
    "SELECT Name, TableEnumOrId, Status FROM ApexTrigger WHERE Status = 'Active' LIMIT 200"
  );
  if (trigRes.ok && !inventory.hasGuardrailWrapper) {
    for (const r of trigRes.records) {
      if (/(Case|Lead|Contact|Account|Opportunity|Order|MessagingSession|Task)/i.test(r.TableEnumOrId || '')) {
        inventory.trap10xTriggers.push({
          name: r.Name,
          file: `ApexTrigger:${r.Name} (${r.TableEnumOrId})`,
          reasons: [`Active trigger on high-volume Agentforce object (${r.TableEnumOrId}) without FinOps guardrail`]
        });
      }
    }
  }

  // (c) TenantConsumptionAlert / Digital Wallet alerts
  const alertRes = runSfReadOnlyQuery(
    targetOrg,
    'SELECT Id, Name FROM TenantConsumptionAlert LIMIT 50'
  );
  if (alertRes.ok) {
    for (const r of alertRes.records) {
      inventory.consumptionAlerts.push({ name: r.Name || r.Id, file: `TenantConsumptionAlert:${r.Id}` });
    }
  } else {
    inventory.notes.push(`TenantConsumptionAlert check note: ${alertRes.error}`);
  }

  // (d) Data Streams & Calculated Insights (Data 360)
  const dsRes = runSfReadOnlyQuery(
    targetOrg,
    'SELECT Id, Name, RefreshFrequency, RefreshMode, Status FROM DataStream LIMIT 100'
  );
  if (dsRes.ok) {
    for (const r of dsRes.records) {
      const freq = String(r.RefreshFrequency || 'UNKNOWN');
      const mode = String(r.RefreshMode || 'UNKNOWN');
      if (/(15|30|Hour|Minute)/i.test(freq) || /Full/i.test(mode)) {
        inventory.aggressiveDataStreams.push({
          name: r.Name || r.Id,
          file: `DataStream:${r.Id}`,
          schedule: freq,
          mode
        });
      }
    }
  } else {
    inventory.notes.push(`DataStream query note (Data 360 may be unprovisioned or requires Data Cloud Admin perm): ${dsRes.error}`);
  }

  const cxiRes = runSfReadOnlyQuery(
    targetOrg,
    'SELECT Id, DeveloperName, MasterLabel FROM MktCalculatedInsight LIMIT 100'
  );
  if (cxiRes.ok) {
    for (const r of cxiRes.records) {
      inventory.aggressiveCalculatedInsights.push({
        name: r.MasterLabel || r.DeveloperName || r.Id,
        file: `MktCalculatedInsight:${r.Id}`,
        schedule: 'Active CXI (verify refresh cadence)'
      });
    }
  } else {
    inventory.notes.push(`CalculatedInsight query note: ${cxiRes.error}`);
  }

  // (e) TenantEnrichedUsageEvent__dll mapped to Data Space
  const dsmRes = runSfReadOnlyQuery(
    targetOrg,
    "SELECT Id, Name, DataSpaceId FROM DataSpaceMember WHERE Name LIKE '%TenantEnrichedUsageEvent%' LIMIT 20"
  );
  if (dsmRes.ok && dsmRes.records.length > 0) {
    inventory.usageEventMapped = true;
    inventory.dataSpaces = dsmRes.records.map((r) => r.DataSpaceId || r.Name);
  } else {
    inventory.usageEventMapped = false;
    if (!dsmRes.ok) {
      inventory.notes.push(`DataSpaceMember query note: ${dsmRes.error}`);
    }
  }

  return inventory;
}

function mergeInventories(liveInv, localInv) {
  if (!liveInv) return localInv;
  if (!localInv) return liveInv;
  return {
    ...liveInv,
    sourceType: 'Hybrid Scan (Live Org Read-Only + Local SFDX Metadata)',
    targetLabel: `${liveInv.orgName} + ${localInv.targetLabel}`,
    filesScanned: localInv.filesScanned,
    activeBots: [...liveInv.activeBots, ...localInv.activeBots],
    unwrappedBots: [...liveInv.unwrappedBots, ...localInv.unwrappedBots],
    genAiFunctions: [...liveInv.genAiFunctions, ...localInv.genAiFunctions],
    hasGuardrailWrapper: liveInv.hasGuardrailWrapper || localInv.hasGuardrailWrapper,
    guardrailArtifacts: [...new Set([...liveInv.guardrailArtifacts, ...localInv.guardrailArtifacts])],
    trap10xFlows: [...liveInv.trap10xFlows, ...localInv.trap10xFlows],
    trap10xTriggers: [...liveInv.trap10xTriggers, ...localInv.trap10xTriggers],
    trap10xApex: [...liveInv.trap10xApex, ...localInv.trap10xApex],
    consumptionAlerts: [...liveInv.consumptionAlerts, ...localInv.consumptionAlerts],
    digitalWalletFlows: [...liveInv.digitalWalletFlows, ...localInv.digitalWalletFlows],
    aggressiveDataStreams: [...liveInv.aggressiveDataStreams, ...localInv.aggressiveDataStreams],
    aggressiveCalculatedInsights: [...liveInv.aggressiveCalculatedInsights, ...localInv.aggressiveCalculatedInsights],
    dataSpaces: [...new Set([...liveInv.dataSpaces, ...localInv.dataSpaces])],
    usageEventMapped: liveInv.usageEventMapped || localInv.usageEventMapped,
    notes: [...liveInv.notes, ...localInv.notes]
  };
}

// ============================================================================
// REALISTIC DEMO DIAGNOSTIC DATASET (--demo)
// ============================================================================

function buildDemoInventory() {
  return {
    sourceType: 'Simulated Mid-Market Enterprise Audit (--demo)',
    targetLabel: 'Acme Cloud Logistics Inc. (480-Seat Mid-Market Org + Full Sandbox)',
    orgName: 'Acme Cloud Logistics — Production + Full Sandbox Fleet',
    isSandbox: true,
    filesScanned: 1_284,
    activeBots: [
      { name: 'Tier1_Support_Deflection_Agent (v4)', file: 'bots/Tier1_Support_Deflection_Agent/v4.botVersion-meta.xml', guarded: false },
      { name: 'SDR_Inbound_Qualifier_Agent (v2)', file: 'genAiPlannerBundles/SDR_Inbound_Qualifier_Agent', guarded: false },
      { name: 'Order_Status_Voice_Concierge (v3)', file: 'bots/Order_Status_Voice_Concierge/v3.botVersion-meta.xml', guarded: false }
    ],
    unwrappedBots: [
      { name: 'Tier1_Support_Deflection_Agent (v4)', file: 'bots/Tier1_Support_Deflection_Agent/v4.botVersion-meta.xml', guarded: false },
      { name: 'SDR_Inbound_Qualifier_Agent (v2)', file: 'genAiPlannerBundles/SDR_Inbound_Qualifier_Agent', guarded: false },
      { name: 'Order_Status_Voice_Concierge (v3)', file: 'bots/Order_Status_Voice_Concierge/v3.botVersion-meta.xml', guarded: false }
    ],
    genAiFunctions: [
      { name: 'Lookup_Shipment_And_Draft_Reply', file: 'genAiFunctions/Lookup_Shipment_And_Draft_Reply.genAiFunction-meta.xml', guarded: false },
      { name: 'Auto_Enrich_Lead_With_Prompt', file: 'genAiFunctions/Auto_Enrich_Lead_With_Prompt.genAiFunction-meta.xml', guarded: false },
      { name: 'Create_Case_And_Escalate', file: 'genAiFunctions/Create_Case_And_Escalate.genAiFunction-meta.xml', guarded: false }
    ],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    trap10xFlows: [
      {
        name: 'Case_AfterSave_Agent_Summary_And_Tag',
        file: 'flows/Case_AfterSave_Agent_Summary_And_Tag.flow-meta.xml',
        reasons: [
          'RecordAfterSave Flow calls generatePromptResponse on every Case edit without entry filter (10x escalation USD 0.01 -> USD 0.10)',
          'Updates Case.AI_Summary__c which re-triggers downstream Messaging automation'
        ]
      },
      {
        name: 'Lead_Bulk_Enrichment_Loop_Flow',
        file: 'flows/Lead_Bulk_Enrichment_Loop_Flow.flow-meta.xml',
        reasons: [
          'Flow <loops> invokes Agentforce Action per record inside 200-record bulk import batches (unbounded burn)'
        ]
      }
    ],
    trap10xTriggers: [
      {
        name: 'CaseAfterUpdateTrigger',
        file: 'triggers/CaseAfterUpdateTrigger.trigger',
        reasons: [
          'After-update trigger on Case lacks static recursion guard; re-enqueues PromptSummarizerQueueable on Agentforce DML'
        ]
      }
    ],
    trap10xApex: [
      {
        name: 'PromptSummarizerQueueable',
        file: 'classes/PromptSummarizerQueueable.cls',
        reasons: [
          'Chained Queueable invokes ConnectApi.EinsteinLLM without circuit-breaker check (nighttime runaway loop hazard)'
        ]
      }
    ],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [
      {
        name: 'CRM_CaseHistory_FullSync',
        file: 'dataStreams/CRM_CaseHistory_FullSync.dataStream-meta.xml',
        schedule: 'EVERY_15_MINUTES',
        mode: 'FULL_REFRESH'
      }
    ],
    aggressiveCalculatedInsights: [
      {
        name: 'CXI_Account_360_Propensity_Score',
        file: 'mktCalcInsightObjectDefs/CXI_Account_360_Propensity_Score.mktCalcInsightObjectDef-meta.xml',
        schedule: 'HOURLY (24x7 including weekends — 0 downstream activations)'
      }
    ],
    dataSpaces: ['default'],
    usageEventMapped: false,
    notes: [
      'Simulated baseline calibrated to Salesforce 2026 Rate Card (USD 500 / 100k Flex Credits = USD 0.005/credit).',
      'Full Sandbox QA regression suite executes ~14,500 Agentforce actions/month at 16 Flex Credits each (USD 0.08/action) invisible to Digital Wallet.'
    ]
  };
}

// ============================================================================
// RISK SCORING & FINANCIAL EXPOSURE ENGINE
// ============================================================================

function analyzeInventory(inv) {
  const findings = [];
  const scoreBreakdown = [];

  // 1. Unwrapped Active Agents (BotVersion / GenAiPlannerBundle) — max 25 pts
  const unwrappedCount = inv.unwrappedBots.length;
  let botPts = 0;
  if (unwrappedCount > 0) {
    botPts = Math.min(25, 11 + unwrappedCount * 4);
    const estMonthlyCredits = unwrappedCount * 48_000; // ~2,400 actions/mo/agent * 20 credits
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit;
    const p95RunawayUsd = estMonthlyUsd * 3.8; // Uncapped retry/loop spike
    findings.push({
      id: 'FIN-001',
      severity: 'P0 CRITICAL',
      category: 'Active Agents Without Circuit-Breaker',
      title: `${unwrappedCount} active Agentforce BotVersion / GenAiPlannerBundle(s) running with ZERO hard spend cap`,
      components: inv.unwrappedBots.map((b) => b.name),
      evidence: inv.hasGuardrailWrapper
        ? 'Guardrail class exists in repo, but active BotVersion/GenAiPlanner definitions do not invoke it.'
        : 'Zero Invocable Guardrail Wrapper (`FinOpsGuardrailService.checkBudget`) or hard hourly/daily cap detected. Native Digital Wallet allows unlimited execution past 100% and bills overages in arrears.',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Wrap every Agentforce custom Action/Subflow with a <50ms pre-flight budget check backed by Platform Cache, and configure automated Layer-2 deactivation via ConnectApi.BotVersionActivation when hourly spend breaches policy.'
    });
  } else if (inv.activeBots.length > 0) {
    findings.push({
      id: 'FIN-001',
      severity: 'PASS',
      category: 'Active Agents Without Circuit-Breaker',
      title: `${inv.activeBots.length} active agent(s) detected with guardrail reference present`,
      components: inv.activeBots.map((b) => b.name),
      evidence: `Guardrail artifacts found: ${inv.guardrailArtifacts.join(', ')}. Verify end-to-end cache TTL and fail-safe trip behavior in Sandbox.`,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Maintain CI/CD pre-deploy checks so newly added GenAiFunctions cannot bypass the guardrail wrapper.'
    });
  }
  scoreBreakdown.push({ label: 'Unwrapped Active Agents', points: botPts, max: 25 });

  // 2. 10x Flow / Apex Trigger Trap (USD 0.01 -> USD 0.10) — max 25 pts
  const trapItems = [
    ...inv.trap10xFlows.map((x) => `${x.name} [Flow] — ${x.reasons[0]}`),
    ...inv.trap10xTriggers.map((x) => `${x.name} [Trigger] — ${x.reasons[0]}`),
    ...inv.trap10xApex.map((x) => `${x.name} [Apex] — ${x.reasons[0]}`)
  ];
  let trapPts = 0;
  if (trapItems.length > 0) {
    trapPts = Math.min(25, 10 + trapItems.length * 3);
    // Each trap escalates 2-credit (USD 0.01) work to 20-credit (USD 0.10) cascades
    const estMonthlyCredits = trapItems.length * 145_000;
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit;
    const p95RunawayUsd = estMonthlyUsd * 4.5;
    findings.push({
      id: 'FIN-002',
      severity: 'P0 CRITICAL',
      category: '10x Flow & Trigger Credit Trap',
      title: `${trapItems.length} Flow / Apex Trigger / Async automation(s) exposed to the 10x Flex Credit trap (USD 0.01 -> USD 0.10)`,
      components: trapItems,
      evidence:
        'Record-triggered Flows, Flow loops invoking actions, unguarded after-update Apex Triggers, or chained Queueables can escalate lightweight 2-credit (USD 0.01) operations into 20-credit (USD 0.10) Agentforce/GenAI cascades on every bulk load or agent DML write.',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Eliminate Action Calls inside Flow <loops>, add strict entry conditions & static Apex recursion guards (Set<Id>), bulkify prompt inputs, and enforce a pre-deploy CI/CD credit-diff gate on every PR.'
    });
  } else {
    findings.push({
      id: 'FIN-002',
      severity: 'PASS',
      category: '10x Flow & Trigger Credit Trap',
      title: 'No unguarded 10x Flow/Trigger escalation patterns detected',
      components: ['All scanned Flows, Triggers, and Apex Classes'],
      evidence: 'No Flow loops calling GenAI actions or unguarded recursive triggers flagged in the scanned scope.',
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Keep automated pre-deploy static scanning enabled in GitHub Actions / Gearset / Copado.'
    });
  }
  scoreBreakdown.push({ label: '10x Flow & Trigger Trap', points: trapPts, max: 25 });

  // 3. Digital Wallet / TenantConsumptionAlert Disabled by Default — max 20 pts
  const alertCount = inv.consumptionAlerts.length + inv.digitalWalletFlows.filter((f) => f.active).length;
  let alertPts = 0;
  if (alertCount === 0) {
    alertPts = 20;
    const estMonthlyCredits = 160_000; // Delayed detection window (24-72h silent overage)
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit;
    const p95RunawayUsd = estMonthlyUsd * 5.0;
    findings.push({
      id: 'FIN-003',
      severity: 'P0 CRITICAL',
      category: 'Digital Wallet Alert Blindness',
      title: 'Zero TenantConsumptionAlert or Digital Wallet threshold Flows detected (OFF by default)',
      components: ['TenantConsumptionAlert (0 configured)', 'Digital Wallet Consumption Threshold Flows (0 active)'],
      evidence:
        'Salesforce ships Digital Wallet consumption alerts DISABLED by default. Even once enabled, native alerts are 100% passive (notify only, zero auto-stop), fail silently if the Default Workflow User is deactivated, and suffer multi-hour pipeline latency.',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Immediately enable native 50%/75%/90% Digital Wallet threshold alerts AND verify an active Default Workflow User today (USD 0). Then layer an active on-platform circuit-breaker for real hard-stop enforcement.'
    });
  } else if (inv.hasGuardrailWrapper) {
    alertPts = 0;
    findings.push({
      id: 'FIN-003',
      severity: 'PASS',
      category: 'Digital Wallet Alert Coverage',
      title: `${alertCount} native Digital Wallet alert(s) active and paired with an on-platform guardrail wrapper`,
      components: [
        ...inv.consumptionAlerts.map((a) => a.name),
        ...inv.digitalWalletFlows.map((f) => f.name)
      ],
      evidence: 'Native Digital Wallet notifications are backed by an active guardrail wrapper for hard-cap enforcement.',
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Confirm quarterly that the Default Workflow User remains active and test circuit-breaker trip alerts in Sandbox.'
    });
  } else {
    alertPts = 6; // Passive alerts still lack hard spend caps
    findings.push({
      id: 'FIN-003',
      severity: 'P2 MEDIUM',
      category: 'Digital Wallet Alert Blindness',
      title: `${alertCount} native Digital Wallet alert(s) found — passive notification only (no hard spend cap)`,
      components: [
        ...inv.consumptionAlerts.map((a) => a.name),
        ...inv.digitalWalletFlows.map((f) => f.name)
      ],
      evidence:
        'Native Digital Wallet alerts are configured, which is good hygiene, but Salesforce does NOT throttle or block agents at 100% consumption; overages still execute and bill in arrears.',
      monthlyCredits: 40_000,
      monthlyUsd: 40_000 * RATE_CARD.usdPerCredit,
      p95Usd: 1_500,
      remediation:
        'Audit that the Default Workflow User is active and pair passive notifications with an active circuit-breaker wrapper.'
    });
  }
  scoreBreakdown.push({ label: 'Digital Wallet Alert Coverage', points: alertPts, max: 20 });

  // 4. Data 360 Aggressive / Idle Data Streams & Calculated Insights — max 15 pts
  const d360Count = inv.aggressiveDataStreams.length + inv.aggressiveCalculatedInsights.length;
  let d360Pts = 0;
  if (d360Count > 0) {
    d360Pts = Math.min(15, 6 + d360Count * 3);
    // Data Streams full refresh + hourly CXI easily burn 250k-900k credits/month
    const estMonthlyCredits = inv.aggressiveDataStreams.length * 180_000 + inv.aggressiveCalculatedInsights.length * 240_000;
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit;
    const p95RunawayUsd = estMonthlyUsd * 3.5; // Mirrors real-world CXI 6.2M credit spikes
    findings.push({
      id: 'FIN-004',
      severity: 'P1 HIGH',
      category: 'Data 360 Idle & High-Frequency Schedules',
      title: `${d360Count} Data Stream(s) / Calculated Insight(s) running aggressive Full-Refresh or sub-hourly/hourly schedules`,
      components: [
        ...inv.aggressiveDataStreams.map((d) => `${d.name} [DataStream: ${d.schedule} / ${d.mode}]`),
        ...inv.aggressiveCalculatedInsights.map((x) => `${x.name} [CXI: ${x.schedule}]`)
      ],
      evidence:
        'Full-refresh Data Streams and 24x7 hourly Calculated Insights (CXIs) continuously consume Data Services / Flex Credits even on weekends or when zero downstream segments/activations read them (a documented source of multi-million-credit bill shock).',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Switch eligible Data Streams from FULL_REFRESH to Incremental/Upsert, downgrade non-real-time CXIs to daily business-hours schedules, and retire unconsumed CXIs immediately.'
    });
  } else {
    findings.push({
      id: 'FIN-004',
      severity: 'PASS',
      category: 'Data 360 Idle & High-Frequency Schedules',
      title: 'No aggressive Data 360 Data Stream or CXI schedules detected in scanned scope',
      components: ['Data Streams & Calculated Insights'],
      evidence: 'No FULL_REFRESH or sub-hourly/hourly Data 360 schedules flagged (confirm Data Cloud Admin permissions if scanning live org).',
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Review Data 360 Consumption Cards monthly to ensure new streams default to Incremental refresh.'
    });
  }
  scoreBreakdown.push({ label: 'Data 360 Stream/CXI Efficiency', points: d360Pts, max: 15 });

  // 5. TenantEnrichedUsageEvent__dll Data Space Mapping — max 10 pts
  let dllPts = 0;
  if (!inv.usageEventMapped) {
    dllPts = 10;
    const estMonthlyCredits = 75_000; // Unattributed waste & uncontested billing regressions
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit;
    const p95RunawayUsd = 1_800;
    findings.push({
      id: 'FIN-005',
      severity: 'P1 HIGH',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'TenantEnrichedUsageEvent__dll is NOT mapped to a Data Space (zero-credit forensic auditing blocked)',
      components: ['Data Lake Object: TenantEnrichedUsageEvent__dll (Unmapped)'],
      evidence:
        'Without mapping TenantEnrichedUsageEvent__dll into a Data Space, FinOps/Admin teams cannot run zero-credit sfsqlquery attribution by Agent/Department, cannot perform CFO chargeback, and cannot audit invoices against Order Forms for double-billing regressions.',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'In Data 360 Setup -> Data Spaces -> default (or FinOps Data Space) -> Add Data -> map Data Lake Object TenantEnrichedUsageEvent__dll immediately (USD 0 native configuration).'
    });
  } else {
    findings.push({
      id: 'FIN-005',
      severity: 'PASS',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'TenantEnrichedUsageEvent__dll is mapped to a Data Space',
      components: inv.dataSpaces.length > 0 ? inv.dataSpaces : ['Data Space Mapping Verified'],
      evidence: 'Zero-credit forensic telemetry queries via sfsqlquery / computeConsumption are unlocked.',
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Schedule monthly automated reconciliation of TenantEnrichedUsageEvent__dll totals against Salesforce invoices.'
    });
  }
  scoreBreakdown.push({ label: 'Usage DLO Data Space Mapping', points: dllPts, max: 10 });

  // 6. Sandbox Blind Spot (16 Flex Credits / USD 0.08 per action, Digital Wallet unavailable) — max 5 pts
  let sbxPts = 0;
  if (inv.isSandbox) {
    sbxPts = 5;
    const estMonthlyCredits = 14_500 * RATE_CARD.sandboxActionCredits; // 232,000 credits
    const estMonthlyUsd = estMonthlyCredits * RATE_CARD.usdPerCredit; // USD 1,160/mo
    const p95RunawayUsd = estMonthlyUsd * 3.0;
    findings.push({
      id: 'FIN-006',
      severity: 'P1 HIGH',
      category: 'Sandbox Telemetry Blind Spot',
      title: 'Sandbox Agentforce execution burns 16 Flex Credits (USD 0.08)/action while Digital Wallet is completely unavailable',
      components: ['Sandbox Org Fleet (Digital Wallet Cards & Usage Alerts = N/A in Sandboxes)'],
      evidence:
        'Salesforce Digital Wallet Consumption Cards, Usage Alerts, and TenantEnrichedUsageEvent__dll do NOT run inside Sandboxes, yet Sandbox Agentforce executions deduct 16 Flex Credits/action directly from your shared tenant pool.',
      monthlyCredits: estMonthlyCredits,
      monthlyUsd: estMonthlyUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Enforce strict low hourly caps in Sandbox custom settings/metadata, mock LLM actions in automated QA regression suites, and run pre-deploy credit diffs before promoting Flows/Agents.'
    });
  }
  scoreBreakdown.push({ label: 'Sandbox Blind-Spot Exposure', points: sbxPts, max: 5 });

  const riskScore = Math.min(
    100,
    scoreBreakdown.reduce((sum, item) => sum + item.points, 0)
  );

  let riskTier = 'LOW';
  let riskColor = '#16a34a';
  if (riskScore >= 75) {
    riskTier = 'CRITICAL';
    riskColor = '#dc2626';
  } else if (riskScore >= 50) {
    riskTier = 'HIGH';
    riskColor = '#ea580c';
  } else if (riskScore >= 25) {
    riskTier = 'MODERATE';
    riskColor = '#d97706';
  }

  const totalMonthlyCredits = findings.reduce((sum, f) => sum + f.monthlyCredits, 0);
  const totalMonthlyUsd = findings.reduce((sum, f) => sum + f.monthlyUsd, 0);
  const totalAnnualUsd = totalMonthlyUsd * 12;
  const totalP95Usd = findings.reduce((sum, f) => sum + f.p95Usd, 0);

  const severityOrder = { 'P0 CRITICAL': 0, 'P1 HIGH': 1, 'P2 MEDIUM': 2, PASS: 3 };
  findings.sort((a, b) => (severityOrder[a.severity] ?? 9) - (severityOrder[b.severity] ?? 9));

  const counts = {
    critical: findings.filter((f) => f.severity === 'P0 CRITICAL').length,
    high: findings.filter((f) => f.severity === 'P1 HIGH').length,
    medium: findings.filter((f) => f.severity === 'P2 MEDIUM').length,
    pass: findings.filter((f) => f.severity === 'PASS').length
  };

  return {
    riskScore,
    riskTier,
    riskColor,
    scoreBreakdown,
    totalMonthlyCredits,
    totalMonthlyUsd,
    totalAnnualUsd,
    totalP95Usd,
    counts,
    findings
  };
}

// ============================================================================
// SELF-CONTAINED EXECUTIVE HTML REPORT GENERATOR (ZERO EXTERNAL ASSETS)
// ============================================================================

function renderRiskGaugeSvg(score, tier, color) {
  const radius = 66;
  const circumference = 2 * Math.PI * radius;
  const clamped = Math.max(0, Math.min(100, Number(score) || 0));
  const dashOffset = circumference * (1 - clamped / 100);
  const safeColor = escapeHtml(color);

  return `<svg viewBox="0 0 180 180" width="176" height="176" role="img" aria-label="FinOps Risk Score ${clamped} out of 100">
    <circle cx="90" cy="90" r="${radius}" fill="none" stroke="#e2e8f0" stroke-width="14" />
    <circle cx="90" cy="90" r="${radius}" fill="none" stroke="${safeColor}" stroke-width="14"
      stroke-linecap="round"
      stroke-dasharray="${circumference.toFixed(2)}"
      stroke-dashoffset="${dashOffset.toFixed(2)}"
      transform="rotate(-90 90 90)" />
    <text x="90" y="84" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="38" font-weight="800" fill="#0f172a" style="font-variant-numeric:tabular-nums">${clamped}</text>
    <text x="90" y="106" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="11" font-weight="700" fill="#64748b">OF 100 RISK</text>
    <rect x="44" y="118" width="92" height="22" rx="11" fill="${safeColor}" fill-opacity="0.14" />
    <text x="90" y="133" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="11" font-weight="800" fill="${safeColor}">${escapeHtml(tier)}</text>
  </svg>`;
}

function renderExposureBarsSvg(findings) {
  const active = findings.filter((f) => f.monthlyUsd > 0);
  if (active.length === 0) {
    return `<svg viewBox="0 0 640 90" width="100%" height="90" role="img" aria-label="Zero estimated credit leaks">
      <rect x="0" y="12" width="640" height="64" rx="10" fill="#f0fdf4" stroke="#bbf7d0" />
      <text x="320" y="50" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="14" font-weight="700" fill="#166534">Zero Active Credit Leak Exposure Detected in Scanned Scope</text>
    </svg>`;
  }

  const maxUsd = Math.max(...active.map((f) => f.monthlyUsd), 1);
  const rowH = 42;
  const height = active.length * rowH + 16;
  const barX = 215;
  const barMaxW = 285;
  const valueX = barX + barMaxW + 12;

  const rows = active
    .map((f, idx) => {
      const y = 12 + idx * rowH;
      const w = Math.max(8, Math.round((f.monthlyUsd / maxUsd) * barMaxW));
      const fill =
        f.severity === 'P0 CRITICAL' ? '#dc2626' : f.severity === 'P1 HIGH' ? '#ea580c' : '#d97706';
      const label = f.category.length > 30 ? f.category.slice(0, 29) + '...' : f.category;
      return `
      <g>
        <text x="0" y="${y + 18}" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="12" font-weight="600" fill="#1e293b">${escapeHtml(label)}</text>
        <rect x="${barX}" y="${y + 4}" width="${barMaxW}" height="20" rx="6" fill="#f1f5f9" />
        <rect x="${barX}" y="${y + 4}" width="${w}" height="20" rx="6" fill="${fill}" />
        <text x="${valueX}" y="${y + 18}" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="12" font-weight="700" fill="#0f172a" style="font-variant-numeric:tabular-nums">${escapeHtml(formatUsd(f.monthlyUsd))}/mo</text>
      </g>`;
    })
    .join('');

  return `<svg viewBox="0 0 640 ${height}" width="100%" height="${height}" role="img" aria-label="Estimated Monthly USD Exposure by Leak Vector">${rows}</svg>`;
}

function generateHtmlReport(inventory, analysis, meta) {
  const sevBadgeClass = (sev) => {
    if (sev === 'P0 CRITICAL') return 'badge-critical';
    if (sev === 'P1 HIGH') return 'badge-high';
    if (sev === 'P2 MEDIUM') return 'badge-medium';
    return 'badge-pass';
  };

  const findingRows = analysis.findings
    .map((f) => {
      const compList = f.components
        .slice(0, 6)
        .map((item) => `<li><code>${escapeHtml(item)}</code></li>`)
        .join('');
      const extraCount = f.components.length > 6 ? `<li class="muted">+ ${f.components.length - 6} additional component(s)</li>` : '';

      return `
        <tr>
          <td>
            <div class="sev-cell">
              <span class="badge ${sevBadgeClass(f.severity)}">${escapeHtml(f.severity)}</span>
              <span class="finding-id">${escapeHtml(f.id)}</span>
            </div>
          </td>
          <td>
            <div class="finding-title">${escapeHtml(f.title)}</div>
            <div class="finding-cat">${escapeHtml(f.category)}</div>
            <p class="finding-evidence">${escapeHtml(f.evidence)}</p>
            <ul class="comp-list">${compList}${extraCount}</ul>
          </td>
          <td class="num-col">
            <div class="usd-val">${escapeHtml(formatUsd(f.monthlyUsd))}<span class="per-mo">/mo</span></div>
            <div class="credits-val">${escapeHtml(formatNumber(f.monthlyCredits))} Flex Cr/mo</div>
            ${
              f.p95Usd > 0
                ? `<div class="p95-val">P95 Spike: ${escapeHtml(formatUsd(f.p95Usd))}</div>`
                : '<div class="p95-val muted">Baseline healthy</div>'
            }
          </td>
          <td class="remediation-col">${escapeHtml(f.remediation)}</td>
        </tr>`;
    })
    .join('\n');

  const breakdownBars = analysis.scoreBreakdown
    .map((b) => {
      const pct = Math.round((b.points / b.max) * 100);
      const tone = pct >= 75 ? '#dc2626' : pct >= 45 ? '#ea580c' : pct > 0 ? '#d97706' : '#16a34a';
      return `
        <div class="bd-row">
          <div class="bd-head">
            <span>${escapeHtml(b.label)}</span>
            <strong>${b.points} / ${b.max} pts</strong>
          </div>
          <div class="bd-track"><div class="bd-fill" style="width:${pct}%;background:${tone}"></div></div>
        </div>`;
    })
    .join('');

  const notesHtml =
    inventory.notes && inventory.notes.length > 0
      ? `<div class="notes-box">
          <strong>Scanner Telemetry Notes:</strong>
          <ul>${inventory.notes.map((n) => `<li>${escapeHtml(n)}</li>`).join('')}</ul>
        </div>`
      : '';

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Salesforce Agentforce &amp; Data 360 — 60-Second Credit Leak Audit Report</title>
  <style>
    :root {
      --bg: #f8fafc;
      --surface: #ffffff;
      --slate-950: #0b1324;
      --slate-900: #0f172a;
      --slate-700: #334155;
      --slate-600: #475569;
      --slate-500: #64748b;
      --border: #e2e8f0;
      --accent: #0284c7;
      --accent-soft: #e0f2fe;
      --critical: #dc2626;
      --critical-bg: #fef2f2;
      --high: #ea580c;
      --high-bg: #fff7ed;
      --medium: #b45309;
      --medium-bg: #fffbeb;
      --pass: #15803d;
      --pass-bg: #f0fdf4;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Salesforce Sans", "Segoe UI", Roboto, system-ui, sans-serif;
      background: var(--bg);
      color: var(--slate-900);
      line-height: 1.5;
      -webkit-font-smoothing: antialiased;
      text-rendering: optimizeLegibility;
    }
    .hero {
      background: linear-gradient(135deg, #0b1324 0%, #172554 55%, #0c4a6e 100%);
      color: #f8fafc;
      padding: 32px 24px 36px;
      border-bottom: 4px solid #38bdf8;
    }
    .container {
      max-width: 1180px;
      margin: 0 auto;
    }
    .hero-top {
      display: flex;
      justify-content: space-between;
      align-items: flex-start;
      flex-wrap: wrap;
      gap: 16px;
    }
    .pill-zero {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      background: rgba(16, 185, 129, 0.16);
      border: 1px solid rgba(52, 211, 153, 0.45);
      color: #a7f3d0;
      padding: 6px 12px;
      border-radius: 999px;
      font-size: 12px;
      font-weight: 700;
      letter-spacing: 0.02em;
    }
    .hero h1 {
      margin: 12px 0 6px;
      font-size: 28px;
      font-weight: 800;
      letter-spacing: -0.02em;
    }
    .hero-sub {
      margin: 0;
      color: #cbd5e1;
      font-size: 14px;
    }
    .meta-strip {
      display: flex;
      flex-wrap: wrap;
      gap: 18px;
      margin-top: 18px;
      padding-top: 14px;
      border-top: 1px solid rgba(148, 163, 184, 0.25);
      font-size: 12px;
      color: #cbd5e1;
    }
    .meta-strip strong { color: #ffffff; }
    .meta-strip div { overflow-wrap: anywhere; word-break: break-word; }
    main {
      padding: 28px 24px 48px;
    }
    .kpi-grid {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 16px;
      margin-bottom: 24px;
    }
    .kpi-card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 18px 20px;
      box-shadow: 0 1px 3px rgba(15, 23, 42, 0.04);
    }
    .kpi-label {
      font-size: 12px;
      font-weight: 700;
      text-transform: uppercase;
      letter-spacing: 0.04em;
      color: var(--slate-500);
    }
    .kpi-value {
      margin-top: 6px;
      font-size: 26px;
      font-weight: 800;
      letter-spacing: -0.02em;
      font-variant-numeric: tabular-nums;
      color: var(--slate-900);
    }
    .kpi-value.danger { color: var(--critical); }
    .kpi-value.warn { color: var(--high); }
    .kpi-value.healthy { color: var(--pass); }
    .kpi-sub {
      margin-top: 4px;
      font-size: 12px;
      color: var(--slate-600);
    }
    .two-col {
      display: grid;
      grid-template-columns: 360px 1fr;
      gap: 20px;
      margin-bottom: 24px;
    }
    .card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 22px;
      box-shadow: 0 1px 3px rgba(15, 23, 42, 0.04);
      margin-bottom: 22px;
    }
    .two-col .card { margin-bottom: 0; }
    .card h2 {
      margin: 0 0 14px;
      font-size: 17px;
      font-weight: 800;
      color: var(--slate-900);
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
    }
    .gauge-wrap {
      display: flex;
      flex-direction: column;
      align-items: center;
      margin-bottom: 14px;
    }
    .bd-row { margin-bottom: 10px; }
    .bd-head {
      display: flex;
      justify-content: space-between;
      font-size: 12px;
      color: var(--slate-700);
      margin-bottom: 4px;
    }
    .bd-head strong { font-variant-numeric: tabular-nums; }
    .bd-track {
      height: 7px;
      background: #e2e8f0;
      border-radius: 999px;
      overflow: hidden;
    }
    .bd-fill {
      height: 100%;
      border-radius: 999px;
    }
    .rate-box {
      margin-top: 16px;
      padding: 12px 14px;
      background: #f8fafc;
      border: 1px solid var(--border);
      border-radius: 10px;
      font-size: 12px;
      color: var(--slate-700);
    }
    .rate-box strong { color: var(--slate-900); }
    table {
      width: 100%;
      border-collapse: collapse;
      font-size: 13px;
    }
    thead th {
      text-align: left;
      padding: 11px 12px;
      background: #f1f5f9;
      color: var(--slate-700);
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.05em;
      border-bottom: 2px solid var(--border);
    }
    tbody td {
      padding: 14px 12px;
      border-bottom: 1px solid var(--border);
      vertical-align: top;
    }
    tbody tr:last-child td { border-bottom: none; }
    .sev-cell {
      display: flex;
      flex-direction: column;
      gap: 6px;
      min-width: 108px;
    }
    .badge {
      display: inline-block;
      padding: 4px 8px;
      border-radius: 6px;
      font-size: 11px;
      font-weight: 800;
      text-align: center;
      letter-spacing: 0.03em;
    }
    .badge-critical { background: var(--critical-bg); color: var(--critical); border: 1px solid #fecaca; }
    .badge-high { background: var(--high-bg); color: var(--high); border: 1px solid #fed7aa; }
    .badge-medium { background: var(--medium-bg); color: var(--medium); border: 1px solid #fde68a; }
    .badge-pass { background: var(--pass-bg); color: var(--pass); border: 1px solid #bbf7d0; }
    .finding-id {
      font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      font-size: 11px;
      color: var(--slate-500);
    }
    .finding-title {
      font-weight: 700;
      font-size: 14px;
      color: var(--slate-900);
      margin-bottom: 3px;
    }
    .finding-cat {
      font-size: 11px;
      font-weight: 700;
      text-transform: uppercase;
      color: var(--accent);
      margin-bottom: 6px;
    }
    .finding-evidence {
      margin: 0 0 8px;
      color: var(--slate-600);
      font-size: 12.5px;
    }
    .comp-list {
      margin: 0;
      padding-left: 16px;
      font-size: 12px;
      color: var(--slate-700);
    }
    .comp-list li { margin-bottom: 3px; }
    code {
      font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      background: #f1f5f9;
      padding: 1px 5px;
      border-radius: 4px;
      font-size: 11.5px;
      color: #0f172a;
      overflow-wrap: anywhere;
      word-break: break-word;
    }
    .num-col {
      min-width: 145px;
      white-space: nowrap;
      font-variant-numeric: tabular-nums;
    }
    .usd-val {
      font-size: 15px;
      font-weight: 800;
      color: var(--slate-900);
    }
    .per-mo { font-size: 11px; font-weight: 600; color: var(--slate-500); }
    .credits-val { font-size: 11.5px; color: var(--slate-600); margin-top: 2px; }
    .p95-val { font-size: 11.5px; font-weight: 700; color: var(--critical); margin-top: 4px; }
    .muted { color: var(--slate-500) !important; font-weight: 500 !important; }
    .remediation-col {
      min-width: 220px;
      font-size: 12.5px;
      color: var(--slate-700);
    }
    .plan-grid {
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 16px;
    }
    .plan-col {
      background: #f8fafc;
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 16px;
    }
    .plan-tag {
      display: inline-block;
      font-size: 11px;
      font-weight: 800;
      text-transform: uppercase;
      letter-spacing: 0.04em;
      padding: 3px 8px;
      border-radius: 999px;
      margin-bottom: 8px;
    }
    .tag-now { background: #dcfce7; color: #166534; }
    .tag-sprint { background: #e0f2fe; color: #075985; }
    .tag-guard { background: #ede9fe; color: #5b21b6; }
    .plan-col h3 {
      margin: 0 0 10px;
      font-size: 14px;
      font-weight: 800;
    }
    .plan-col ol {
      margin: 0;
      padding-left: 18px;
      font-size: 12.5px;
      color: var(--slate-700);
    }
    .plan-col li { margin-bottom: 7px; }
    .MeterWard-callout {
      margin-top: 18px;
      padding: 18px 20px;
      border-radius: 12px;
      background: linear-gradient(135deg, #f0f9ff 0%, #f8fafc 100%);
      border: 1px solid #bae6fd;
      display: flex;
      justify-content: space-between;
      align-items: center;
      flex-wrap: wrap;
      gap: 16px;
    }
    .MeterWard-callout h3 {
      margin: 0 0 6px;
      font-size: 15px;
      color: #0c4a6e;
    }
    .MeterWard-callout p {
      margin: 0;
      font-size: 12.5px;
      color: var(--slate-700);
      max-width: 780px;
    }
    .MeterWard-pill {
      background: #0f172a;
      color: #f8fafc;
      padding: 10px 16px;
      border-radius: 9px;
      font-size: 12px;
      font-weight: 700;
      white-space: nowrap;
    }
    .notes-box {
      margin-top: 16px;
      padding: 12px 16px;
      background: #f8fafc;
      border-left: 3px solid var(--accent);
      font-size: 12px;
      color: var(--slate-600);
    }
    .notes-box ul { margin: 6px 0 0; padding-left: 18px; }
    footer {
      text-align: center;
      font-size: 11.5px;
      color: var(--slate-500);
      padding-top: 12px;
      border-top: 1px solid var(--border);
    }
    .table-wrap {
      width: 100%;
      overflow-x: auto;
      -webkit-overflow-scrolling: touch;
    }
    svg {
      max-width: 100%;
      height: auto;
    }
    @media (max-width: 960px) {
      .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .two-col { grid-template-columns: 1fr; }
      .plan-grid { grid-template-columns: 1fr; }
    }
    @media (max-width: 600px) {
      .kpi-grid { grid-template-columns: 1fr; }
      .MeterWard-pill { white-space: normal; }
    }
    @page {
      margin: 12mm;
    }
    @media print {
      body { background: #ffffff; }
      .hero,
      .badge,
      .bd-fill,
      .plan-tag,
      .pill-zero,
      .MeterWard-callout,
      .MeterWard-pill,
      thead th {
        -webkit-print-color-adjust: exact;
        print-color-adjust: exact;
      }
      .hero { padding: 20px 18px 22px; }
      .card, .kpi-card, .MeterWard-callout, tr { break-inside: avoid; page-break-inside: avoid; box-shadow: none; }
      thead { display: table-header-group; }
      .table-wrap { overflow: visible; }
      .page-break { page-break-before: always; }
    }
  </style>
</head>
<body>
  <header class="hero">
    <div class="container">
      <div class="hero-top">
        <div>
          <span class="pill-zero">ZERO-EGRESS VERIFIED &bull; 0 OUTBOUND BYTES &bull; READ-ONLY SCAN</span>
          <h1>Salesforce Agentforce &amp; Data 360 Credit Leak Audit</h1>
          <p class="hero-sub">Executive FinOps Risk Assessment &amp; 1-Page Mitigation Plan — Generated by <code>sf-credit-leak-scanner.mjs</code> v${escapeHtml(VERSION)} (MIT Open-Source)</p>
        </div>
      </div>
      <div class="meta-strip">
        <div><strong>Target:</strong> ${escapeHtml(inventory.targetLabel)}</div>
        <div><strong>Mode:</strong> ${escapeHtml(inventory.sourceType)}</div>
        <div><strong>Generated (UTC):</strong> ${escapeHtml(meta.timestampUtc)}</div>
        <div><strong>Integrity SHA-256:</strong> <code>${escapeHtml(meta.fingerprint)}</code></div>
      </div>
    </div>
  </header>

  <main class="container">
    <section class="kpi-grid">
      <div class="kpi-card">
        <div class="kpi-label">FinOps Risk Score</div>
        <div class="kpi-value ${analysis.riskScore >= 75 ? 'danger' : analysis.riskScore >= 50 ? 'warn' : analysis.riskScore === 0 ? 'healthy' : ''}">${analysis.riskScore} / 100</div>
        <div class="kpi-sub">Severity Band: <strong>${escapeHtml(analysis.riskTier)} EXPOSURE</strong></div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Est. Monthly Baseline Leak</div>
        <div class="kpi-value ${analysis.totalMonthlyUsd > 0 ? 'danger' : 'healthy'}">${escapeHtml(formatUsd(analysis.totalMonthlyUsd))}</div>
        <div class="kpi-sub">${escapeHtml(formatNumber(analysis.totalMonthlyCredits))} Flex Credits / month (${escapeHtml(formatUsd(analysis.totalAnnualUsd))}/yr)</div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Runaway Incident P95 Risk</div>
        <div class="kpi-value ${analysis.totalP95Usd > 0 ? 'warn' : 'healthy'}">${escapeHtml(formatUsd(analysis.totalP95Usd))}</div>
        <div class="kpi-sub">Single uncapped loop or CXI spike (30-day overage exposure)</div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Findings Summary</div>
        <div class="kpi-value">${analysis.counts.critical} P0 &bull; ${analysis.counts.high} P1</div>
        <div class="kpi-sub">${analysis.counts.medium} Medium &bull; ${analysis.counts.pass} Passed Checks</div>
      </div>
    </section>

    <section class="two-col">
      <div class="card">
        <h2>Risk Score Breakdown</h2>
        <div class="gauge-wrap">
          ${renderRiskGaugeSvg(analysis.riskScore, analysis.riskTier, analysis.riskColor)}
        </div>
        ${breakdownBars}
      </div>

      <div class="card">
        <h2>Estimated Monthly USD Exposure by Leak Vector</h2>
        ${renderExposureBarsSvg(analysis.findings)}
        <div class="rate-box">
          <strong>Salesforce 2026 Rate Card Calibration:</strong>
          USD 500 per 100,000 Flex Credits (<strong>USD 0.005 / credit</strong>) &bull;
          Standard Agentforce Action = <strong>20 credits (USD 0.10)</strong> &bull;
          Voice Action = <strong>30 credits (USD 0.15)</strong> &bull;
          Sandbox Action = <strong>16 credits (USD 0.08)</strong> (Digital Wallet blind spot) &bull;
          <strong>10x Trap</strong> = lightweight 2-credit (USD 0.01) work escalated to 20-credit (USD 0.10) agentic cascades.
          Estimates are conservative engineering models; validate exact billed units against <code>TenantEnrichedUsageEvent__dll</code>.
        </div>
        ${notesHtml}
      </div>
    </section>

    <section class="card">
      <h2>Prioritized Credit Leak Findings</h2>
      <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Priority</th>
            <th>Finding, Root Cause &amp; Affected Metadata</th>
            <th>Est. Monthly Leak</th>
            <th>Recommended Action</th>
          </tr>
        </thead>
        <tbody>
          ${findingRows}
        </tbody>
      </table>
      </div>
    </section>

    <section class="card page-break">
      <h2>1-Page FinOps Mitigation Plan (Executive Action Sheet)</h2>
      <div class="plan-grid">
        <div class="plan-col">
          <span class="plan-tag tag-now">Phase 1 &bull; Next 60 Minutes (USD 0 Native)</span>
          <h3>Stop Immediate Blindness</h3>
          <ol>
            <li><strong>Enable Digital Wallet Alerts:</strong> Activate 50%, 75%, and 90% Consumption Threshold Alert Flows and verify the <em>Default Workflow User</em> is active.</li>
            <li><strong>Map Usage Telemetry DLO:</strong> Add <code>TenantEnrichedUsageEvent__dll</code> to your Data Space to unlock zero-credit forensic SQL queries.</li>
            <li><strong>Audit Idle Data 360 Schedules:</strong> Switch <code>FULL_REFRESH</code> Data Streams to Incremental and pause unconsumed hourly CXIs.</li>
            <li><strong>Cap Sandbox QA Runs:</strong> Mock LLM/Prompt calls in automated Sandbox test suites (16 Flex Credits/action burn from your production pool with zero Digital Wallet visibility).</li>
          </ol>
        </div>

        <div class="plan-col">
          <span class="plan-tag tag-sprint">Phase 2 &bull; This Sprint (Architecture)</span>
          <h3>Eliminate 10x Multipliers</h3>
          <ol>
            <li><strong>Refactor Flow Loops:</strong> Remove <code>&lt;actionCalls&gt;</code> and DML inside Flow <code>&lt;loops&gt;</code>; bulkify inputs into single Invocable Apex calls.</li>
            <li><strong>Add Recursion Guards:</strong> Enforce static <code>Set&lt;Id&gt;</code> guards on after-update Triggers touching Case, Lead, Contact, and MessagingSession.</li>
            <li><strong>Add Pre-Deploy CI/CD Gate:</strong> Run static credit-diff checks on every Pull Request before promoting Flows, Triggers, or GenAiFunctions to Production.</li>
            <li><strong>Verify Order Form Billing:</strong> Reconcile monthly <code>TenantEnrichedUsageEvent__dll</code> totals against Salesforce invoices to catch double-counting regressions.</li>
          </ol>
        </div>

        <div class="plan-col">
          <span class="plan-tag tag-guard">Phase 3 &bull; Permanent Hard Firewall</span>
          <h3>Close Native Platform Gaps</h3>
          <ol>
            <li><strong>Layer-1 Inline Guardrail (&lt;50ms, 0 Extra Credits):</strong> Wrap custom agent actions with a Platform-Cache budget check before any Flex Credit burns.</li>
            <li><strong>Layer-2 Autonomous Kill-Switch (~1-3s):</strong> Deactivate runaway <code>BotVersion</code> records automatically via <code>ConnectApi.BotVersionActivation</code> when hourly caps breach.</li>
            <li><strong>Layer-3 CFO Chargeback &amp; Contract Optimizer:</strong> Allocate real USD spend by department (CSV/FOCUS export) and compare Flex PayGo vs Profile Pricing vs AELA.</li>
          </ol>
        </div>
      </div>

      <div class="MeterWard-callout">
        <div>
          <h3>Need Automated Hard Spend Caps Without Deploying MuleSoft (USD 2,000+/mo) or Moving Data Off Salesforce?</h3>
          <p>
            Native Digital Wallet alerts are passive and never stop overages. <strong>MeterWard FinOps Guard</strong> (100% On-Platform Salesforce 2GP, API v65.0) delivers Layer-1 &lt;50ms inline circuit-breakers, Layer-2 ~1-3s autonomous Bot deactivation, Pre-Deploy CI/CD Credit Diffs, CFO Chargeback, and Forensic Invoice Auditing — with <strong>Zero Data Egress</strong> (0 Remote Site Settings, 0 outbound Named Credentials, 0 external servers) so InfoSec review clears without a SOC 2 blocker.
          </p>
        </div>
        <div class="MeterWard-pill">MeterWard 2GP &bull; 100% Zero-Egress</div>
      </div>
    </section>

    <footer>
      Generated locally on ${escapeHtml(meta.hostOs)} using <code>sf-credit-leak-scanner.mjs</code> v${escapeHtml(VERSION)} (MIT License) &bull;
      Zero network calls executed &bull; Zero DML executed &bull; Audit Fingerprint: <code>${escapeHtml(meta.fingerprint)}</code>
    </footer>
  </main>
</body>
</html>`;
}

// ============================================================================
// CLI RUNNER
// ============================================================================

async function main() {
  const opts = parseArgs(process.argv.slice(2));

  if (opts.version) {
    console.log(`sf-credit-leak-scanner v${VERSION}`);
    return;
  }

  if (opts.help || (!opts.demo && !opts.projectDir && !opts.targetOrg)) {
    printHelp();
    if (!opts.help) {
      console.log(`${c.yellow}Tip: Run "node sf-credit-leak-scanner.mjs --demo" to generate a sample audit report in 2 seconds.${c.reset}\n`);
    }
    return;
  }

  console.log(`\n${c.bold}${c.cyan}=== 60-Second Salesforce Credit Leak Scanner v${VERSION} (Zero-Egress) ===${c.reset}`);
  console.log(`${c.dim}Guarantee: 0 outbound HTTP calls | 0 DML operations | 100% local execution${c.reset}\n`);

  let inventory;
  if (opts.demo) {
    const steps = [
      'Inspecting active BotVersion & GenAiPlannerBundle guardrail coverage...',
      'Scanning Flows, Apex Triggers & Queueables for 10x Flex Credit traps (USD 0.01 -> USD 0.10)...',
      'Checking Digital Wallet TenantConsumptionAlert & Default Workflow User status...',
      'Auditing Data 360 Data Streams & Calculated Insights for aggressive/idle schedules...',
      'Verifying TenantEnrichedUsageEvent__dll Data Space mapping & Sandbox blind spots...'
    ];
    for (let i = 0; i < steps.length; i += 1) {
      console.log(`${c.blue}[${i + 1}/5]${c.reset} ${steps[i]}`);
      if (!opts.noDelay) await sleep(340);
    }
    inventory = buildDemoInventory();
  } else {
    let liveInv = null;
    let localInv = null;
    if (opts.targetOrg) {
      console.log(`${c.blue}[1/2]${c.reset} Running strictly read-only sf CLI queries against org "${opts.targetOrg}"...`);
      liveInv = scanLiveOrg(opts.targetOrg);
    }
    if (opts.projectDir) {
      console.log(`${c.blue}[${opts.targetOrg ? '2/2' : '1/1'}]${c.reset} Scanning local SFDX metadata in "${path.resolve(opts.projectDir)}"...`);
      localInv = scanLocalProject(opts.projectDir);
    }
    inventory = mergeInventories(liveInv, localInv);
  }

  const analysis = analyzeInventory(inventory);
  const timestampUtc = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  const fingerprint = crypto
    .createHash('sha256')
    .update(JSON.stringify({ target: inventory.targetLabel, score: analysis.riskScore, findings: analysis.findings.map((f) => f.id + ':' + f.severity) }))
    .digest('hex')
    .slice(0, 16);

  const meta = {
    timestampUtc,
    fingerprint,
    hostOs: `${os.platform()} ${os.release()} / Node ${process.version}`
  };

  const outPath = path.resolve(opts.outFile);
  const html = generateHtmlReport(inventory, analysis, meta);
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, html, 'utf8');

  if (opts.jsonFile) {
    const jsonPath = path.resolve(opts.jsonFile);
    fs.mkdirSync(path.dirname(jsonPath), { recursive: true });
    fs.writeFileSync(
      jsonPath,
      JSON.stringify({ version: VERSION, meta, rateCard: RATE_CARD, inventory, analysis }, null, 2),
      'utf8'
    );
  }

  // Executive CLI Summary
  const scoreTone = analysis.riskScore >= 75 ? c.red : analysis.riskScore >= 50 ? c.yellow : c.green;
  console.log(`\n${c.bold}--- AUDIT SUMMARY ---${c.reset}`);
  console.log(`Target:                  ${inventory.targetLabel}`);
  console.log(`FinOps Risk Score:       ${scoreTone}${c.bold}${analysis.riskScore} / 100 (${analysis.riskTier} EXPOSURE)${c.reset}`);
  console.log(`Est. Monthly Leak:       ${c.red}${c.bold}${formatUsd(analysis.totalMonthlyUsd)}/mo${c.reset} (${formatNumber(analysis.totalMonthlyCredits)} Flex Credits/mo)`);
  console.log(`Est. Annualized Waste:   ${formatUsd(analysis.totalAnnualUsd)}/yr`);
  console.log(`Runaway Incident P95:    ${c.yellow}${formatUsd(analysis.totalP95Usd)}${c.reset} (30-day uncapped spike risk)`);
  console.log(`Findings:                ${analysis.counts.critical} P0 Critical | ${analysis.counts.high} P1 High | ${analysis.counts.medium} P2 Medium | ${analysis.counts.pass} Passed\n`);

  for (const f of analysis.findings) {
    const badgeColor =
      f.severity === 'P0 CRITICAL' ? c.red : f.severity === 'P1 HIGH' ? c.yellow : f.severity === 'PASS' ? c.green : c.cyan;
    console.log(`  ${badgeColor}[${f.severity}]${c.reset} ${f.id} — ${f.title}`);
    if (f.monthlyUsd > 0) {
      console.log(`      ${c.dim}Est. Leak: ${formatUsd(f.monthlyUsd)}/mo (${formatNumber(f.monthlyCredits)} credits) | P95 Spike: ${formatUsd(f.p95Usd)}${c.reset}`);
    }
  }

  console.log(`\n${c.green}${c.bold}HTML Executive Report saved:${c.reset} ${outPath}`);
  if (opts.jsonFile) {
    console.log(`${c.green}${c.bold}JSON Findings saved:${c.reset}        ${path.resolve(opts.jsonFile)}`);
  }
  console.log(`${c.dim}Open the HTML report in any browser (100% offline, Ctrl+P ready for PDF export).${c.reset}\n`);
}

main().catch((err) => {
  console.error(`\n${c.red}[ERROR]${c.reset} ${err.message}\n`);
  process.exitCode = 1;
});
