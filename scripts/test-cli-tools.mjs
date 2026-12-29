#!/usr/bin/env node
/**
 * Automated End-to-End Test Suite for MeterWard CLI Tools:
 *  - scripts/sf-credit-leak-scanner.mjs
 *  - scripts/cicd-credit-diff.mjs
 * Zero external dependencies. Runs cleanly in os.tmpdir() and deletes all fixtures in finally.
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const SCANNER = path.join(REPO_ROOT, 'scripts', 'sf-credit-leak-scanner.mjs');
const CREDIT_DIFF = path.join(REPO_ROOT, 'scripts', 'cicd-credit-diff.mjs');

const tmpBase = fs.mkdtempSync(path.join(os.tmpdir(), 'mw-cli-tests-'));
let passed = 0;

function runTest(name, fn) {
    try {
        fn();
        passed += 1;
        console.log(`  PASS  ${name}`);
    } catch (err) {
        console.error(`  FAIL  ${name}\n        ${err.stack || err.message}`);
        process.exitCode = 1;
    }
}

try {
    console.log('=== MeterWard CLI Automated Test Suite ===');

    runTest('Zero-Egress Static Verification on both CLI tools (no http/https/net/tls/fetch)', () => {
        for (const toolPath of [SCANNER, CREDIT_DIFF]) {
            const src = fs.readFileSync(toolPath, 'utf8');
            const stripped = src
                .replace(/\/\*[\s\S]*?\*\//g, '')
                .replace(/\/\/[^\r\n]*/g, '');
            assert.equal(/\bfrom\s+['"](node:)?(http|https|http2|net|tls|dns|dgram)['"]/.test(stripped), false, `${path.basename(toolPath)} must not import network modules`);
            assert.equal(/\bfetch\s*\(/.test(stripped), false, `${path.basename(toolPath)} must not invoke fetch()`);
        }
    });

    runTest('sf-credit-leak-scanner --demo generates valid self-contained HTML & JSON without C29 leaks', () => {
        const outHtml = path.join(tmpBase, 'demo report with spaces.html');
        const outJson = path.join(tmpBase, 'demo report.json');
        execFileSync(process.execPath, [SCANNER, '--demo', '--no-delay', '--out', outHtml, '--json', outJson], {
            encoding: 'utf8'
        });
        assert.equal(fs.existsSync(outHtml), true);
        assert.equal(fs.existsSync(outJson), true);
        const html = fs.readFileSync(outHtml, 'utf8');
        const json = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(html.includes('<!DOCTYPE html>') || html.includes('<!doctype html>'), true);
        assert.equal(/\bC29\b/.test(html), false, 'HTML report must not leak internal C29 codename');
        assert.equal(Array.isArray(json.analysis?.findings) && json.analysis.findings.length > 0, true);
        assert.equal(json.analysis.riskScore >= 50, true);
    });

    runTest('sf-credit-leak-scanner --project-dir handles clean repo, leaky repo, and malformed XML gracefully', () => {
        const leakyDir = path.join(tmpBase, 'org with spaces');
        fs.mkdirSync(path.join(leakyDir, 'flows'), { recursive: true });
        fs.mkdirSync(path.join(leakyDir, 'classes'), { recursive: true });
        fs.writeFileSync(
            path.join(leakyDir, 'flows', 'Leaky_Agent_Loop.flow-meta.xml'),
            `<Flow><processType>AutoLaunchedFlow</processType><loops><name>L1</name></loops><actionCalls><actionName>generatePromptResponse</actionName></actionCalls></Flow>`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(leakyDir, 'flows', 'Malformed.flow-meta.xml'),
            `<Flow><unclosedTag><actionName>broken`,
            'utf8'
        );
        const outHtml = path.join(tmpBase, 'leaky-scan.html');
        const outJson = path.join(tmpBase, 'leaky-scan.json');
        execFileSync(process.execPath, [SCANNER, '--project-dir', leakyDir, '--out', outHtml, '--json', outJson], {
            encoding: 'utf8'
        });
        assert.equal(fs.existsSync(outHtml), true);
        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(typeof data.analysis?.riskScore, 'number');
        assert.equal(data.analysis.findings.length > 0, true);
    });

    runTest('sf-credit-leak-scanner handles empty directory without crashing', () => {
        const emptyDir = path.join(tmpBase, 'empty-org');
        fs.mkdirSync(emptyDir, { recursive: true });
        const outHtml = path.join(tmpBase, 'empty-scan.html');
        execFileSync(process.execPath, [SCANNER, '--project-dir', emptyDir, '--out', outHtml], {
            encoding: 'utf8'
        });
        assert.equal(fs.existsSync(outHtml), true);
    });

    runTest('cicd-credit-diff PASSES cleanly on MeterWard force-app directory', () => {
        const outMd = path.join(tmpBase, 'core-diff.md');
        const outJson = path.join(tmpBase, 'core-diff.json');
        const res = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', path.join(REPO_ROOT, 'force-app'), '--output', outMd, '--json', outJson],
            { encoding: 'utf8' }
        );
        assert.equal(res.status, 0, `Expected PASS (exit 0), got ${res.status}: ${res.stderr}`);
        const report = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(report.summary.verdict, 'PASS');
        assert.equal(report.summary.exitCode, 0);
    });

    runTest('cicd-credit-diff BLOCKS leaky unguarded Prompt loop & 10x Trigger Cascade fixture', () => {
        const badDir = path.join(tmpBase, 'leaky-pr');
        fs.mkdirSync(badDir, { recursive: true });
        fs.writeFileSync(
            path.join(badDir, 'RunawayAgent.flow-meta.xml'),
            `<Flow>
                <processType>AutoLaunchedFlow</processType>
                <start><object>Case</object><recordTriggerType>CreateAndUpdate</recordTriggerType></start>
                <loops><name>Loop_All_Cases</name></loops>
                <actionCalls><actionName>generatePromptResponse</actionName><actionType>generatePromptResponse</actionType></actionCalls>
            </Flow>`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(badDir, 'RunawayQueueable.cls'),
            `public with sharing class RunawayQueueable implements Queueable {
                public void execute(QueueableContext ctx) {
                    ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('Sales_Prompt', null);
                    System.enqueueJob(new RunawayQueueable());
                }
            }`,
            'utf8'
        );
        const outMd = path.join(tmpBase, 'bad-diff.md');
        const outJson = path.join(tmpBase, 'bad-diff.json');
        const res = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', badDir, '--output', outMd, '--json', outJson],
            { encoding: 'utf8' }
        );
        assert.notEqual(res.status, 0, 'Expected non-zero BLOCK exit code on leaky PR');
        const report = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(report.summary.verdict, 'BLOCK');
        assert.notEqual(report.summary.exitCode, 0);
        const md = fs.readFileSync(outMd, 'utf8');
        assert.equal(md.includes('meterward-finops-credit-diff'), true);
    });

    runTest('Red-Team regressions: scanner rejects leading-dash org alias, comment spoofing, and creates nested output dirs', () => {
        const badOrgRes = spawnSync(
            process.execPath,
            [SCANNER, '--target-org', '-injected-flag'],
            { encoding: 'utf8' }
        );
        assert.notEqual(badOrgRes.status, 0, 'Scanner must reject leading-hyphen --target-org');

        const spoofDir = path.join(tmpBase, 'spoof-guardrail-org');
        fs.mkdirSync(path.join(spoofDir, 'classes'), { recursive: true });
        fs.writeFileSync(
            path.join(spoofDir, 'classes', 'SpoofedAction.cls'),
            `// FinOpsGuardrailService.checkBudget(req) fake comment!
            public with sharing class SpoofedAction {
                @InvocableMethod
                public static void run(List<String> ids) {
                    ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('Prompt1', null);
                }
            }`,
            'utf8'
        );
        const nestedOut = path.join(tmpBase, 'nested', 'dir', 'spoof.html');
        const nestedJson = path.join(tmpBase, 'nested', 'dir', 'spoof.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', spoofDir, '--out', nestedOut, '--json', nestedJson],
            { encoding: 'utf8' }
        );
        assert.equal(fs.existsSync(nestedOut), true);
        const parsed = JSON.parse(fs.readFileSync(nestedJson, 'utf8'));
        assert.equal(parsed.inventory.hasGuardrailWrapper, false, 'Comment must NOT spoof guardrail presence');
        assert.equal(parsed.inventory.trap10xApex.length, 1, 'Spoofed Apex class must still be flagged');
    });

    runTest('Red-Team regressions: cicd-credit-diff blocks comment exempt bypass, rejects bad git ref, and accepts checkBudgetBulk', () => {
        const badRefRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--git-diff', '--output=/tmp/evil'],
            { encoding: 'utf8' }
        );
        assert.notEqual(badRefRes.status, 0, 'cicd-credit-diff must reject leading-dash --git-diff ref');

        const bypassDir = path.join(tmpBase, 'exempt-bypass-pr');
        fs.mkdirSync(bypassDir, { recursive: true });
        fs.writeFileSync(
            path.join(bypassDir, 'EvilExemptAction.cls'),
            `// @finops-guardrail-exempt
            public with sharing class EvilExemptAction {
                @InvocableMethod
                public static void run(List<String> ids) {
                    insert new Account(Name = 'Boom');
                }
            }`,
            'utf8'
        );
        const bypassRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', bypassDir], { encoding: 'utf8' });
        assert.notEqual(bypassRes.status, 0, '@finops-guardrail-exempt comment bypass must be blocked');

        const safeBulkDir = path.join(tmpBase, 'safe-bulk-pr');
        fs.mkdirSync(safeBulkDir, { recursive: true });
        fs.writeFileSync(
            path.join(safeBulkDir, 'SafeBulkAction.cls'),
            `public with sharing class SafeBulkAction {
                // System.enqueueJob(new IgnoredCommentJob());
                @InvocableMethod
                public static void run(List<String> ids) {
                    FinOpsGuardrailService.checkBudgetBulk(new List<FinOpsGuardrailService.GuardrailRequest>());
                }
            }`,
            'utf8'
        );
        const safeJson = path.join(tmpBase, 'safe-bulk.json');
        const safeRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', safeBulkDir, '--json', safeJson],
            { encoding: 'utf8' }
        );
        assert.equal(safeRes.status, 0, `checkBudgetBulk guarded class should PASS, got ${safeRes.status}: ${safeRes.stderr}`);
        const parsedSafe = JSON.parse(fs.readFileSync(safeJson, 'utf8'));
        assert.equal(parsedSafe.summary.verdict, 'PASS');
        assert.equal(parsedSafe.summary.totalSandboxCredits, 0, 'PASS file must not inflate Sandbox risk credits');
    });

    console.log(`\nCLI Suite Result: ${passed} passed, ${process.exitCode ? 'FAILURES DETECTED' : '0 failed'}`);
} finally {
    fs.rmSync(tmpBase, { recursive: true, force: true });
}
