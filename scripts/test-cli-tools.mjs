#!/usr/bin/env node
/**
 * Automated End-to-End Test Suite for MeterWard CLI Tools (v2.5.1):
 *  - scripts/sf-credit-leak-scanner.mjs (MW-01, MW-15, MW-17)
 *  - scripts/FinOpsLeakInspector.apex (MW-15, MW-17)
 *  - scripts/cicd-credit-diff.mjs (MW-16, MW-17)
 *  - scripts/static-security-audit.mjs (MW-21)
 * Zero external dependencies. Runs cleanly in os.tmpdir() and deletes all fixtures in finally.
 */

import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { runStaticSecurityAudit } from './static-security-audit.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const SCANNER = path.join(REPO_ROOT, 'scripts', 'sf-credit-leak-scanner.mjs');
const CREDIT_DIFF = path.join(REPO_ROOT, 'scripts', 'cicd-credit-diff.mjs');
const APEX_INSPECTOR = path.join(REPO_ROOT, 'scripts', 'FinOpsLeakInspector.apex');
const LICENSE_MIT_CLI = path.join(REPO_ROOT, 'LICENSE-MIT-CLI.txt');
const SHARED_DEMO_SNAPSHOT = path.join(REPO_ROOT, 'samples', 'shared-demo-snapshot.json');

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
    console.log('=== MeterWard CLI Automated Test Suite v2.5.1 ===');

    runTest('Zero-Egress Static Verification on both CLI tools (no http/https/net/tls/fetch)', () => {
        for (const toolPath of [SCANNER, CREDIT_DIFF]) {
            const src = fs.readFileSync(toolPath, 'utf8');
            const stripped = src
                .replace(/\/\*[\s\S]*?\*\//g, '')
                .replace(/\/\/[^\r\n]*/g, '');
            assert.equal(
                /\bfrom\s+['"](node:)?(http|https|http2|net|tls|dns|dgram)['"]/.test(stripped),
                false,
                `${path.basename(toolPath)} must not import network modules`
            );
            assert.equal(/\bfetch\s*\(/.test(stripped), false, `${path.basename(toolPath)} must not invoke fetch()`);
        }
    });

    runTest('MW-01/MW-24: sf-credit-leak-scanner --demo loads canonical shared-demo-snapshot.json identically', () => {
        assert.equal(fs.existsSync(SHARED_DEMO_SNAPSHOT), true, 'samples/shared-demo-snapshot.json must exist');
        const canonical = JSON.parse(fs.readFileSync(SHARED_DEMO_SNAPSHOT, 'utf8'));
        assert.equal(canonical.dataClassification, 'SYNTHETIC_DEMO_ILLUSTRATIVE');
        assert.equal(canonical.analysis.riskScore, 92);
        assert.equal(canonical.analysis.estimatedMonthlyLeakUsd, 8055);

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
        assert.equal(html.includes('SYNTHETIC_DEMO_ILLUSTRATIVE'), true, 'Demo HTML must disclose SYNTHETIC_DEMO_ILLUSTRATIVE');
        assert.equal(/\bC29\b/.test(html), false, 'HTML report must not leak internal C29 codename');
        assert.equal(json.version, '2.5.1');
        assert.equal(json.evidenceBasis, 'SYNTHETIC_DEMO_ILLUSTRATIVE');
        assert.equal(json.riskScore, 92);
        assert.equal(json.estimatedMonthlyLeakUsd, 8055);
        assert.equal(json.estimatedMonthlyCredits, 1611000);
        assert.equal(json.benchmarkPercentile, null);
        assert.equal(json.analysis.riskScore, canonical.analysis.riskScore);
        assert.equal(json.analysis.estimatedMonthlyLeakUsd, canonical.analysis.estimatedMonthlyLeakUsd);
        assert.equal(json.analysis.findings.length, canonical.analysis.findings.length);
    });

    runTest('MW-01 BLOCKER: empty directory returns NO_DATA / INSUFFICIENT_EVIDENCE with null scores and zero fabricated USD', () => {
        const emptyDir = path.join(tmpBase, 'empty-org');
        fs.mkdirSync(emptyDir, { recursive: true });
        const outHtml = path.join(tmpBase, 'empty-scan.html');
        const outJson = path.join(tmpBase, 'empty-scan.json');
        const stdout = execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', emptyDir, '--no-delay', '--out', outHtml, '--json', outJson],
            { encoding: 'utf8' }
        );
        assert.equal(fs.existsSync(outHtml), true);
        assert.equal(fs.existsSync(outJson), true);

        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        const html = fs.readFileSync(outHtml, 'utf8');

        assert.equal(data.status, 'NO_DATA');
        assert.equal(data.evidenceBasis, 'INSUFFICIENT_EVIDENCE');
        assert.equal(data.riskScore, null);
        assert.equal(data.estimatedMonthlyCredits, null);
        assert.equal(data.estimatedMonthlyLeakUsd, null);
        assert.equal(data.estimatedAnnualizedWasteUsd, null);
        assert.equal(data.runawayIncidentP95Usd, null);
        assert.equal(data.benchmarkPercentile, null);

        const fin003 = data.analysis.findings.find((f) => f.id === 'FIN-003');
        const fin005 = data.analysis.findings.find((f) => f.id === 'FIN-005');
        assert.ok(fin003, 'FIN-003 must be present as NOT_EVALUATED');
        assert.ok(fin005, 'FIN-005 must be present as NOT_EVALUATED');
        for (const f of data.analysis.findings) {
            assert.equal(f.status, 'NOT_EVALUATED', `${f.id} must be NOT_EVALUATED on empty dir`);
            assert.equal(f.severity, 'NOT_EVALUATED', `${f.id} severity must be NOT_EVALUATED`);
            assert.equal(f.estimatedMonthlyCredits, 0);
            assert.equal(f.estimatedMonthlyLeakUsd, null);
            assert.equal(f.p95SpikeUsd, null);
        }

        // Console, JSON, and HTML must clearly state NO DATA and never display fabricated numbers
        for (const surface of [stdout, html]) {
            assert.equal(
                surface.includes('NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found'),
                true,
                'Output must display NO DATA / INSUFFICIENT EVIDENCE banner'
            );
            assert.equal(/30\s*\/\s*100/.test(surface), false, 'Must NEVER display 30/100 on empty dir');
            assert.equal(surface.includes('1,175'), false, 'Must NEVER display USD 1,175 on empty dir');
            assert.equal(surface.includes('14,100'), false, 'Must NEVER display USD 14,100 on empty dir');
            assert.equal(surface.includes('5,800'), false, 'Must NEVER display USD 5,800 on empty dir');
        }
    });

    runTest('MW-01: directory with ONLY malformed XML returns UNREADABLE_METADATA and null risk/USD', () => {
        const brokenDir = path.join(tmpBase, 'all-malformed-org');
        fs.mkdirSync(path.join(brokenDir, 'flows'), { recursive: true });
        fs.writeFileSync(path.join(brokenDir, 'flows', 'Broken1.flow-meta.xml'), '<Flow><unclosed><actionName>oops', 'utf8');
        fs.writeFileSync(path.join(brokenDir, 'flows', 'Broken2.dataStream-meta.xml'), '{ "not": "xml" }', 'utf8');
        const outHtml = path.join(tmpBase, 'broken.html');
        const outJson = path.join(tmpBase, 'broken.json');
        execFileSync(process.execPath, [SCANNER, '--project-dir', brokenDir, '--out', outHtml, '--json', outJson], {
            encoding: 'utf8'
        });
        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(data.status, 'UNREADABLE_METADATA');
        assert.equal(data.evidenceBasis, 'INSUFFICIENT_EVIDENCE');
        assert.equal(data.riskScore, null);
        assert.equal(data.estimatedMonthlyLeakUsd, null);
        assert.equal(data.inventory.parseableSfFiles, 0);
        assert.equal(data.inventory.malformedXmlFiles.length, 2);
    });

    runTest('MW-01: scanning package source tree (force-app/) does NOT invent USD 27,000/yr waste', () => {
        const outHtml = path.join(tmpBase, 'force-app-scan.html');
        const outJson = path.join(tmpBase, 'force-app-scan.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', path.join(REPO_ROOT, 'force-app'), '--out', outHtml, '--json', outJson],
            { encoding: 'utf8' }
        );
        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(data.status, 'NO_CUSTOMER_WORKLOADS_IN_SCOPE');
        assert.equal(data.riskScore, 0);
        assert.equal(data.estimatedMonthlyLeakUsd, 0);
        assert.equal(data.estimatedAnnualizedWasteUsd, 0);
        assert.equal(data.benchmarkPercentile, null);

        const fin003 = data.analysis.findings.find((f) => f.id === 'FIN-003');
        const fin005 = data.analysis.findings.find((f) => f.id === 'FIN-005');
        assert.equal(fin003.status, 'CONTROL_ABSENT_IN_REPO_SCOPE');
        assert.equal(fin003.severity, 'INFO');
        assert.equal(fin003.estimatedMonthlyLeakUsd, null);
        assert.equal(fin005.status, 'CONTROL_ABSENT_IN_REPO_SCOPE');
        assert.equal(fin005.severity, 'INFO');
        assert.equal(fin005.estimatedMonthlyLeakUsd, null);
        assert.equal(data.inventory.resourceCoverage.exemptFramework > 0, true);
        assert.equal(data.inventory.resourceCoverage.testClasses > 0, true);
    });

    runTest('sf-credit-leak-scanner --project-dir handles leaky repo + partial malformed XML with honest estimates', () => {
        const leakyDir = path.join(tmpBase, 'org with spaces');
        fs.mkdirSync(path.join(leakyDir, 'flows'), { recursive: true });
        fs.mkdirSync(path.join(leakyDir, 'classes'), { recursive: true });
        fs.writeFileSync(
            path.join(leakyDir, 'flows', 'Leaky_Agent_Loop.flow-meta.xml'),
            `<Flow><processType>AutoLaunchedFlow</processType><loops><name>L1</name></loops><actionCalls><actionName>generatePromptResponse</actionName></actionCalls></Flow>`,
            'utf8'
        );
        fs.writeFileSync(path.join(leakyDir, 'flows', 'Malformed.flow-meta.xml'), `<Flow><unclosedTag><actionName>broken`, 'utf8');
        const outHtml = path.join(tmpBase, 'leaky-scan.html');
        const outJson = path.join(tmpBase, 'leaky-scan.json');
        execFileSync(process.execPath, [SCANNER, '--project-dir', leakyDir, '--out', outHtml, '--json', outJson], {
            encoding: 'utf8'
        });
        assert.equal(fs.existsSync(outHtml), true);
        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(typeof data.analysis?.riskScore, 'number');
        assert.equal(data.analysis.riskScore > 0, true);
        assert.equal(data.inventory.malformedXmlFiles.length, 1);
        assert.equal(data.analysis.estimateDisclaimer.includes('ILLUSTRATIVE_LIST_PRICE_ESTIMATE'), true);
        const fin002 = data.analysis.findings.find((f) => f.id === 'FIN-002');
        assert.equal(fin002.severity, 'P0 CRITICAL');
        assert.equal(fin002.consumptionProven, false);
    });

    runTest('MW-15: Per-resource coverage reports 1 protected / 1 unprotected (no global class-name exemption) + MIT license', () => {
        const splitDir = path.join(tmpBase, 'per-agent-split');
        fs.mkdirSync(path.join(splitDir, 'classes'), { recursive: true });
        fs.mkdirSync(path.join(splitDir, 'bots'), { recursive: true });
        // Guardrail service exists in repo — must NOT automatically mark UnprotectedBot as protected!
        fs.writeFileSync(
            path.join(splitDir, 'classes', 'FinOpsGuardrailService.cls'),
            `public with sharing class FinOpsGuardrailService { public static void checkBudget() {} }`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(splitDir, 'bots', 'ProtectedBot.botVersion-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?><BotVersion><status>Active</status><masterLabel>Protected_Bot</masterLabel><actionName>FinOpsGuardrailService</actionName></BotVersion>`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(splitDir, 'bots', 'UnprotectedBot.botVersion-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?><BotVersion><status>Active</status><masterLabel>Unprotected_Bot</masterLabel><actionName>DoUncheckedWork</actionName></BotVersion>`,
            'utf8'
        );
        const outHtml = path.join(tmpBase, 'split.html');
        const outJson = path.join(tmpBase, 'split.json');
        execFileSync(process.execPath, [SCANNER, '--project-dir', splitDir, '--out', outHtml, '--json', outJson], {
            encoding: 'utf8'
        });
        const data = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(data.inventory.protectedBots.length, 1, 'Exactly 1 bot must be PROTECTED');
        assert.equal(data.inventory.unwrappedBots.length, 1, 'Exactly 1 bot must be UNPROTECTED');
        assert.equal(data.inventory.protectedBots[0].coverageStatus, 'PROTECTED');
        assert.equal(data.inventory.unwrappedBots[0].coverageStatus, 'UNPROTECTED');
        const fin001 = data.analysis.findings.find((f) => f.id === 'FIN-001');
        assert.equal(fin001.title.includes('1 protected / 0 partial / 1 unprotected'), true);

        // MW-15 REV-0002 regression: a bot with BOTH FinOpsGuardrailService AND unchecked DoUncheckedWork
        // MUST be classified PARTIAL_COVERAGE (NEVER PROTECTED with USD 0!)
        const partialDir = path.join(tmpBase, 'per-agent-partial');
        fs.mkdirSync(path.join(partialDir, 'bots'), { recursive: true });
        fs.writeFileSync(
            path.join(partialDir, 'bots', 'MixedBot.botVersion-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?><BotVersion><status>Active</status><masterLabel>Mixed_Bot</masterLabel><actionName>FinOpsGuardrailService</actionName><actionName>DoUncheckedWork</actionName></BotVersion>`,
            'utf8'
        );
        const partialJson = path.join(tmpBase, 'partial.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', partialDir, '--out', path.join(tmpBase, 'partial.html'), '--json', partialJson],
            { encoding: 'utf8' }
        );
        const pData = JSON.parse(fs.readFileSync(partialJson, 'utf8'));
        assert.equal(pData.inventory.protectedBots.length, 0, 'Bot with DoUncheckedWork must NOT be marked PROTECTED');
        assert.equal(pData.inventory.partialBots.length, 1, 'Bot with guardrail + DoUncheckedWork must be PARTIAL_COVERAGE');
        assert.equal(pData.inventory.partialBots[0].coverageStatus, 'PARTIAL_COVERAGE');
        assert.equal(pData.inventory.partialBots[0].uncheckedActions.includes('DoUncheckedWork'), true);
        const pFin001 = pData.analysis.findings.find((f) => f.id === 'FIN-001');
        assert.equal(pFin001.status, 'PARTIAL_COVERAGE');
        assert.equal(pFin001.estimatedMonthlyLeakUsd > 0, true, 'Partial coverage must NOT report USD 0 exposure');

        // MW-01 REV-0002 regression: strict XML 1.0 syntax checks
        // 1. Unescaped '&' ("Case & Summarizer") -> UNREADABLE_METADATA (null risk/USD)
        const ampDir = path.join(tmpBase, 'xml-unescaped-amp');
        fs.mkdirSync(path.join(ampDir, 'flows'), { recursive: true });
        const origSample = fs.readFileSync(path.join(REPO_ROOT, 'samples', 'bad-runaway-flow.flow-meta.xml'), 'utf8');
        fs.writeFileSync(
            path.join(ampDir, 'flows', 'BadAmp.flow-meta.xml'),
            origSample.replace('Case Summarizer', 'Case & Summarizer'),
            'utf8'
        );
        const ampJson = path.join(tmpBase, 'amp.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', ampDir, '--out', path.join(tmpBase, 'amp.html'), '--json', ampJson],
            { encoding: 'utf8' }
        );
        const ampData = JSON.parse(fs.readFileSync(ampJson, 'utf8'));
        assert.equal(ampData.status, 'UNREADABLE_METADATA', 'Unescaped & must fail XML syntax validation');
        assert.equal(ampData.riskScore, null);
        assert.equal(ampData.estimatedMonthlyLeakUsd, null);

        // 2. Unquoted attribute -> UNREADABLE_METADATA (null risk/USD)
        const unqDir = path.join(tmpBase, 'xml-unquoted-attr');
        fs.mkdirSync(path.join(unqDir, 'flows'), { recursive: true });
        fs.writeFileSync(
            path.join(unqDir, 'flows', 'Unquoted.flow-meta.xml'),
            `<Flow attr=unquoted><processType>AutoLaunchedFlow</processType></Flow>`,
            'utf8'
        );
        const unqJson = path.join(tmpBase, 'unq.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', unqDir, '--out', path.join(tmpBase, 'unq.html'), '--json', unqJson],
            { encoding: 'utf8' }
        );
        const unqData = JSON.parse(fs.readFileSync(unqJson, 'utf8'));
        assert.equal(unqData.status, 'UNREADABLE_METADATA', 'Unquoted XML attribute must fail syntax validation');
        assert.equal(unqData.riskScore, null);

        // 3. Valid self-closing tag <dummy attr="a"/> before <start> -> MUST parse cleanly!
        const dummyDir = path.join(tmpBase, 'xml-valid-dummy');
        fs.mkdirSync(path.join(dummyDir, 'flows'), { recursive: true });
        fs.writeFileSync(
            path.join(dummyDir, 'flows', 'ValidDummy.flow-meta.xml'),
            origSample.replace('<start>', '<dummy attr="a"/><start>'),
            'utf8'
        );
        const dummyJson = path.join(tmpBase, 'dummy.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', dummyDir, '--out', path.join(tmpBase, 'dummy.html'), '--json', dummyJson],
            { encoding: 'utf8' }
        );
        const dummyData = JSON.parse(fs.readFileSync(dummyJson, 'utf8'));
        assert.equal(dummyData.inventory.malformedXmlFiles.length, 0, 'Valid <dummy attr="a"/> MUST NOT be rejected as malformed');
        assert.equal(dummyData.inventory.parseableSfFiles, 1);
        assert.equal(dummyData.status, 'COMPLETED');

        // MW-01 REV-0003 regression: reject illegal XML 1.0 numeric char refs (&#0;, &#x1;) and raw controls,
        // while accepting legal XML 1.0 numeric char refs (&#x26;, &#65;)!
        for (const [tag, replacement] of [
            ['null-dec', '&#0;'],
            ['ctrl-hex', '&#x1;'],
            ['raw-ctrl', '\x01']
        ]) {
            const badRefDir = path.join(tmpBase, `xml-bad-ref-${tag}`);
            fs.mkdirSync(path.join(badRefDir, 'flows'), { recursive: true });
            fs.writeFileSync(
                path.join(badRefDir, 'flows', `Bad_${tag}.flow-meta.xml`),
                origSample.replace('Case Summarizer', replacement),
                'utf8'
            );
            const badJson = path.join(tmpBase, `bad-ref-${tag}.json`);
            const badHtml = path.join(tmpBase, `bad-ref-${tag}.html`);
            const badOut = execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', badRefDir, '--no-delay', '--out', badHtml, '--json', badJson],
                { encoding: 'utf8' }
            );
            const badData = JSON.parse(fs.readFileSync(badJson, 'utf8'));
            assert.equal(badData.status, 'UNREADABLE_METADATA', `${tag} must fail XML 1.0 char validation`);
            assert.equal(badData.riskScore, null, `${tag} must return null riskScore`);
            assert.equal(badData.estimatedMonthlyLeakUsd, null, `${tag} must return null USD`);
            assert.equal(badOut.includes('NO DATA / INSUFFICIENT EVIDENCE'), true, `${tag} console must show NO DATA`);
            assert.equal(
                fs.readFileSync(badHtml, 'utf8').includes('NO DATA / INSUFFICIENT EVIDENCE'),
                true,
                `${tag} HTML must show NO DATA`
            );
        }

        const validRefDir = path.join(tmpBase, 'xml-valid-charref');
        fs.mkdirSync(path.join(validRefDir, 'flows'), { recursive: true });
        fs.writeFileSync(
            path.join(validRefDir, 'flows', 'ValidCharRef.flow-meta.xml'),
            origSample.replace('Case Summarizer', 'Case &#x26; &#65; Summarizer'),
            'utf8'
        );
        const validRefJson = path.join(tmpBase, 'valid-charref.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', validRefDir, '--no-delay', '--out', path.join(tmpBase, 'valid-charref.html'), '--json', validRefJson],
            { encoding: 'utf8' }
        );
        const validRefData = JSON.parse(fs.readFileSync(validRefJson, 'utf8'));
        assert.equal(validRefData.status, 'COMPLETED', 'Valid XML 1.0 char refs (&#x26;, &#65;) must parse cleanly');
        assert.equal(validRefData.riskScore, 13);
        assert.equal(validRefData.estimatedMonthlyLeakUsd, 725);

        // MW-01 REV-0004 regression: strict XML 1.0 XMLDecl validation (rejects unquoted version=1.0,
        // uppercase <?XML, leading whitespace before <?xml, unknown attr, missing version) while valid copy passes!
        for (const [tag, mutatedXml] of [
            ['unquoted-version', origSample.replace('version="1.0"', 'version=1.0')],
            ['uppercase-xml', origSample.replace('<?xml', '<?XML')],
            ['leading-space-decl', ' ' + origSample],
            ['unknown-decl-attr', origSample.replace('encoding="UTF-8"?>', 'encoding="UTF-8" foo="bar"?>')],
            ['missing-version', origSample.replace('version="1.0" ', '')]
        ]) {
            const badDeclDir = path.join(tmpBase, `xml-bad-decl-${tag}`);
            fs.mkdirSync(path.join(badDeclDir, 'flows'), { recursive: true });
            fs.writeFileSync(path.join(badDeclDir, 'flows', `BadDecl_${tag}.flow-meta.xml`), mutatedXml, 'utf8');
            const bdJson = path.join(tmpBase, `bad-decl-${tag}.json`);
            const bdHtml = path.join(tmpBase, `bad-decl-${tag}.html`);
            const bdOut = execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', badDeclDir, '--no-delay', '--out', bdHtml, '--json', bdJson],
                { encoding: 'utf8' }
            );
            const bdData = JSON.parse(fs.readFileSync(bdJson, 'utf8'));
            assert.equal(bdData.status, 'UNREADABLE_METADATA', `${tag} must fail XMLDecl validation`);
            assert.equal(bdData.riskScore, null, `${tag} must return null riskScore`);
            assert.equal(bdData.estimatedMonthlyLeakUsd, null, `${tag} must return null USD`);
            assert.equal(bdOut.includes('NO DATA / INSUFFICIENT EVIDENCE'), true, `${tag} console must show NO DATA`);
            assert.equal(
                fs.readFileSync(bdHtml, 'utf8').includes('NO DATA / INSUFFICIENT EVIDENCE'),
                true,
                `${tag} HTML must show NO DATA`
            );
        }

        // Verify LICENSE-MIT-CLI.txt covers ONLY the 3 CLI utilities and excludes force-app/
        assert.equal(fs.existsSync(LICENSE_MIT_CLI), true, 'LICENSE-MIT-CLI.txt must exist');
        const licText = fs.readFileSync(LICENSE_MIT_CLI, 'utf8');
        assert.equal(licText.includes('scripts/sf-credit-leak-scanner.mjs'), true);
        assert.equal(licText.includes('scripts/FinOpsLeakInspector.apex'), true);
        assert.equal(licText.includes('scripts/cicd-credit-diff.mjs'), true);
        assert.equal(licText.includes('force-app/'), true);
        assert.equal(/PROPRIETARY/i.test(licText), true);

        // Verify FinOpsLeakInspector.apex v2.5.1 uses per-resource inspection (no global guards == 0 bypass)
        const apexSrc = fs.readFileSync(APEX_INSPECTOR, 'utf8');
        assert.equal(apexSrc.includes('v2.5.1'), true);
        assert.equal(apexSrc.includes('LICENSE-MIT-CLI.txt'), true);
        assert.equal(apexSrc.includes('guards == 0'), false, 'FinOpsLeakInspector must not use global guards == 0 bypass');
    });

    runTest('MW-16: cicd-credit-diff PASSES on force-app and honestly distinguishes TEST_CLASS vs EXEMPT_FRAMEWORK', () => {
        const outMd = path.join(tmpBase, 'core-diff.md');
        const outJson = path.join(tmpBase, 'core-diff.json');
        const res = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', path.join(REPO_ROOT, 'force-app'), '--output', outMd, '--json', outJson],
            { encoding: 'utf8' }
        );
        assert.equal(res.status, 0, `Expected PASS (exit 0), got ${res.status}: ${res.stderr}`);
        const report = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(report.version, '2.5.1');
        assert.equal(report.summary.verdict, 'PASS');
        assert.equal(report.summary.exitCode, 0);
        assert.equal(report.summary.volumeBasis, 'ILLUSTRATIVE_DEFAULT_25000');
        assert.equal(report.summary.rateCardStatus, 'ILLUSTRATIVE_LIST_PRICING_UNVERIFIED');

        const testClasses = report.results.filter((r) => r.status === 'TEST_CLASS');
        const frameworkClasses = report.results.filter((r) => r.guardrailStatus === 'EXEMPT_FRAMEWORK');
        assert.equal(testClasses.length > 0, true, 'Must classify @IsTest classes as TEST_CLASS');
        for (const tc of testClasses) {
            assert.equal(tc.guardrailStatus, 'NOT_APPLICABLE', '@IsTest class must NEVER be labeled PROTECTED');
            assert.equal(tc.guardrailProtected, false);
        }
        assert.equal(frameworkClasses.length > 0, true, 'Must classify MeterWard framework files as EXEMPT_FRAMEWORK');
    });

    runTest('MW-16: cicd-credit-diff defaults to advisory (exit 0) and exits 1 ONLY under explicit --mode enforce', () => {
        const advJson = path.join(tmpBase, 'samples-default-advisory.json');
        const advRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', path.join(REPO_ROOT, 'samples'), '--json', advJson],
            { encoding: 'utf8' }
        );
        assert.equal(advRes.status, 0, 'Default mode (advisory) MUST exit 0 even when findings are BLOCK');
        const advReport = JSON.parse(fs.readFileSync(advJson, 'utf8'));
        assert.equal(advReport.summary.verdict, 'BLOCK');
        assert.equal(advReport.summary.mode, 'advisory');
        assert.equal(advReport.summary.advisoryMode, true);
        assert.equal(advReport.summary.exitCode, 0);

        const outMd = path.join(tmpBase, 'samples-enforce.md');
        const outJson = path.join(tmpBase, 'samples-enforce.json');
        const res = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', path.join(REPO_ROOT, 'samples'), '--mode', 'enforce', '--output', outMd, '--json', outJson],
            { encoding: 'utf8' }
        );
        assert.equal(res.status, 1, 'Explicit --mode enforce on risky samples/ MUST exit 1');
        const report = JSON.parse(fs.readFileSync(outJson, 'utf8'));
        assert.equal(report.summary.verdict, 'BLOCK');
        assert.equal(report.summary.mode, 'enforce');
        assert.equal(report.summary.exitCode, 1);
    });

    runTest('MW-16: True Before-vs-After Diff (--before-dir/--after-dir) covers zero, positive, negative, delete, rename & unknown volume', () => {
        const riskyFlow = `<?xml version="1.0" encoding="UTF-8"?>
<Flow xmlns="http://soap.sforce.com/2006/04/metadata">
  <processType>AutoLaunchedFlow</processType>
  <start><object>Case</object><triggerType>RecordAfterSave</triggerType></start>
  <loops><name>L1</name><nextValueConnector><targetReference>P1</targetReference></nextValueConnector></loops>
  <actionCalls><name>P1</name><actionName>CaseSummary</actionName><actionType>generatePromptResponse</actionType></actionCalls>
</Flow>`;
        const fixedFlow = `<?xml version="1.0" encoding="UTF-8"?>
<Flow xmlns="http://soap.sforce.com/2006/04/metadata">
  <processType>AutoLaunchedFlow</processType>
  <actionCalls><name>Guard1</name><actionName>FinOpsGuardrailService</actionName><actionType>apex</actionType></actionCalls>
</Flow>`;

        // (a) Zero delta (unchanged risky file)
        const zBefore = path.join(tmpBase, 'diff-zero-before');
        const zAfter = path.join(tmpBase, 'diff-zero-after');
        fs.mkdirSync(zBefore, { recursive: true });
        fs.mkdirSync(zAfter, { recursive: true });
        fs.writeFileSync(path.join(zBefore, 'Existing.flow-meta.xml'), riskyFlow, 'utf8');
        fs.writeFileSync(path.join(zAfter, 'Existing.flow-meta.xml'), riskyFlow, 'utf8');
        const zJson = path.join(tmpBase, 'diff-zero.json');
        const zRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', zBefore, '--after-dir', zAfter, '--json', zJson],
            { encoding: 'utf8' }
        );
        assert.equal(zRes.status, 0, 'Unchanged diff must exit 0');
        const zRep = JSON.parse(fs.readFileSync(zJson, 'utf8'));
        assert.equal(zRep.summary.netMonthlyDeltaCredits, 0);
        assert.equal(zRep.summary.netMonthlyDeltaUsd, 0);
        assert.equal(zRep.summary.verdict, 'PASS');

        // (b) Positive delta (new leak added) — advisory default exits 0; explicit enforce exits 1
        const pBefore = path.join(tmpBase, 'diff-pos-before');
        const pAfter = path.join(tmpBase, 'diff-pos-after');
        fs.mkdirSync(pBefore, { recursive: true });
        fs.mkdirSync(pAfter, { recursive: true });
        fs.writeFileSync(path.join(pAfter, 'NewLeak.flow-meta.xml'), riskyFlow, 'utf8');
        const pJson = path.join(tmpBase, 'diff-pos.json');
        const pRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', pBefore, '--after-dir', pAfter, '--mode', 'enforce', '--json', pJson],
            { encoding: 'utf8' }
        );
        assert.equal(pRes.status, 1, 'Adding new leak under --mode enforce must BLOCK (exit 1)');
        const pRep = JSON.parse(fs.readFileSync(pJson, 'utf8'));
        assert.equal(pRep.summary.netMonthlyDeltaCredits > 0, true);
        assert.equal(pRep.summary.netMonthlyDeltaUsd > 0, true);

        // (c) Negative delta (fixed leak)
        const nBefore = path.join(tmpBase, 'diff-neg-fix-before');
        const nAfter = path.join(tmpBase, 'diff-neg-fix-after');
        fs.mkdirSync(nBefore, { recursive: true });
        fs.mkdirSync(nAfter, { recursive: true });
        fs.writeFileSync(path.join(nBefore, 'FixMe.flow-meta.xml'), riskyFlow, 'utf8');
        fs.writeFileSync(path.join(nAfter, 'FixMe.flow-meta.xml'), fixedFlow, 'utf8');
        const nJson = path.join(tmpBase, 'diff-neg-fix.json');
        const nRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', nBefore, '--after-dir', nAfter, '--json', nJson],
            { encoding: 'utf8' }
        );
        assert.equal(nRes.status, 0, 'Fixing a leak must PASS (exit 0)');
        const nRep = JSON.parse(fs.readFileSync(nJson, 'utf8'));
        assert.equal(nRep.summary.netMonthlyDeltaCredits < 0, true, 'Fixed leak must produce NEGATIVE credit delta');
        assert.equal(nRep.summary.netMonthlyDeltaUsd < 0, true, 'Fixed leak must produce NEGATIVE USD delta');
        assert.equal(nRep.summary.resolvedFindingsCount > 0, true);

        // (d) Negative delta via DELETION + Zero delta via RENAME
        const drBefore = path.join(tmpBase, 'diff-dr-before');
        const drAfter = path.join(tmpBase, 'diff-dr-after');
        fs.mkdirSync(drBefore, { recursive: true });
        fs.mkdirSync(drAfter, { recursive: true });
        fs.writeFileSync(path.join(drBefore, 'DeletedLeak.flow-meta.xml'), riskyFlow, 'utf8');
        fs.writeFileSync(path.join(drBefore, 'OldName.flow-meta.xml'), riskyFlow, 'utf8');
        fs.writeFileSync(path.join(drAfter, 'NewName.flow-meta.xml'), riskyFlow, 'utf8');
        const drJson = path.join(tmpBase, 'diff-dr.json');
        const drRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', drBefore, '--after-dir', drAfter, '--json', drJson],
            { encoding: 'utf8' }
        );
        assert.equal(drRes.status, 0, 'Deleting risky flow + pure rename must PASS (exit 0)');
        const drRep = JSON.parse(fs.readFileSync(drJson, 'utf8'));
        const deletedEntry = drRep.results.find((r) => r.changeType === 'DELETED');
        const renamedEntry = drRep.results.find((r) => r.changeType === 'RENAMED');
        assert.ok(deletedEntry, 'Must detect DELETED flow');
        assert.ok(renamedEntry, 'Must detect RENAMED flow');
        assert.equal(deletedEntry.netMonthlyDeltaCredits < 0, true, 'Deleted risky flow must have NEGATIVE net delta');
        assert.equal(renamedEntry.netMonthlyDeltaCredits, 0, 'Pure rename must have 0 net delta');
        assert.equal(drRep.summary.netMonthlyDeltaCredits < 0, true);

        // (e) --monthly-volume unknown outputs monthlyDeltaUsd: null + per-1k-invocation risk
        const uJson = path.join(tmpBase, 'diff-unknown-vol.json');
        const uRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--dir', pAfter, '--monthly-volume', 'unknown', '--mode', 'enforce', '--json', uJson],
            { encoding: 'utf8' }
        );
        assert.equal(uRes.status, 1, 'BLOCK rule must still fire under --mode enforce with unknown volume');
        const uRep = JSON.parse(fs.readFileSync(uJson, 'utf8'));
        assert.equal(uRep.summary.volumeBasis, 'UNKNOWN_VOLUME');
        assert.equal(uRep.summary.monthlyVolume, null);
        assert.equal(uRep.summary.netMonthlyDeltaUsd, null);
        assert.equal(uRep.results[0].monthlyDeltaUsd, null);
        assert.equal(uRep.results[0].per1kInvocationsNetDeltaCredits > 0, true);
        assert.equal(uRep.results[0].per1kInvocationsNetDeltaUsd > 0, true);
    });

    runTest('MW-16: Real --git-diff <baseRef> compares git show <baseRef>:<path> vs working tree incl. D and R', () => {
        const gitRepo = path.join(tmpBase, 'ephemeral-git-repo');
        fs.mkdirSync(gitRepo, { recursive: true });
        execFileSync('git', ['init'], { cwd: gitRepo, stdio: 'ignore' });
        execFileSync('git', ['config', 'user.email', 'test@example.com'], { cwd: gitRepo, stdio: 'ignore' });
        execFileSync('git', ['config', 'user.name', 'Test'], { cwd: gitRepo, stdio: 'ignore' });

        const riskyCls = `public with sharing class RiskyA {
            @InvocableMethod
            public static void run(List<String> ids) {
                insert new Account(Name = 'Boom');
            }
        }`;
        const renameCls = `public with sharing class RenameMe {
            @InvocableMethod
            public static void run(List<String> ids) {
                insert new Account(Name = 'Renamed');
            }
        }`;
        fs.writeFileSync(path.join(gitRepo, 'RiskyA.cls'), riskyCls, 'utf8');
        fs.writeFileSync(path.join(gitRepo, 'RenameMe.cls'), renameCls, 'utf8');
        execFileSync('git', ['add', '.'], { cwd: gitRepo, stdio: 'ignore' });
        execFileSync('git', ['commit', '-m', 'base'], { cwd: gitRepo, stdio: 'ignore' });

        // Delete RiskyA.cls and rename RenameMe.cls -> RenamedKeep.cls (identical content)
        fs.unlinkSync(path.join(gitRepo, 'RiskyA.cls'));
        fs.renameSync(path.join(gitRepo, 'RenameMe.cls'), path.join(gitRepo, 'RenamedKeep.cls'));
        execFileSync('git', ['add', '-A'], { cwd: gitRepo, stdio: 'ignore' });

        const gitJson = path.join(tmpBase, 'git-diff-out.json');
        const res = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--git-diff', 'HEAD', '--json', gitJson],
            { cwd: gitRepo, encoding: 'utf8' }
        );
        assert.equal(res.status, 0, `Deleting risky class + pure rename via --git-diff must exit 0, got ${res.status}: ${res.stderr}`);
        const rep = JSON.parse(fs.readFileSync(gitJson, 'utf8'));
        assert.equal(rep.summary.diffMode, 'GIT_DIFF');
        assert.equal(rep.summary.netMonthlyDeltaCredits < 0, true, 'Git deletion must produce negative credit delta');
        const del = rep.results.find((r) => r.changeType === 'DELETED');
        const ren = rep.results.find((r) => r.changeType === 'RENAMED');
        assert.ok(del, 'git diff must capture DELETED file');
        assert.ok(ren, 'git diff -M must capture RENAMED file');
        assert.equal(ren.netMonthlyDeltaCredits, 0, 'Git pure rename must have 0 net delta');
    });

    runTest('MW-17: Strict --rate-card validation (calendar, vigencia, price coherence) & Consumption Valuation vs Marginal Cash on both CLIs', () => {
        const emptyRcPath = path.join(tmpBase, 'empty-rate-card.json');
        fs.writeFileSync(emptyRcPath, JSON.stringify({}), 'utf8');

        const activeEffDate = new Date(Date.now() - 30 * 86400 * 1000).toISOString().slice(0, 10);
        const activeExpDate = new Date(Date.now() + 365 * 86400 * 1000).toISOString().slice(0, 10);
        const baseValidCard = {
            usdPerCredit: 0.002,
            packSizeCredits: 100000,
            packPriceUsd: 200,
            effectiveDate: activeEffDate,
            expiresAt: activeExpDate,
            standardActionCredits: 20,
            voiceActionCredits: 30,
            sandboxActionCredits: 16,
            registeredExternalSimpleActionCredits: 2,
            data360TierModel: 'TIERED_CONTRACT_BAND_A',
            commitmentBasis: 'MARGINAL_OVERAGE'
        };

        const rcPath = path.join(tmpBase, 'custom-rate-card.json');
        fs.writeFileSync(rcPath, JSON.stringify(baseValidCard), 'utf8');

        const invalidDateRcPath = path.join(tmpBase, 'invalid-date-rc.json');
        fs.writeFileSync(invalidDateRcPath, JSON.stringify({ ...baseValidCard, effectiveDate: '2026-02-30' }), 'utf8');

        const expiredRcPath = path.join(tmpBase, 'expired-rc.json');
        fs.writeFileSync(
            expiredRcPath,
            JSON.stringify({ ...baseValidCard, effectiveDate: '2024-01-01', expiresAt: '2024-12-31' }),
            'utf8'
        );

        const futureRcPath = path.join(tmpBase, 'future-rc.json');
        fs.writeFileSync(
            futureRcPath,
            JSON.stringify({ ...baseValidCard, effectiveDate: '2099-01-01', expiresAt: '2099-12-31' }),
            'utf8'
        );

        const mismatchRcPath = path.join(tmpBase, 'price-mismatch-rc.json');
        fs.writeFileSync(
            mismatchRcPath,
            JSON.stringify({ ...baseValidCard, usdPerCredit: 0.005, packPriceUsd: 100, packSizeCredits: 100000 }),
            'utf8'
        );

        const prepaidRcPath = path.join(tmpBase, 'prepaid-unused-rc.json');
        fs.writeFileSync(
            prepaidRcPath,
            JSON.stringify({ ...baseValidCard, usdPerCredit: 0.005, packPriceUsd: 500, commitmentBasis: 'PREPAID_UNUSED' }),
            'utf8'
        );

        const fixtureDir = path.join(tmpBase, 'mw17-fixture');
        fs.mkdirSync(fixtureDir, { recursive: true });
        fs.writeFileSync(
            path.join(fixtureDir, 'FanoutFlow.flow-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?><Flow><processType>AutoLaunchedFlow</processType><start><object>Case</object><triggerType>RecordAfterSave</triggerType></start><actionCalls><name>A1</name><actionName>PromptX</actionName><actionType>generatePromptResponse</actionType></actionCalls></Flow>`,
            'utf8'
        );

        // MW-17 REV-0002/0003: empty {}, impossible date 2026-02-30, expired, future, and contradictory prices MUST NEVER verify!
        for (const [label, cardFile, expectedStatus] of [
            ['empty', emptyRcPath, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK'],
            ['bad-date', invalidDateRcPath, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK'],
            ['price-mismatch', mismatchRcPath, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK'],
            ['expired', expiredRcPath, 'EXPIRED_RATE_CARD_ILLUSTRATIVE_FALLBACK'],
            ['future', futureRcPath, 'FUTURE_RATE_CARD_NOT_YET_EFFECTIVE']
        ]) {
            const dJson = path.join(tmpBase, `mw17-diff-${label}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', fixtureDir, '--rate-card', cardFile, '--json', dJson], {
                encoding: 'utf8'
            });
            const dRep = JSON.parse(fs.readFileSync(dJson, 'utf8'));
            assert.equal(dRep.summary.rateCardStatus, expectedStatus, `cicd-credit-diff (${label}) status mismatch`);
            assert.equal(dRep.summary.rateCardMissingFields.length >= 1, true, `cicd-credit-diff (${label}) must list reason`);

            const sJson = path.join(tmpBase, `mw17-scan-${label}.json`);
            execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', fixtureDir, '--rate-card', cardFile, '--out', path.join(tmpBase, `mw17-${label}.html`), '--json', sJson],
                { encoding: 'utf8' }
            );
            const sRep = JSON.parse(fs.readFileSync(sJson, 'utf8'));
            assert.equal(sRep.rateCardStatus, expectedStatus, `scanner (${label}) status mismatch`);
            assert.equal(sRep.rateCard.missingFields.length >= 1, true, `scanner (${label}) must list reason`);
        }

        // cicd-credit-diff default vs custom valid MARGINAL_OVERAGE vs PREPAID_UNUSED
        const defDiffJson = path.join(tmpBase, 'mw17-diff-default.json');
        const custDiffJson = path.join(tmpBase, 'mw17-diff-custom.json');
        const prepaidDiffJson = path.join(tmpBase, 'mw17-diff-prepaid.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', fixtureDir, '--json', defDiffJson], { encoding: 'utf8' });
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', fixtureDir, '--rate-card', rcPath, '--json', custDiffJson], {
            encoding: 'utf8'
        });
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', fixtureDir, '--rate-card', prepaidRcPath, '--json', prepaidDiffJson], {
            encoding: 'utf8'
        });

        const defRep = JSON.parse(fs.readFileSync(defDiffJson, 'utf8'));
        const custRep = JSON.parse(fs.readFileSync(custDiffJson, 'utf8'));
        const prepaidDiffRep = JSON.parse(fs.readFileSync(prepaidDiffJson, 'utf8'));
        assert.equal(defRep.summary.rateCardStatus, 'ILLUSTRATIVE_LIST_PRICING_UNVERIFIED');
        assert.equal(custRep.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(custRep.summary.rateCardEffectiveDate, activeEffDate);
        // 0.002 / 0.005 = 0.40x USD cost for exact same credit count
        assert.equal(Math.round(custRep.summary.netMonthlyDeltaUsd * 100), Math.round(defRep.summary.netMonthlyDeltaUsd * 0.4 * 100));
        // PREPAID_UNUSED: Consumption Valuation stays positive while Marginal Cash Impact is strictly USD 0!
        assert.equal(prepaidDiffRep.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(prepaidDiffRep.summary.commitmentBasis, 'PREPAID_UNUSED');
        assert.equal(prepaidDiffRep.summary.marginalCashFactor, 0);
        assert.equal(prepaidDiffRep.summary.netMonthlyConsumptionValueDeltaUsd > 0, true);
        assert.equal(prepaidDiffRep.summary.netMonthlyMarginalCashDeltaUsd, 0);
        assert.equal(prepaidDiffRep.summary.netMonthlyDeltaUsd, 0);

        const r1 = custRep.results[0].findings.find((f) => f.ruleId === 'RULE-01-UNFILTERED-DML-AI-FANOUT');
        assert.ok(r1, 'Must emit RULE-01-UNFILTERED-DML-AI-FANOUT');
        assert.equal(r1.title.includes('Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard)'), true);

        // sf-credit-leak-scanner default vs custom valid MARGINAL_OVERAGE vs PREPAID_UNUSED
        const defScanJson = path.join(tmpBase, 'mw17-scan-default.json');
        const custScanJson = path.join(tmpBase, 'mw17-scan-custom.json');
        const prepaidScanJson = path.join(tmpBase, 'mw17-scan-prepaid.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', fixtureDir, '--out', path.join(tmpBase, 'mw17-d.html'), '--json', defScanJson],
            { encoding: 'utf8' }
        );
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', fixtureDir, '--rate-card', rcPath, '--out', path.join(tmpBase, 'mw17-c.html'), '--json', custScanJson],
            { encoding: 'utf8' }
        );
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', fixtureDir, '--rate-card', prepaidRcPath, '--out', path.join(tmpBase, 'mw17-p.html'), '--json', prepaidScanJson],
            { encoding: 'utf8' }
        );
        const defScan = JSON.parse(fs.readFileSync(defScanJson, 'utf8'));
        const custScan = JSON.parse(fs.readFileSync(custScanJson, 'utf8'));
        const prepaidScan = JSON.parse(fs.readFileSync(prepaidScanJson, 'utf8'));
        assert.equal(defScan.rateCardStatus, 'ILLUSTRATIVE_LIST_PRICING_UNVERIFIED');
        assert.equal(custScan.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(Math.round(custScan.estimatedMonthlyLeakUsd), Math.round(defScan.estimatedMonthlyLeakUsd * 0.4));
        assert.equal(prepaidScan.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(prepaidScan.commitmentBasis, 'PREPAID_UNUSED');
        assert.equal(prepaidScan.marginalCashFactor, 0);
        assert.equal(prepaidScan.estimatedMonthlyConsumptionValueUsd, 725);
        assert.equal(prepaidScan.estimatedMonthlyMarginalCashUsd, 0);
        assert.equal(prepaidScan.estimatedMonthlyLeakUsd, 0);

        // MW-17 REV-0004/0005 regression: HYBRID commitmentBasis MUST require explicit JSON numeric marginalCashFactor in [0, 1]
        // (NEVER invent 0.5 and NEVER coerce boolean/array/object via Number()!).
        // Test omitted, null, empty string, false, true, [], [0.2], {}, 0, 0.2, 1, -0.1, 1.5 on BOTH CLIs!
        const hybridBase = { ...baseValidCard, usdPerCredit: 0.005, packPriceUsd: 500, commitmentBasis: 'HYBRID' };
        const hybridCases = [
            { tag: 'omitted', card: { ...hybridBase }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'null', card: { ...hybridBase, marginalCashFactor: null }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'empty-str', card: { ...hybridBase, marginalCashFactor: '' }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'bool-false', card: { ...hybridBase, marginalCashFactor: false }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'bool-true', card: { ...hybridBase, marginalCashFactor: true }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'arr-empty', card: { ...hybridBase, marginalCashFactor: [] }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'arr-02', card: { ...hybridBase, marginalCashFactor: [0.2] }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'obj-empty', card: { ...hybridBase, marginalCashFactor: {} }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'zero', card: { ...hybridBase, marginalCashFactor: 0 }, expectStatus: 'CONTRACT_RATE_CARD_VERIFIED', expectFactor: 0, scanCash: 0, diffCash: 0 },
            { tag: '0.2', card: { ...hybridBase, marginalCashFactor: 0.2 }, expectStatus: 'CONTRACT_RATE_CARD_VERIFIED', expectFactor: 0.2, scanCash: 145, diffCash: 5000 },
            { tag: 'one', card: { ...hybridBase, marginalCashFactor: 1 }, expectStatus: 'CONTRACT_RATE_CARD_VERIFIED', expectFactor: 1, scanCash: 725, diffCash: 25000 },
            { tag: 'neg', card: { ...hybridBase, marginalCashFactor: -0.1 }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null },
            { tag: 'gt1', card: { ...hybridBase, marginalCashFactor: 1.5 }, expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', expectFactor: null, scanCash: null, diffCash: null }
        ];
        // Use bad-runaway-flow sample so consumption valuation matches exact USD 725 (scanner) & USD 25,000 (diff)
        const hybridDir = path.join(tmpBase, 'mw17-hybrid-fixture');
        fs.mkdirSync(hybridDir, { recursive: true });
        fs.copyFileSync(
            path.join(REPO_ROOT, 'samples', 'bad-runaway-flow.flow-meta.xml'),
            path.join(hybridDir, 'BadRunaway.flow-meta.xml')
        );
        for (const hc of hybridCases) {
            const hcFile = path.join(tmpBase, `rc-hybrid-${hc.tag}.json`);
            fs.writeFileSync(hcFile, JSON.stringify(hc.card), 'utf8');

            const sJson = path.join(tmpBase, `hybrid-scan-${hc.tag}.json`);
            const sHtml = path.join(tmpBase, `hybrid-scan-${hc.tag}.html`);
            execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', hybridDir, '--rate-card', hcFile, '--no-delay', '--out', sHtml, '--json', sJson],
                { encoding: 'utf8' }
            );
            const sRep = JSON.parse(fs.readFileSync(sJson, 'utf8'));
            assert.equal(sRep.rateCardStatus, hc.expectStatus, `scanner HYBRID(${hc.tag}) status`);
            assert.equal(sRep.marginalCashFactor, hc.expectFactor, `scanner HYBRID(${hc.tag}) factor`);
            assert.equal(sRep.estimatedMonthlyConsumptionValueUsd, 725, `scanner HYBRID(${hc.tag}) consumption`);
            assert.equal(sRep.estimatedMonthlyMarginalCashUsd, hc.scanCash, `scanner HYBRID(${hc.tag}) marginal cash`);
            assert.equal(sRep.estimatedMonthlyLeakUsd, hc.scanCash, `scanner HYBRID(${hc.tag}) leakUsd`);
            if (hc.scanCash === null) {
                assert.equal(fs.readFileSync(sHtml, 'utf8').includes('362.5'), false, `scanner HTML HYBRID(${hc.tag}) must NOT invent 362.5`);
            }

            const dJson = path.join(tmpBase, `hybrid-diff-${hc.tag}.json`);
            const dMd = path.join(tmpBase, `hybrid-diff-${hc.tag}.md`);
            spawnSync(
                process.execPath,
                [CREDIT_DIFF, '--dir', hybridDir, '--rate-card', hcFile, '--output', dMd, '--json', dJson],
                { encoding: 'utf8' }
            );
            const dRep = JSON.parse(fs.readFileSync(dJson, 'utf8'));
            assert.equal(dRep.summary.rateCardStatus, hc.expectStatus, `diff HYBRID(${hc.tag}) status`);
            assert.equal(dRep.summary.marginalCashFactor, hc.expectFactor, `diff HYBRID(${hc.tag}) factor`);
            assert.equal(dRep.summary.netMonthlyConsumptionValueDeltaUsd, 25000, `diff HYBRID(${hc.tag}) consumption`);
            assert.equal(dRep.summary.netMonthlyMarginalCashDeltaUsd, hc.diffCash, `diff HYBRID(${hc.tag}) marginal cash`);
            assert.equal(dRep.summary.netMonthlyDeltaUsd, hc.diffCash, `diff HYBRID(${hc.tag}) netMonthlyDeltaUsd`);
            if (hc.diffCash === null) {
                assert.equal(fs.readFileSync(dMd, 'utf8').includes('12,500'), false, `diff MD HYBRID(${hc.tag}) must NOT invent 12,500`);
            }
        }

        // MW-17 REV-0006 regression: unified quantity bounds (>=1 standard/voice/sandbox/prompt/dsFull, >=0 ext/dsInc, >0 prices)
        // Reject impossible negative/fractional/typed quantities BEFORE calculating (credits & USD = null, NEVER negative!),
        // accept exact valid boundaries (1/1/1/0), AND preserve legitimate negative deltas on file deletion!
        const dsFixtureDir = path.join(tmpBase, 'mw17-ds-fixture');
        fs.mkdirSync(dsFixtureDir, { recursive: true });
        fs.copyFileSync(
            path.join(REPO_ROOT, 'samples', 'aggressive-datastream.dataStream-meta.xml'),
            path.join(dsFixtureDir, 'AggressiveStream.dataStream-meta.xml')
        );
        const qtyBase = { ...baseValidCard, usdPerCredit: 0.005, packPriceUsd: 500, commitmentBasis: 'MARGINAL_OVERAGE' };
        const badQtyCases = [
            ['std-neg', { ...qtyBase, standardActionCredits: -20 }, hybridDir],
            ['std-frac', { ...qtyBase, standardActionCredits: 0.5 }, hybridDir],
            ['voice-zero', { ...qtyBase, voiceActionCredits: 0 }, hybridDir],
            ['sbx-neg', { ...qtyBase, sandboxActionCredits: -1 }, hybridDir],
            ['ext-neg', { ...qtyBase, registeredExternalSimpleActionCredits: -1 }, hybridDir],
            ['prompt-frac', { ...qtyBase, promptActionCredits: 0.5 }, hybridDir],
            ['ds-full-neg', { ...qtyBase, datastreamFullRefreshCreditsPerRun: -10 }, dsFixtureDir],
            ['ds-inc-neg', { ...qtyBase, datastreamIncrementalCreditsPerRun: -5 }, dsFixtureDir],
            ['usd-neg', { ...qtyBase, usdPerCredit: -0.005 }, hybridDir]
        ];
        for (const [qTag, qCard, targetDir] of badQtyCases) {
            const qFile = path.join(tmpBase, `rc-qty-${qTag}.json`);
            fs.writeFileSync(qFile, JSON.stringify(qCard), 'utf8');

            const sJson = path.join(tmpBase, `qty-scan-${qTag}.json`);
            const sHtml = path.join(tmpBase, `qty-scan-${qTag}.html`);
            execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', targetDir, '--rate-card', qFile, '--no-delay', '--out', sHtml, '--json', sJson],
                { encoding: 'utf8' }
            );
            const sRep = JSON.parse(fs.readFileSync(sJson, 'utf8'));
            assert.equal(sRep.rateCardStatus, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', `scanner qty(${qTag}) status`);
            assert.equal(sRep.estimatedMonthlyCredits, null, `scanner qty(${qTag}) must withhold credits as null`);
            assert.equal(sRep.estimatedMonthlyConsumptionValueUsd, null, `scanner qty(${qTag}) must withhold consumption USD as null`);
            assert.equal(sRep.estimatedMonthlyMarginalCashUsd, null, `scanner qty(${qTag}) must withhold marginal cash USD as null`);

            const dJson = path.join(tmpBase, `qty-diff-${qTag}.json`);
            const dMd = path.join(tmpBase, `qty-diff-${qTag}.md`);
            spawnSync(
                process.execPath,
                [CREDIT_DIFF, '--dir', targetDir, '--rate-card', qFile, '--output', dMd, '--json', dJson],
                { encoding: 'utf8' }
            );
            const dRep = JSON.parse(fs.readFileSync(dJson, 'utf8'));
            assert.equal(dRep.summary.rateCardStatus, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', `diff qty(${qTag}) status`);
            assert.equal(dRep.summary.netMonthlyDeltaCredits, null, `diff qty(${qTag}) must withhold monthly credits as null`);
            assert.equal(dRep.summary.netMonthlyDeltaUsd, null, `diff qty(${qTag}) must withhold monthly USD as null`);
            assert.equal(dRep.summary.totalPer1kInvocationsNetDeltaCredits, null, `diff qty(${qTag}) must withhold per-1k credits as null`);
        }

        // Exact valid lower boundaries (1/1/1/0) MUST verify cleanly on BOTH CLIs!
        const minBoundFile = path.join(tmpBase, 'rc-qty-min-valid.json');
        fs.writeFileSync(
            minBoundFile,
            JSON.stringify({
                ...qtyBase,
                standardActionCredits: 1,
                voiceActionCredits: 1,
                sandboxActionCredits: 1,
                registeredExternalSimpleActionCredits: 0,
                promptActionCredits: 1,
                datastreamFullRefreshCreditsPerRun: 1,
                datastreamIncrementalCreditsPerRun: 0
            }),
            'utf8'
        );
        const minSJson = path.join(tmpBase, 'qty-scan-min-valid.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', hybridDir, '--rate-card', minBoundFile, '--no-delay', '--out', path.join(tmpBase, 'qty-scan-min-valid.html'), '--json', minSJson],
            { encoding: 'utf8' }
        );
        assert.equal(JSON.parse(fs.readFileSync(minSJson, 'utf8')).rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        const minDJson = path.join(tmpBase, 'qty-diff-min-valid.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', hybridDir, '--rate-card', minBoundFile, '--json', minDJson], { encoding: 'utf8' });
        assert.equal(JSON.parse(fs.readFileSync(minDJson, 'utf8')).summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');

        // Legitimate negative delta on file deletion under a valid rate card MUST remain negative (-5,000,000 cr / -USD 25,000)!
        const validDelCard = path.join(tmpBase, 'rc-valid-del.json');
        fs.writeFileSync(validDelCard, JSON.stringify(qtyBase), 'utf8');
        const emptyAfterDir = path.join(tmpBase, 'mw17-empty-after');
        fs.mkdirSync(emptyAfterDir, { recursive: true });
        const delValidJson = path.join(tmpBase, 'mw17-valid-delete.json');
        spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', hybridDir, '--after-dir', emptyAfterDir, '--rate-card', validDelCard, '--json', delValidJson],
            { encoding: 'utf8' }
        );
        const delValidRep = JSON.parse(fs.readFileSync(delValidJson, 'utf8'));
        assert.equal(delValidRep.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(delValidRep.summary.netMonthlyDeltaCredits, -5000000, 'Legitimate file deletion must retain exact negative credit delta');
        assert.equal(delValidRep.summary.netMonthlyDeltaUsd, -25000, 'Legitimate file deletion must retain exact negative USD delta');

        // MW-17 REV-0007 regression: explicit JSON `null` vs valid key omission across ALL 12 numeric fields!
        // Explicit `null` MUST never fall through `??` to omission; BOTH CLIs (including --dir AND --before-dir/--after-dir)
        // MUST return INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK and withhold credits & USD as `null`.
        const nullParityBase = {
            usdPerCredit: 0.005,
            effectiveDate: '2026-12-01',
            standardActionCredits: 20,
            voiceActionCredits: 30,
            sandboxActionCredits: 16,
            registeredExternalSimpleActionCredits: 2,
            data360TierModel: 'TIERED_CONTRACT_BAND_A',
            commitmentBasis: 'MARGINAL_OVERAGE'
        };
        const all12NullFields = [
            ['usdPerCredit', hybridDir],
            ['packSizeCredits', hybridDir],
            ['packPriceUsd', hybridDir],
            ['standardActionCredits', hybridDir],
            ['voiceActionCredits', hybridDir],
            ['sandboxActionCredits', hybridDir],
            ['registeredExternalSimpleActionCredits', hybridDir],
            ['promptActionCredits', hybridDir],
            ['datastreamFullRefreshCreditsPerRun', dsFixtureDir],
            ['datastreamIncrementalCreditsPerRun', dsFixtureDir],
            ['data360TierMultiplier', dsFixtureDir],
            ['data360UsdPerCredit', dsFixtureDir]
        ];
        for (const [fieldKey, targetDir] of all12NullFields) {
            const nullCardPath = path.join(tmpBase, `rc-null-${fieldKey}.json`);
            fs.writeFileSync(nullCardPath, JSON.stringify({ ...nullParityBase, [fieldKey]: null }), 'utf8');

            const nsJson = path.join(tmpBase, `null-scan-${fieldKey}.json`);
            execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', targetDir, '--rate-card', nullCardPath, '--no-delay', '--out', path.join(tmpBase, `null-scan-${fieldKey}.html`), '--json', nsJson],
                { encoding: 'utf8' }
            );
            const nsRep = JSON.parse(fs.readFileSync(nsJson, 'utf8'));
            assert.equal(nsRep.rateCardStatus, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', `scanner explicit null(${fieldKey}) status`);
            assert.equal(nsRep.estimatedMonthlyCredits, null, `scanner explicit null(${fieldKey}) credits must be null`);
            assert.equal(nsRep.estimatedMonthlyConsumptionValueUsd, null, `scanner explicit null(${fieldKey}) consumption USD must be null`);
            assert.equal(nsRep.estimatedMonthlyMarginalCashUsd, null, `scanner explicit null(${fieldKey}) marginal cash USD must be null`);

            // Check BOTH single-snapshot (--dir) AND true before/after diff (--before-dir empty --after-dir targetDir)
            const ndSnapJson = path.join(tmpBase, `null-diff-snap-${fieldKey}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', targetDir, '--rate-card', nullCardPath, '--json', ndSnapJson], { encoding: 'utf8' });
            const ndSnap = JSON.parse(fs.readFileSync(ndSnapJson, 'utf8'));
            assert.equal(ndSnap.summary.rateCardStatus, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', `diff --dir explicit null(${fieldKey}) status`);
            assert.equal(ndSnap.summary.netMonthlyDeltaCredits, null, `diff --dir explicit null(${fieldKey}) credits must be null`);
            assert.equal(ndSnap.summary.netMonthlyConsumptionValueDeltaUsd, null, `diff --dir explicit null(${fieldKey}) consumption USD must be null`);
            assert.equal(ndSnap.summary.netMonthlyMarginalCashDeltaUsd, null, `diff --dir explicit null(${fieldKey}) marginal cash USD must be null`);
            assert.equal(ndSnap.summary.totalPer1kInvocationsNetDeltaCredits, null, `diff --dir explicit null(${fieldKey}) per-1k credits must be null`);

            const ndDiffJson = path.join(tmpBase, `null-diff-pair-${fieldKey}.json`);
            spawnSync(
                process.execPath,
                [CREDIT_DIFF, '--before-dir', emptyAfterDir, '--after-dir', targetDir, '--rate-card', nullCardPath, '--json', ndDiffJson],
                { encoding: 'utf8' }
            );
            const ndPair = JSON.parse(fs.readFileSync(ndDiffJson, 'utf8'));
            assert.equal(ndPair.summary.rateCardStatus, 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK', `diff pair explicit null(${fieldKey}) status`);
            assert.equal(ndPair.summary.netMonthlyDeltaCredits, null, `diff pair explicit null(${fieldKey}) credits must be null`);
            assert.equal(ndPair.summary.netMonthlyDeltaUsd, null, `diff pair explicit null(${fieldKey}) USD must be null`);
        }

        // Valid omission of ALL optional fields (packSize, packPrice, prompt, dsFull, dsInc, d360Mult, d360Usd)
        // MUST remain CONTRACT_RATE_CARD_VERIFIED with real positive valuation on BOTH CLIs!
        const omitOptCardPath = path.join(tmpBase, 'rc-omit-optional-valid.json');
        fs.writeFileSync(omitOptCardPath, JSON.stringify(nullParityBase), 'utf8');
        const omitSJson = path.join(tmpBase, 'omit-scan-valid.json');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', hybridDir, '--rate-card', omitOptCardPath, '--no-delay', '--out', path.join(tmpBase, 'omit-scan-valid.html'), '--json', omitSJson],
            { encoding: 'utf8' }
        );
        const omitSRep = JSON.parse(fs.readFileSync(omitSJson, 'utf8'));
        assert.equal(omitSRep.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED', 'scanner valid optional omission must stay VERIFIED');
        assert.equal(omitSRep.estimatedMonthlyCredits, 145000, 'scanner valid optional omission must keep 145,000 cr');
        assert.equal(omitSRep.estimatedMonthlyMarginalCashUsd, 725, 'scanner valid optional omission must keep USD 725');

        const omitDFlowJson = path.join(tmpBase, 'omit-diff-flow-valid.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', hybridDir, '--rate-card', omitOptCardPath, '--json', omitDFlowJson], { encoding: 'utf8' });
        const omitDFlow = JSON.parse(fs.readFileSync(omitDFlowJson, 'utf8'));
        assert.equal(omitDFlow.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED', 'diff valid optional omission (Flow) must stay VERIFIED');
        assert.equal(omitDFlow.summary.netMonthlyDeltaUsd, 25000, 'diff valid optional omission (Flow) must keep USD 25,000');

        const omitDDsJson = path.join(tmpBase, 'omit-diff-ds-valid.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', dsFixtureDir, '--rate-card', omitOptCardPath, '--json', omitDDsJson], { encoding: 'utf8' });
        const omitDDs = JSON.parse(fs.readFileSync(omitDDsJson, 'utf8'));
        assert.equal(omitDDs.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED', 'diff valid optional omission (DataStream) must stay VERIFIED');
        assert.equal(omitDDs.summary.netMonthlyDeltaUsd > 0, true, 'diff valid optional omission (DataStream) must compute positive USD');

        // MW-17 REV-0008 regression: alias conflict propagation across ALL 3 modes (scanner, diff --dir, diff --before-dir/--after-dir)
        // Covers equal aliases, conflicting aliases, null+value in BOTH key orders, true omission, and expired/future dates
        // across MARGINAL_OVERAGE, PREPAID_UNUSED, AELA_FLAT, and HYBRID!
        const aliasMatrix = [
            // Expiry aliases: equal expired -> EXPIRED; equal future -> VERIFIED; conflicting/null+val (both orders) -> INCOMPLETE & NEVER ACTIVE!
            {
                tag: 'exp-eq-past',
                card: { ...nullParityBase, expiresAt: '2026-12-10', validUntil: '2026-12-10' },
                expectStatus: 'EXPIRED_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectValidity: 'EXPIRED',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'exp-eq-future',
                card: { ...nullParityBase, expiresAt: '2027-12-31', validUntil: '2027-12-31' },
                expectStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                expectValidity: 'ACTIVE',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'exp-conflict-past-ab',
                card: { ...nullParityBase, expiresAt: '2026-12-10', validUntil: '2026-12-20' },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectValidity: 'CONFLICTING_EXPIRY_ALIASES',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'exp-conflict-past-ba',
                card: { ...nullParityBase, validUntil: '2026-12-20', expiresAt: '2026-12-10' },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectValidity: 'CONFLICTING_EXPIRY_ALIASES',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'exp-null-plus-val-ab',
                card: { ...nullParityBase, expiresAt: null, validUntil: '2026-12-10' },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectValidity: 'CONFLICTING_EXPIRY_ALIASES',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'exp-null-plus-val-ba',
                card: { ...nullParityBase, validUntil: '2026-12-10', expiresAt: null },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectValidity: 'CONFLICTING_EXPIRY_ALIASES',
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            // Factor aliases under MARGINAL_OVERAGE, PREPAID_UNUSED, AELA_FLAT, HYBRID
            {
                tag: 'fac-overage-eq',
                card: { ...nullParityBase, commitmentBasis: 'MARGINAL_OVERAGE', marginalCashFactor: 1, MARGINAL_CASH_FACTOR: 1 },
                expectStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                expectFactor: 1,
                expectScanCash: 725,
                expectDiffCash: 25000
            },
            {
                tag: 'fac-overage-conflict-ab',
                card: { ...nullParityBase, commitmentBasis: 'MARGINAL_OVERAGE', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-overage-conflict-ba',
                card: { ...nullParityBase, commitmentBasis: 'MARGINAL_OVERAGE', MARGINAL_CASH_FACTOR: 1, marginalCashFactor: 0 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-overage-null-plus-val-ab',
                card: { ...nullParityBase, commitmentBasis: 'MARGINAL_OVERAGE', marginalCashFactor: null, MARGINAL_CASH_FACTOR: 1 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-overage-null-plus-val-ba',
                card: { ...nullParityBase, commitmentBasis: 'MARGINAL_OVERAGE', MARGINAL_CASH_FACTOR: 1, marginalCashFactor: null },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-prepaid-omit',
                card: { ...nullParityBase, commitmentBasis: 'PREPAID_UNUSED' },
                expectStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                expectFactor: 0,
                expectScanCash: 0,
                expectDiffCash: 0
            },
            {
                tag: 'fac-prepaid-conflict-ab',
                card: { ...nullParityBase, commitmentBasis: 'PREPAID_UNUSED', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-prepaid-conflict-ba',
                card: { ...nullParityBase, commitmentBasis: 'PREPAID_UNUSED', MARGINAL_CASH_FACTOR: 1, marginalCashFactor: 0 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-aela-omit',
                card: { ...nullParityBase, commitmentBasis: 'AELA_FLAT' },
                expectStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                expectFactor: 0,
                expectScanCash: 0,
                expectDiffCash: 0
            },
            {
                tag: 'fac-aela-conflict-ab',
                card: { ...nullParityBase, commitmentBasis: 'AELA_FLAT', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-aela-conflict-ba',
                card: { ...nullParityBase, commitmentBasis: 'AELA_FLAT', MARGINAL_CASH_FACTOR: 1, marginalCashFactor: 0 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            {
                tag: 'fac-hybrid-eq',
                card: { ...nullParityBase, commitmentBasis: 'HYBRID', marginalCashFactor: 0.2, MARGINAL_CASH_FACTOR: 0.2 },
                expectStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                expectFactor: 0.2,
                expectScanCash: 145,
                expectDiffCash: 5000
            },
            {
                tag: 'fac-hybrid-conflict',
                card: { ...nullParityBase, commitmentBasis: 'HYBRID', marginalCashFactor: 0.2, MARGINAL_CASH_FACTOR: 0.8 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectFactor: null,
                expectScanCash: null,
                expectDiffCash: null
            },
            // Numeric alias null+value conflict in both orders
            {
                tag: 'std-null-plus-val-ab',
                card: { ...nullParityBase, standardActionCredits: null, STANDARD_ACTION_CREDITS: 20 },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectScanCredits: null,
                expectScanCash: null,
                expectDiffCredits: null,
                expectDiffCash: null
            },
            {
                tag: 'std-null-plus-val-ba',
                card: { ...nullParityBase, STANDARD_ACTION_CREDITS: 20, standardActionCredits: null },
                expectStatus: 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK',
                expectScanCredits: null,
                expectScanCash: null,
                expectDiffCredits: null,
                expectDiffCash: null
            }
        ];

        for (const ac of aliasMatrix) {
            const acFile = path.join(tmpBase, `rc-alias-${ac.tag}.json`);
            fs.writeFileSync(acFile, JSON.stringify(ac.card), 'utf8');

            // 1. Scanner
            const sJson = path.join(tmpBase, `alias-scan-${ac.tag}.json`);
            execFileSync(
                process.execPath,
                [SCANNER, '--project-dir', hybridDir, '--rate-card', acFile, '--no-delay', '--out', path.join(tmpBase, `alias-scan-${ac.tag}.html`), '--json', sJson],
                { encoding: 'utf8' }
            );
            const sRep = JSON.parse(fs.readFileSync(sJson, 'utf8'));
            assert.equal(sRep.rateCardStatus, ac.expectStatus, `scanner alias(${ac.tag}) status`);
            if (ac.expectValidity !== undefined) {
                assert.equal(sRep.rateCard.validityStatus, ac.expectValidity, `scanner alias(${ac.tag}) validityStatus`);
            }
            if (ac.expectFactor !== undefined) {
                assert.equal(sRep.rateCard.marginalCashFactor, ac.expectFactor, `scanner alias(${ac.tag}) factor`);
            }
            if (ac.expectScanCredits !== undefined) {
                assert.equal(sRep.estimatedMonthlyCredits, ac.expectScanCredits, `scanner alias(${ac.tag}) credits`);
            }
            assert.equal(sRep.estimatedMonthlyMarginalCashUsd, ac.expectScanCash, `scanner alias(${ac.tag}) cash`);

            // 2. Credit-diff --dir
            const dSnapJson = path.join(tmpBase, `alias-diff-snap-${ac.tag}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', hybridDir, '--rate-card', acFile, '--json', dSnapJson], { encoding: 'utf8' });
            const dSnap = JSON.parse(fs.readFileSync(dSnapJson, 'utf8'));
            assert.equal(dSnap.summary.rateCardStatus, ac.expectStatus, `diff --dir alias(${ac.tag}) status`);
            if (ac.expectValidity !== undefined) {
                assert.equal(dSnap.summary.rateCardValidityStatus, ac.expectValidity, `diff --dir alias(${ac.tag}) validityStatus`);
            }
            if (ac.expectFactor !== undefined) {
                assert.equal(dSnap.summary.marginalCashFactor, ac.expectFactor, `diff --dir alias(${ac.tag}) factor`);
            }
            if (ac.expectDiffCredits !== undefined) {
                assert.equal(dSnap.summary.netMonthlyDeltaCredits, ac.expectDiffCredits, `diff --dir alias(${ac.tag}) credits`);
            }
            assert.equal(dSnap.summary.netMonthlyMarginalCashDeltaUsd, ac.expectDiffCash, `diff --dir alias(${ac.tag}) cash`);

            // 3. Credit-diff --before-dir (empty) --after-dir (hybridDir)
            const dPairJson = path.join(tmpBase, `alias-diff-pair-${ac.tag}.json`);
            spawnSync(
                process.execPath,
                [CREDIT_DIFF, '--before-dir', emptyAfterDir, '--after-dir', hybridDir, '--rate-card', acFile, '--json', dPairJson],
                { encoding: 'utf8' }
            );
            const dPair = JSON.parse(fs.readFileSync(dPairJson, 'utf8'));
            assert.equal(dPair.summary.rateCardStatus, ac.expectStatus, `diff pair alias(${ac.tag}) status`);
            if (ac.expectValidity !== undefined) {
                assert.equal(dPair.summary.rateCardValidityStatus, ac.expectValidity, `diff pair alias(${ac.tag}) validityStatus`);
            }
            if (ac.expectFactor !== undefined) {
                assert.equal(dPair.summary.marginalCashFactor, ac.expectFactor, `diff pair alias(${ac.tag}) factor`);
            }
            if (ac.expectDiffCredits !== undefined) {
                assert.equal(dPair.summary.netMonthlyDeltaCredits, ac.expectDiffCredits, `diff pair alias(${ac.tag}) credits`);
            }
            assert.equal(dPair.summary.netMonthlyMarginalCashDeltaUsd, ac.expectDiffCash, `diff pair alias(${ac.tag}) cash`);
        }

        // MW-17 REV-0009 regression: normalized alias preservation (DATA_360_TIER_MODEL), dynamic finding prose (no hardcoded 20),
        // AND full rate-card sensitivity on BOTH CLIs for datastreamFullRefreshCreditsPerRun (180 -> 360) and promptActionCredits (20 -> 40)
        // verified across JSON, HTML, and Markdown!
        const upperAliasCard = {
            USD_PER_CREDIT: 0.005,
            EFFECTIVE_DATE: '2026-12-01',
            STANDARD_ACTION_CREDITS: 40,
            VOICE_ACTION_CREDITS: 30,
            SANDBOX_ACTION_CREDITS: 16,
            REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS: 2,
            DATA_360_TIER_MODEL: 'TIERED_CONTRACT_BAND_A',
            COMMITMENT_BASIS: 'MARGINAL_OVERAGE'
        };
        const upperAliasFile = path.join(tmpBase, 'rc-mw17-upper-alias-std40.json');
        fs.writeFileSync(upperAliasFile, JSON.stringify(upperAliasCard), 'utf8');
        const uaScanJson = path.join(tmpBase, 'mw17-ua-scan.json');
        const uaScanHtml = path.join(tmpBase, 'mw17-ua-scan.html');
        execFileSync(
            process.execPath,
            [SCANNER, '--project-dir', hybridDir, '--rate-card', upperAliasFile, '--no-delay', '--out', uaScanHtml, '--json', uaScanJson],
            { encoding: 'utf8' }
        );
        const uaScanRep = JSON.parse(fs.readFileSync(uaScanJson, 'utf8'));
        const uaScanHtmlText = fs.readFileSync(uaScanHtml, 'utf8');
        assert.equal(uaScanRep.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(uaScanRep.rateCard.data360TierModel, 'TIERED_CONTRACT_BAND_A', 'scanner JSON must preserve DATA_360_TIER_MODEL alias');
        assert.equal(uaScanRep.data360TierModel, 'TIERED_CONTRACT_BAND_A', 'scanner top-level JSON must preserve DATA_360_TIER_MODEL alias');
        assert.equal(uaScanHtmlText.includes('TIERED_CONTRACT_BAND_A'), true, 'scanner HTML must render normalized DATA_360_TIER_MODEL');
        assert.equal(uaScanRep.estimatedMonthlyCredits, 290000, 'scanner standardActionCredits=40 must yield 290,000 cr');
        assert.equal(uaScanRep.estimatedMonthlyMarginalCashUsd, 1450, 'scanner standardActionCredits=40 must yield USD 1,450');
        const uaFin2 = uaScanRep.analysis.findings.find((f) => f.id === 'FIN-002');
        assert.equal(uaFin2.evidence.includes('40 cr/standard action'), true, 'FIN-002 prose must derive 40 cr from active rate card');
        assert.equal(uaFin2.evidence.includes('20-credit'), false, 'FIN-002 prose must NOT hardcode 20-credit');
        assert.equal(uaScanHtmlText.includes('40 cr/standard action'), true, 'scanner HTML FIN-002 must render 40 cr from active rate card');

        const uaDiffJson = path.join(tmpBase, 'mw17-ua-diff.json');
        const uaDiffMd = path.join(tmpBase, 'mw17-ua-diff.md');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', hybridDir, '--rate-card', upperAliasFile, '--output', uaDiffMd, '--json', uaDiffJson], { encoding: 'utf8' });
        const uaDiffRep = JSON.parse(fs.readFileSync(uaDiffJson, 'utf8'));
        assert.equal(uaDiffRep.summary.rateCardStatus, 'CONTRACT_RATE_CARD_VERIFIED');
        assert.equal(uaDiffRep.summary.data360TierModel, 'TIERED_CONTRACT_BAND_A');
        assert.equal(fs.readFileSync(uaDiffMd, 'utf8').includes('TIERED_CONTRACT_BAND_A'), true, 'diff Markdown must render normalized DATA_360_TIER_MODEL');

        // Sensitivity 1: datastreamFullRefreshCreditsPerRun 180 -> 360 MUST double BOTH CI and Scanner on aggressive-datastream!
        const ds180File = path.join(tmpBase, 'rc-mw17-ds180.json');
        const ds360File = path.join(tmpBase, 'rc-mw17-ds360.json');
        fs.writeFileSync(ds180File, JSON.stringify({ ...nullParityBase, datastreamFullRefreshCreditsPerRun: 180, datastreamIncrementalCreditsPerRun: 0 }), 'utf8');
        fs.writeFileSync(ds360File, JSON.stringify({ ...nullParityBase, datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 0 }), 'utf8');

        const ds180SJson = path.join(tmpBase, 'mw17-ds180-scan.json');
        const ds360SJson = path.join(tmpBase, 'mw17-ds360-scan.json');
        const ds360SHtml = path.join(tmpBase, 'mw17-ds360-scan.html');
        execFileSync(process.execPath, [SCANNER, '--project-dir', dsFixtureDir, '--rate-card', ds180File, '--no-delay', '--out', path.join(tmpBase, 'mw17-ds180-scan.html'), '--json', ds180SJson], { encoding: 'utf8' });
        execFileSync(process.execPath, [SCANNER, '--project-dir', dsFixtureDir, '--rate-card', ds360File, '--no-delay', '--out', ds360SHtml, '--json', ds360SJson], { encoding: 'utf8' });
        const ds180S = JSON.parse(fs.readFileSync(ds180SJson, 'utf8'));
        const ds360S = JSON.parse(fs.readFileSync(ds360SJson, 'utf8'));
        assert.equal(ds180S.estimatedMonthlyMarginalCashUsd, 2592, 'scanner dsFull=180 on EVERY_15_MINUTES (2880 runs) must yield USD 2,592');
        assert.equal(ds360S.estimatedMonthlyMarginalCashUsd, 5184, 'scanner dsFull=360 on EVERY_15_MINUTES (2880 runs) must double cleanly to USD 5,184 (exact parity with CI)');
        assert.equal(ds360S.analysis.rateCardUsage.appliedParameters.includes('datastreamFullRefreshCreditsPerRun'), true);
        assert.equal(fs.readFileSync(ds360SHtml, 'utf8').includes('360 cr/run'), true, 'scanner HTML must report 360 cr/run');

        const ds180DJson = path.join(tmpBase, 'mw17-ds180-diff.json');
        const ds360DJson = path.join(tmpBase, 'mw17-ds360-diff.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', dsFixtureDir, '--rate-card', ds180File, '--json', ds180DJson], { encoding: 'utf8' });
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', dsFixtureDir, '--rate-card', ds360File, '--json', ds360DJson], { encoding: 'utf8' });
        const ds180D = JSON.parse(fs.readFileSync(ds180DJson, 'utf8'));
        const ds360D = JSON.parse(fs.readFileSync(ds360DJson, 'utf8'));
        assert.equal(ds360D.summary.netMonthlyMarginalCashDeltaUsd, ds180D.summary.netMonthlyMarginalCashDeltaUsd * 2, 'CI dsFull=360 must double dsFull=180 exactly');

        // Sensitivity 2: promptActionCredits 20 -> 40 (with standardActionCredits=20) MUST double BOTH Scanner and CI on Prompt Flow!
        const p20File = path.join(tmpBase, 'rc-mw17-p20.json');
        const p40File = path.join(tmpBase, 'rc-mw17-p40.json');
        fs.writeFileSync(p20File, JSON.stringify({ ...nullParityBase, promptActionCredits: 20 }), 'utf8');
        fs.writeFileSync(p40File, JSON.stringify({ ...nullParityBase, promptActionCredits: 40 }), 'utf8');
        const p20SJson = path.join(tmpBase, 'mw17-p20-scan.json');
        const p40SJson = path.join(tmpBase, 'mw17-p40-scan.json');
        execFileSync(process.execPath, [SCANNER, '--project-dir', hybridDir, '--rate-card', p20File, '--no-delay', '--out', path.join(tmpBase, 'mw17-p20-scan.html'), '--json', p20SJson], { encoding: 'utf8' });
        execFileSync(process.execPath, [SCANNER, '--project-dir', hybridDir, '--rate-card', p40File, '--no-delay', '--out', path.join(tmpBase, 'mw17-p40-scan.html'), '--json', p40SJson], { encoding: 'utf8' });
        const p20S = JSON.parse(fs.readFileSync(p20SJson, 'utf8'));
        const p40S = JSON.parse(fs.readFileSync(p40SJson, 'utf8'));
        assert.equal(p20S.estimatedMonthlyMarginalCashUsd, 725, 'scanner prompt=20 must yield USD 725');
        assert.equal(p40S.estimatedMonthlyMarginalCashUsd, 1450, 'scanner prompt=40 must double cleanly to USD 1,450');
        assert.equal(p40S.analysis.rateCardUsage.appliedParameters.includes('promptActionCredits'), true);

        // MW-17 REV-0010 regression 1: Unified DataStream refreshMode classification across Scanner AND Diff
        // (REPLACE === FULL_REFRESH, UPSERT/INCREMENTAL === incremental, missing/unknown === UNQUANTIFIED null, NEVER verified USD 0!)
        const makeDsDir = (suffix, modeTag) => {
            const d = path.join(tmpBase, `mw17-ds-mode-${suffix}`);
            fs.mkdirSync(path.join(d, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(d, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>EVERY_15_MINUTES</refreshFrequency>\n  ${modeTag}\n</DataStream>\n`,
                'utf8'
            );
            return d;
        };
        const dsReplaceDir = makeDsDir('replace', '<refreshMode>REPLACE</refreshMode>');
        const dsFullDir = makeDsDir('full', '<refreshMode>FULL_REFRESH</refreshMode>');
        const dsUpsertDir = makeDsDir('upsert', '<refreshMode>UPSERT</refreshMode>');
        const dsUnknownDir = makeDsDir('unknown', '<refreshMode>CUSTOM_SYNC_MODE</refreshMode>');
        const dsMissingDir = makeDsDir('missing', '');

        const runBothDs = (dir, tag) => {
            const sJson = path.join(tmpBase, `mw17-dsm-${tag}-scan.json`);
            const sHtml = path.join(tmpBase, `mw17-dsm-${tag}-scan.html`);
            const dJson = path.join(tmpBase, `mw17-dsm-${tag}-diff.json`);
            const dMd = path.join(tmpBase, `mw17-dsm-${tag}-diff.md`);
            execFileSync(process.execPath, [SCANNER, '--project-dir', dir, '--rate-card', ds360File, '--no-delay', '--out', sHtml, '--json', sJson], { encoding: 'utf8' });
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', dir, '--rate-card', ds360File, '--output', dMd, '--json', dJson], { encoding: 'utf8' });
            return {
                scan: JSON.parse(fs.readFileSync(sJson, 'utf8')),
                scanHtml: fs.readFileSync(sHtml, 'utf8'),
                diff: JSON.parse(fs.readFileSync(dJson, 'utf8')),
                diffMd: fs.readFileSync(dMd, 'utf8')
            };
        };

        const rFull = runBothDs(dsFullDir, 'full');
        const rReplace = runBothDs(dsReplaceDir, 'replace');
        const rUpsert = runBothDs(dsUpsertDir, 'upsert');
        const rUnknown = runBothDs(dsUnknownDir, 'unknown');
        const rMissing = runBothDs(dsMissingDir, 'missing');

        assert.equal(rFull.scan.estimatedMonthlyMarginalCashUsd, 5184, 'FULL_REFRESH EVERY_15_MINUTES scanner = USD 5,184 (2,880 runs x 360 cr)');
        assert.equal(rReplace.scan.estimatedMonthlyMarginalCashUsd, 5184, 'REPLACE EVERY_15_MINUTES scanner MUST equal FULL_REFRESH (USD 5,184)');
        assert.equal(rFull.diff.summary.netMonthlyMarginalCashDeltaUsd, 5184, 'FULL_REFRESH diff = USD 5,184');
        assert.equal(rReplace.diff.summary.netMonthlyMarginalCashDeltaUsd, 5184, 'REPLACE diff = USD 5,184');
        assert.equal(rReplace.scan.analysis.rateCardUsage.appliedParameters.includes('datastreamFullRefreshCreditsPerRun'), true);

        // Pair diff FULL_REFRESH -> REPLACE = 0 delta (identical billing mode)
        const rFullToReplaceDiffJson = path.join(tmpBase, 'mw17-dsm-full-to-replace.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--before-dir', dsFullDir, '--after-dir', dsReplaceDir, '--rate-card', ds360File, '--json', rFullToReplaceDiffJson], { encoding: 'utf8' });
        const rFullToReplace = JSON.parse(fs.readFileSync(rFullToReplaceDiffJson, 'utf8'));
        assert.equal(rFullToReplace.summary.netMonthlyDeltaCredits, 0, 'FULL_REFRESH -> REPLACE delta must be 0');

        // Incremental UPSERT with dsInc=0 -> 0 credits/USD across both CLIs
        assert.equal(rUpsert.scan.estimatedMonthlyCredits, 0, 'UPSERT with dsInc=0 scanner = 0 cr');
        assert.equal(rUpsert.scan.estimatedMonthlyMarginalCashUsd, 0, 'UPSERT with dsInc=0 scanner = USD 0');
        assert.equal(rUpsert.diff.summary.netMonthlyDeltaCredits, 0, 'UPSERT with dsInc=0 diff = 0 cr');

        // Unknown & Missing refreshMode MUST be unquantified (null), NEVER verified USD 0!
        for (const [label, res] of [['unknown', rUnknown], ['missing', rMissing]]) {
            assert.equal(res.scan.estimatedMonthlyCredits, null, `${label} mode scanner credits must be null`);
            assert.equal(res.scan.estimatedMonthlyMarginalCashUsd, null, `${label} mode scanner USD must be null`);
            assert.equal(res.scanHtml.includes('N/A (Unquantified)'), true, `${label} mode scanner HTML must disclose N/A (Unquantified)`);
            assert.equal(res.diff.summary.netMonthlyDeltaCredits, null, `${label} mode diff credits must be null`);
            assert.equal(res.diff.summary.netMonthlyMarginalCashDeltaUsd, null, `${label} mode diff USD must be null`);
            assert.equal(res.diff.summary.hasUnquantifiedFindings, true, `${label} mode diff must flag hasUnquantifiedFindings=true`);
            assert.equal(res.diff.summary.verdict, 'WARN', `${label} mode diff verdict must be WARN`);
            assert.equal(res.diffMd.includes('Unquantified Findings Disclosure'), true, `${label} mode diff MD must disclose unquantified`);
        }

        // Pair diff empty -> unknown mode MUST also remain unquantified (null)
        const emptyBeforeDir = path.join(tmpBase, 'mw17-dsm-empty-before');
        fs.mkdirSync(emptyBeforeDir, { recursive: true });
        const pairUnkJson = path.join(tmpBase, 'mw17-dsm-pair-unknown.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--before-dir', emptyBeforeDir, '--after-dir', dsUnknownDir, '--rate-card', ds360File, '--json', pairUnkJson], { encoding: 'utf8' });
        const pairUnk = JSON.parse(fs.readFileSync(pairUnkJson, 'utf8'));
        assert.equal(pairUnk.summary.netMonthlyDeltaCredits, null, 'before/after unknown mode credits must be null');
        assert.equal(pairUnk.summary.hasUnquantifiedFindings, true, 'before/after unknown mode must flag unquantified');

        // MW-17 REV-0010 regression 2: scanLiveOrg vs local repo parity on ApexTrigger prompt detection (std=20, prompt=20->40) + non-prompt control + REPLACE DataStream
        const promptTrigBody = `trigger Demo on Case (after insert) { ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('SummaryPrompt', null); }`;
        const nonPromptTrigBody = `trigger DemoCtrl on Case (after insert) { System.enqueueJob(new CaseSyncQueueable(Trigger.new)); }`;

        const makeTrigDir = (suffix, fname, body) => {
            const d = path.join(tmpBase, `mw17-trig-${suffix}`);
            fs.mkdirSync(path.join(d, 'triggers'), { recursive: true });
            fs.writeFileSync(path.join(d, 'triggers', fname), body, 'utf8');
            return d;
        };
        const promptTrigDir = makeTrigDir('prompt', 'Demo.trigger', promptTrigBody);
        const ctrlTrigDir = makeTrigDir('ctrl', 'DemoCtrl.trigger', nonPromptTrigBody);

        const scanLocalUsd = (dir, rcFile, tag) => {
            const outJ = path.join(tmpBase, `mw17-par-${tag}.json`);
            execFileSync(process.execPath, [SCANNER, '--project-dir', dir, '--rate-card', rcFile, '--no-delay', '--out', path.join(tmpBase, `mw17-par-${tag}.html`), '--json', outJ], { encoding: 'utf8' });
            return JSON.parse(fs.readFileSync(outJ, 'utf8')).estimatedMonthlyMarginalCashUsd;
        };

        assert.equal(scanLocalUsd(promptTrigDir, p20File, 'loc-p20'), 725, 'local prompt trigger @ prompt=20 = USD 725');
        assert.equal(scanLocalUsd(promptTrigDir, p40File, 'loc-p40'), 1450, 'local prompt trigger @ prompt=40 = USD 1,450');
        assert.equal(scanLocalUsd(ctrlTrigDir, p20File, 'loc-c20'), 725, 'local non-prompt trigger @ prompt=20 = USD 725');
        assert.equal(scanLocalUsd(ctrlTrigDir, p40File, 'loc-c40'), 725, 'local non-prompt trigger @ prompt=40 = USD 725');

        // Extract scanLiveOrg, analyzeInventory & loadRateCard into isolated VM replacing only runSfReadOnlyQuery (no sf CLI calls)
        const scannerRawSrc = fs.readFileSync(SCANNER, 'utf8');
        const vmSrc = scannerRawSrc
            .replace(/^#!.*\r?\n/, '')
            .replace(/^import\s+.*?;\s*$/gm, '')
            .replace(/fileURLToPath\(import\.meta\.url\)/g, JSON.stringify(SCANNER))
            .replace(/main\(\)\.catch\([\s\S]*?\);\s*$/, '\n;globalThis.__exports = { scanLocalProject, scanLiveOrg, analyzeInventory, loadRateCard };\n');
        let mockedQueryHandler = () => ({ ok: true, records: [] });
        const vmCtx = vm.createContext({
            fs, path, os, process, console, URL, Math, Date, JSON, Number, String, Boolean, Array, Object, RegExp, Map, Set, Error, Intl,
            execFileSync: () => { throw new Error('sf CLI must not be invoked in VM parity test'); },
            fileURLToPath: () => SCANNER
        });
        vm.runInContext(vmSrc, vmCtx, { filename: 'sf-credit-leak-scanner.vm.js' });
        vmCtx.runSfReadOnlyQuery = (_org, soql) => mockedQueryHandler(soql);
        const { scanLiveOrg: vmScanLiveOrg, analyzeInventory: vmAnalyzeInventory, loadRateCard: vmLoadRateCard } = vmCtx.__exports;

        const runVmOrgTriggerUsd = (trigName, trigBody, rcFile) => {
            mockedQueryHandler = (soql) => {
                if (soql.includes('FROM ApexTrigger')) {
                    return { ok: true, records: [{ Name: trigName, TableEnumOrId: 'Case', Status: 'Active', Body: trigBody }] };
                }
                return { ok: true, records: [] };
            };
            const inv = vmScanLiveOrg('mock-org');
            const rc = vmLoadRateCard(rcFile);
            return vmAnalyzeInventory(inv, rc).totalMonthlyMarginalCashUsd;
        };

        assert.equal(runVmOrgTriggerUsd('Demo', promptTrigBody, p20File), 725, 'scanLiveOrg prompt trigger @ prompt=20 = USD 725');
        assert.equal(runVmOrgTriggerUsd('Demo', promptTrigBody, p40File), 1450, 'scanLiveOrg prompt trigger @ prompt=40 = USD 1,450 (full parity with local)');
        assert.equal(runVmOrgTriggerUsd('DemoCtrl', nonPromptTrigBody, p20File), 725, 'scanLiveOrg non-prompt trigger @ prompt=20 = USD 725');
        assert.equal(runVmOrgTriggerUsd('DemoCtrl', nonPromptTrigBody, p40File), 725, 'scanLiveOrg non-prompt trigger @ prompt=40 = USD 725 (control parity)');

        // Live-org REPLACE DataStream parity
        mockedQueryHandler = (soql) => {
            if (soql.includes('FROM DataStream')) {
                return { ok: true, records: [{ Id: 'ds1', Name: 'Aggressive_Stream', RefreshFrequency: 'EVERY_15_MINUTES', RefreshMode: 'REPLACE', Status: 'Active' }] };
            }
            return { ok: true, records: [] };
        };
        const liveReplaceInv = vmScanLiveOrg('mock-org');
        const liveReplaceAnalysis = vmAnalyzeInventory(liveReplaceInv, vmLoadRateCard(ds360File));
        assert.equal(liveReplaceAnalysis.totalMonthlyMarginalCashUsd, 5184, 'scanLiveOrg EVERY_15_MINUTES REPLACE DataStream MUST equal USD 5,184');

        // MW-16 & MW-17 REV-0011 regressions:
        // (1) HOURLY missing mode -> Scanner null AND CI null/WARN; HOURLY REPLACE -> HOURLY missing mode -> null delta, 0 RESOLVED, WARN (NEVER -USD 1,296 / PASS!)
        const makeCustomDsDir = (suffix, freqTag, modeTag) => {
            const d = path.join(tmpBase, `mw17-rev11-${suffix}`);
            fs.mkdirSync(path.join(d, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(d, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  ${freqTag}\n  ${modeTag}\n</DataStream>\n`,
                'utf8'
            );
            return d;
        };
        const dsHourlyReplaceDir = makeCustomDsDir('hourly-replace', '<refreshFrequency>HOURLY</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');
        const dsHourlyMissingDir = makeCustomDsDir('hourly-missing', '<refreshFrequency>HOURLY</refreshFrequency>', '');
        const dsIngestReplaceDir = makeCustomDsDir('ingest-replace', '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', '<ingestMode>REPLACE</ingestMode>');

        const rHourlyMissing = runBothDs(dsHourlyMissingDir, 'hourly-missing');
        assert.equal(rHourlyMissing.scan.estimatedMonthlyCredits, null, 'HOURLY missing mode scanner credits must be null');
        assert.equal(rHourlyMissing.scan.estimatedMonthlyMarginalCashUsd, null, 'HOURLY missing mode scanner USD must be null');
        assert.equal(rHourlyMissing.diff.summary.netMonthlyDeltaCredits, null, 'HOURLY missing mode CI credits must be null (parity with scanner)');
        assert.equal(rHourlyMissing.diff.summary.verdict, 'WARN', 'HOURLY missing mode CI verdict must be WARN');
        assert.equal(rHourlyMissing.diff.summary.hasUnquantifiedFindings, true, 'HOURLY missing mode CI must flag hasUnquantifiedFindings');

        // Direction A: HOURLY REPLACE -> HOURLY missing mode (MUST NOT claim -259,200 cr / -USD 1,296 savings or 1 RESOLVED!)
        const dirAJson = path.join(tmpBase, 'mw16-rev11-hourly-replace-to-missing.json');
        const dirAEnf = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsHourlyReplaceDir, '--after-dir', dsHourlyMissingDir, '--rate-card', ds360File, '--mode', 'enforce', '--strict', '--json', dirAJson],
            { encoding: 'utf8' }
        );
        const dirARep = JSON.parse(fs.readFileSync(dirAJson, 'utf8'));
        assert.equal(dirARep.summary.netMonthlyDeltaCredits, null, 'HOURLY REPLACE -> missing mode delta must be null (never -259,200)');
        assert.equal(dirARep.summary.netMonthlyMarginalCashDeltaUsd, null, 'HOURLY REPLACE -> missing mode USD delta must be null (never -1,296)');
        assert.equal(dirARep.summary.resolvedFindingsCount, 0, 'Missing mode must NEVER mark finding RESOLVED');
        assert.equal(dirARep.summary.verdict, 'WARN', 'HOURLY REPLACE -> missing mode verdict must be WARN (never PASS)');
        assert.equal(dirARep.summary.hasUnquantifiedFindings, true);
        assert.equal(dirAEnf.status, 1, '--mode enforce --strict must fail on unquantified WARN');

        // Direction B: 15m missing mode -> 15m REPLACE (MUST keep delta null AND preserve final BLOCK verdict — NEVER Safe to Deploy!)
        const dirBJson = path.join(tmpBase, 'mw16-rev11-missing-to-replace.json');
        const dirBAdv = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsMissingDir, '--after-dir', dsReplaceDir, '--rate-card', ds360File, '--json', dirBJson],
            { encoding: 'utf8' }
        );
        assert.equal(dirBAdv.status, 0, 'advisory mode exits 0');
        const dirBRep = JSON.parse(fs.readFileSync(dirBJson, 'utf8'));
        assert.equal(dirBRep.summary.netMonthlyDeltaCredits, null, '15m missing -> REPLACE delta must remain null (no invented delta)');
        assert.equal(dirBRep.summary.verdict, 'BLOCK', '15m missing -> REPLACE MUST preserve final BLOCK risk (never PASS / Safe to Deploy)');
        assert.equal(dirBRep.summary.blockCount, 1, '15m missing -> REPLACE MUST keep 1 active BLOCK finding');
        assert.equal(dirBRep.summary.hasUnquantifiedFindings, true);
        const dirBEnf = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsMissingDir, '--after-dir', dsReplaceDir, '--rate-card', ds360File, '--mode', 'enforce'],
            { encoding: 'utf8' }
        );
        assert.equal(dirBEnf.status, 1, '--mode enforce on 15m missing -> REPLACE MUST exit 1');

        // (2) ingestMode=REPLACE tag parity across Scanner AND CI Diff
        const rIngest = runBothDs(dsIngestReplaceDir, 'ingest-replace');
        assert.equal(rIngest.scan.estimatedMonthlyMarginalCashUsd, 5184, 'ingestMode=REPLACE EVERY_15_MINUTES scanner = USD 5,184');
        assert.equal(rIngest.diff.summary.netMonthlyMarginalCashDeltaUsd, 5184, 'ingestMode=REPLACE diff = USD 5,184 (parity with scanner)');
        assert.equal(rIngest.diff.summary.verdict, 'BLOCK', 'ingestMode=REPLACE diff verdict = BLOCK');

        // (3) VM scanLiveOrg single unknown-mode DataStream with empty other queries (FIN-003 + FIN-005 unpriced control gaps)
        //     MUST yield totalMonthlyCredits=null & totalMonthlyMarginalCashUsd=null (NEVER USD 0 partial!)
        mockedQueryHandler = (soql) => {
            if (soql.includes('FROM DataStream')) {
                return { ok: true, records: [{ Id: 'dsUnk', Name: 'UnkModeStream', RefreshFrequency: 'HOURLY', RefreshMode: null, Status: 'Active' }] };
            }
            return { ok: true, records: [] };
        };
        const liveUnkInv = vmScanLiveOrg('mock-org');
        const liveUnkAnalysis = vmAnalyzeInventory(liveUnkInv, vmLoadRateCard(ds360File));
        assert.equal(liveUnkAnalysis.totalMonthlyCredits, null, 'scanLiveOrg single unknown-mode stream total credits must be null (FIN-003/FIN-005 unpriced gaps must not count as quantified)');
        assert.equal(liveUnkAnalysis.totalMonthlyMarginalCashUsd, null, 'scanLiveOrg single unknown-mode stream total USD must be null (NEVER USD 0 partial)');
        assert.equal(liveUnkAnalysis.totalsPartial, false, 'scanLiveOrg single unknown-mode stream totalsPartial must be false');

        // MW-16 REV-0012 regressions: Missing or invalid <refreshFrequency> with <refreshMode>REPLACE</refreshMode>
        // MUST NEVER yield 0 runs / PASS / 1 RESOLVED / -USD 1,296 savings; must yield null delta, WARN, 0 RESOLVED in BOTH directions,
        // while real file deletion STILL yields negative savings (-USD 1,296) and 1 RESOLVED!
        const dsMissingFreqReplaceDir = makeCustomDsDir('missing-freq-replace', '', '<refreshMode>REPLACE</refreshMode>');
        const dsInvalidFreqReplaceDir = makeCustomDsDir('invalid-freq-replace', '<refreshFrequency>CUSTOM_CRON</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');
        const emptyDeletedAfterDir = path.join(tmpBase, 'mw16-rev12-deleted-after');
        fs.mkdirSync(emptyDeletedAfterDir, { recursive: true });

        // (A) HOURLY REPLACE -> missing <refreshFrequency> + REPLACE (exact REV-0012 repro!)
        const mfAJson = path.join(tmpBase, 'mw16-rev12-hourly-to-missing-freq.json');
        const mfAEnf = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsHourlyReplaceDir, '--after-dir', dsMissingFreqReplaceDir, '--rate-card', ds360File, '--mode', 'enforce', '--strict', '--json', mfAJson],
            { encoding: 'utf8' }
        );
        const mfARep = JSON.parse(fs.readFileSync(mfAJson, 'utf8'));
        assert.equal(mfARep.summary.netMonthlyDeltaCredits, null, 'HOURLY REPLACE -> missing freq delta must be null (NEVER -259,200)');
        assert.equal(mfARep.summary.netMonthlyMarginalCashDeltaUsd, null, 'HOURLY REPLACE -> missing freq USD must be null (NEVER -USD 1,296)');
        assert.equal(mfARep.summary.resolvedFindingsCount, 0, 'Missing freq must NEVER mark finding RESOLVED');
        assert.equal(mfARep.summary.verdict, 'WARN', 'HOURLY REPLACE -> missing freq verdict must be WARN (NEVER PASS)');
        assert.equal(mfARep.summary.hasUnquantifiedFindings, true);
        assert.equal(mfAEnf.status, 1, '--mode enforce --strict must exit 1 on missing freq WARN');

        // (B) Reverse: missing <refreshFrequency> + REPLACE -> HOURLY REPLACE
        const mfBJson = path.join(tmpBase, 'mw16-rev12-missing-freq-to-hourly.json');
        const mfBEnf = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsMissingFreqReplaceDir, '--after-dir', dsHourlyReplaceDir, '--rate-card', ds360File, '--mode', 'enforce', '--json', mfBJson],
            { encoding: 'utf8' }
        );
        const mfBRep = JSON.parse(fs.readFileSync(mfBJson, 'utf8'));
        assert.equal(mfBRep.summary.netMonthlyDeltaCredits, null, 'missing freq -> HOURLY REPLACE delta must be null');
        assert.equal(mfBRep.summary.verdict, 'BLOCK', 'missing freq -> HOURLY REPLACE must preserve final BLOCK verdict');
        assert.equal(mfBRep.summary.blockCount, 1);
        assert.equal(mfBRep.summary.hasUnquantifiedFindings, true);
        assert.equal(mfBEnf.status, 1, '--mode enforce must exit 1 on missing freq -> HOURLY REPLACE BLOCK');

        // (C) Invalid <refreshFrequency>CUSTOM_CRON</refreshFrequency> + REPLACE
        const mfCJson = path.join(tmpBase, 'mw16-rev12-hourly-to-invalid-freq.json');
        spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsHourlyReplaceDir, '--after-dir', dsInvalidFreqReplaceDir, '--rate-card', ds360File, '--json', mfCJson],
            { encoding: 'utf8' }
        );
        const mfCRep = JSON.parse(fs.readFileSync(mfCJson, 'utf8'));
        assert.equal(mfCRep.summary.netMonthlyDeltaCredits, null, 'HOURLY REPLACE -> invalid freq delta must be null');
        assert.equal(mfCRep.summary.resolvedFindingsCount, 0, 'Invalid freq must NEVER mark finding RESOLVED');
        assert.equal(mfCRep.summary.verdict, 'WARN');

        // (D) Real file deletion control (HOURLY REPLACE deleted -> MUST still preserve -USD 1,296 savings & 1 RESOLVED!)
        const mfDelJson = path.join(tmpBase, 'mw16-rev12-hourly-deleted.json');
        const mfDelRes = spawnSync(
            process.execPath,
            [CREDIT_DIFF, '--before-dir', dsHourlyReplaceDir, '--after-dir', emptyDeletedAfterDir, '--rate-card', ds360File, '--mode', 'enforce', '--strict', '--json', mfDelJson],
            { encoding: 'utf8' }
        );
        const mfDelRep = JSON.parse(fs.readFileSync(mfDelJson, 'utf8'));
        assert.equal(mfDelRes.status, 0, 'Real file deletion must pass cleanly');
        assert.equal(mfDelRep.summary.verdict, 'PASS');
        assert.equal(mfDelRep.summary.resolvedFindingsCount, 1, 'Real file deletion must report 1 RESOLVED');
        assert.equal(mfDelRep.summary.netMonthlyDeltaCredits, -259200, 'Real file deletion must report -259,200 cr');
        assert.equal(mfDelRep.summary.netMonthlyMarginalCashDeltaUsd, -1296, 'Real file deletion must report -USD 1,296');

        // MW-17 REV-0012 FULL 51-COMBINATION PARITY MATRIX (17 frequency strings x 3 modes: UPSERT 3cr, REPLACE 360cr, missing)
        // Verified identically across Local Scanner, VM scanLiveOrg, and CI Credit-Diff (ZERO synonym or local/live drift)!
        const rc51File = path.join(tmpBase, 'rc-mw17-51combo.json');
        fs.writeFileSync(
            rc51File,
            JSON.stringify({ ...nullParityBase, datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 3 }),
            'utf8'
        );
        const rc51Loaded = vmLoadRateCard(rc51File);
        const canonicalFreqGroups = [
            { canonical: 'REAL_TIME', aliases: ['REALTIME', 'REAL_TIME'], aggressive: true, runsPerMonth: 43200 },
            { canonical: 'EVERY_5_MINUTES', aliases: ['5_MIN', 'EVERY_5_MINUTES', 'FIVE_MINUTES'], aggressive: true, runsPerMonth: 8640 },
            { canonical: 'EVERY_15_MINUTES', aliases: ['15_MIN', 'EVERY_15_MINUTES', 'FIFTEEN_MINUTES'], aggressive: true, runsPerMonth: 2880 },
            { canonical: 'EVERY_30_MINUTES', aliases: ['30_MIN', 'EVERY_30_MINUTES', 'THIRTY_MINUTES'], aggressive: true, runsPerMonth: 1440 },
            { canonical: 'HOURLY', aliases: ['HOURLY', 'EVERY_HOUR', 'ONE_HOUR'], aggressive: true, runsPerMonth: 720 },
            { canonical: 'DAILY', aliases: ['DAILY', 'EVERY_DAY'], aggressive: false, runsPerMonth: 30 },
            { canonical: 'WEEKLY', aliases: ['WEEKLY'], aggressive: false, runsPerMonth: 4 }
        ];
        const modes51 = ['UPSERT', 'REPLACE', null];
        let totalCombosChecked = 0;

        for (const group of canonicalFreqGroups) {
            for (const modeVal of modes51) {
                const baselineKey = `${group.canonical}|${modeVal || 'MISSING'}`;
                let baselineLocalUsd;
                let baselineLiveUsd;
                let baselineDiffCredits;
                let baselineDiffVerdict;

                for (let idx = 0; idx < group.aliases.length; idx += 1) {
                    const alias = group.aliases[idx];
                    totalCombosChecked += 1;
                    const cDir = makeCustomDsDir(
                        `c51-${alias}-${modeVal || 'none'}`.toLowerCase(),
                        `<refreshFrequency>${alias}</refreshFrequency>`,
                        modeVal ? `<refreshMode>${modeVal}</refreshMode>` : ''
                    );
                    // 1) Local Scanner via VM scanLocalProject (exact CLI parser & analyzer)
                    const locAnalysis = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(cDir), rc51Loaded);
                    // 2) Live Org Scanner via VM scanLiveOrg
                    mockedQueryHandler = (soql) => {
                        if (soql.includes('FROM DataStream')) {
                            return { ok: true, records: [{ Id: 'ds51', Name: 'Aggressive_Stream', RefreshFrequency: alias, RefreshMode: modeVal, Status: 'Active' }] };
                        }
                        return { ok: true, records: [] };
                    };
                    const liveAnalysis = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
                    // 3) CI Credit-Diff
                    const d51Json = path.join(tmpBase, `c51-diff-${alias}-${modeVal || 'none'}.json`);
                    spawnSync(process.execPath, [CREDIT_DIFF, '--dir', cDir, '--rate-card', rc51File, '--json', d51Json], { encoding: 'utf8' });
                    const d51Rep = JSON.parse(fs.readFileSync(d51Json, 'utf8'));

                    // Exact local === live parity on EVERY SINGLE ONE of the 51 combos!
                    assert.equal(
                        locAnalysis.totalMonthlyMarginalCashUsd,
                        liveAnalysis.totalMonthlyMarginalCashUsd,
                        `51-combo local vs live mismatch for ${alias}/${modeVal || 'MISSING'}`
                    );
                    // Expected schedule-driven scanner values + exact scheduledMonthlyCredits parity across Local, Live, AND CI (MW-17 REV-0015)
                    const expectedScheduledCredits =
                        modeVal === null
                            ? null
                            : modeVal === 'REPLACE'
                              ? group.runsPerMonth * 360
                              : group.runsPerMonth * 3;
                    assert.equal(
                        locAnalysis.scheduledMonthlyCredits,
                        expectedScheduledCredits,
                        `51-combo local scheduledMonthlyCredits for ${alias}/${modeVal || 'MISSING'} must equal ${expectedScheduledCredits}`
                    );
                    assert.equal(
                        liveAnalysis.scheduledMonthlyCredits,
                        expectedScheduledCredits,
                        `51-combo live scheduledMonthlyCredits for ${alias}/${modeVal || 'MISSING'} must equal ${expectedScheduledCredits}`
                    );
                    assert.equal(
                        d51Rep.summary.scheduledMonthlyCredits,
                        expectedScheduledCredits,
                        `51-combo CI scheduledMonthlyCredits for ${alias}/${modeVal || 'MISSING'} must equal ${expectedScheduledCredits}`
                    );
                    if (modeVal === 'REPLACE') {
                        const expectedReplaceUsd = Number((group.runsPerMonth * 360 * 0.005).toFixed(2));
                        assert.equal(
                            Number(locAnalysis.totalMonthlyMarginalCashUsd.toFixed(2)),
                            expectedReplaceUsd,
                            `${alias}/REPLACE scanner must equal schedule USD ${expectedReplaceUsd}`
                        );
                    } else if (modeVal === 'UPSERT') {
                        const expectedUpsertUsd = group.aggressive ? Number((group.runsPerMonth * 3 * 0.005).toFixed(2)) : 0;
                        assert.equal(
                            Number(locAnalysis.totalMonthlyMarginalCashUsd.toFixed(2)),
                            expectedUpsertUsd,
                            `${alias}/UPSERT scanner must equal avoidable-leak USD ${expectedUpsertUsd}`
                        );
                    } else {
                        assert.equal(
                            locAnalysis.totalMonthlyMarginalCashUsd,
                            null,
                            `${alias}/MISSING scanner must equal null (unquantified mode — NEVER verified USD 0)`
                        );
                    }

                    // Exact synonym equivalence across ALL aliases in this canonical bucket (Local, Live, and CI Diff)
                    if (idx === 0) {
                        baselineLocalUsd = locAnalysis.totalMonthlyMarginalCashUsd;
                        baselineLiveUsd = liveAnalysis.totalMonthlyMarginalCashUsd;
                        baselineDiffCredits = d51Rep.summary.netMonthlyDeltaCredits;
                        baselineDiffVerdict = d51Rep.summary.verdict;
                    } else {
                        assert.equal(locAnalysis.totalMonthlyMarginalCashUsd, baselineLocalUsd, `Synonym local drift: ${alias} vs ${baselineKey}`);
                        assert.equal(liveAnalysis.totalMonthlyMarginalCashUsd, baselineLiveUsd, `Synonym live drift: ${alias} vs ${baselineKey}`);
                        assert.equal(d51Rep.summary.netMonthlyDeltaCredits, baselineDiffCredits, `Synonym diff credits drift: ${alias} vs ${baselineKey}`);
                        assert.equal(d51Rep.summary.verdict, baselineDiffVerdict, `Synonym diff verdict drift: ${alias} vs ${baselineKey}`);
                    }
                }
            }
        }
        assert.equal(totalCombosChecked, 51, 'All 17 frequencies x 3 modes = 51 combinations must be verified');

        // MW-16 & MW-17 REV-0013 regressions:
        // (1) Valid non-alert schedule transitions in CI Diff MUST compute true before-vs-after scheduled deltas in BOTH directions!
        //     HOURLY(720)->DAILY(30) REPLACE @360cr = -248,400 cr (-USD 1,242), DAILY->HOURLY = +248,400 cr (+USD 1,242),
        //     DAILY(30)->WEEKLY(4) = -9,360 cr (-USD 46.80), WEEKLY->DAILY = +9,360 cr (+USD 46.80)!
        const dsDailyReplaceDir = makeCustomDsDir('rev13-daily-replace', '<refreshFrequency>DAILY</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');
        const dsWeeklyReplaceDir = makeCustomDsDir('rev13-weekly-replace', '<refreshFrequency>WEEKLY</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');
        const dsMonthlyReplaceDir = makeCustomDsDir('rev13-monthly-replace', '<refreshFrequency>MONTHLY</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');
        const dsNoneReplaceDir = makeCustomDsDir('rev13-none-replace', '<refreshFrequency>NONE</refreshFrequency>', '<refreshMode>REPLACE</refreshMode>');

        const runPairDiff = (beforeDir, afterDir, tag, extraArgs = []) => {
            const outJ = path.join(tmpBase, `mw16-rev13-${tag}.json`);
            const res = spawnSync(
                process.execPath,
                [CREDIT_DIFF, '--before-dir', beforeDir, '--after-dir', afterDir, '--rate-card', ds360File, ...extraArgs, '--json', outJ],
                { encoding: 'utf8' }
            );
            return { status: res.status, rep: JSON.parse(fs.readFileSync(outJ, 'utf8')) };
        };

        const h2d = runPairDiff(dsHourlyReplaceDir, dsDailyReplaceDir, 'h2d', ['--mode', 'enforce', '--strict']);
        assert.equal(h2d.status, 0, 'HOURLY->DAILY REPLACE enforce --strict must PASS');
        assert.equal(h2d.rep.summary.verdict, 'PASS');
        assert.equal(h2d.rep.summary.resolvedFindingsCount, 1);
        assert.equal(h2d.rep.summary.netMonthlyDeltaCredits, -248400, 'HOURLY->DAILY delta must be (30-720)*360 = -248,400 cr (NOT -259,200)');
        assert.equal(h2d.rep.summary.netMonthlyMarginalCashDeltaUsd, -1242, 'HOURLY->DAILY USD delta must be -USD 1,242 (NOT -1,296)');

        const d2h = runPairDiff(dsDailyReplaceDir, dsHourlyReplaceDir, 'd2h', ['--mode', 'enforce']);
        assert.equal(d2h.status, 1, 'DAILY->HOURLY REPLACE enforce must BLOCK');
        assert.equal(d2h.rep.summary.verdict, 'BLOCK');
        assert.equal(d2h.rep.summary.netMonthlyDeltaCredits, 248400, 'DAILY->HOURLY delta must be +248,400 cr');
        assert.equal(d2h.rep.summary.netMonthlyMarginalCashDeltaUsd, 1242, 'DAILY->HOURLY USD delta must be +USD 1,242 (NOT +1,296)');

        const d2w = runPairDiff(dsDailyReplaceDir, dsWeeklyReplaceDir, 'd2w', ['--mode', 'enforce', '--strict']);
        assert.equal(d2w.status, 0, 'DAILY->WEEKLY REPLACE must PASS');
        assert.equal(d2w.rep.summary.netMonthlyDeltaCredits, -9360, 'DAILY->WEEKLY delta must be (4-30)*360 = -9,360 cr');
        assert.equal(Number(d2w.rep.summary.netMonthlyMarginalCashDeltaUsd.toFixed(2)), -46.8, 'DAILY->WEEKLY USD delta must be -USD 46.80 (NOT 0)');

        const w2d = runPairDiff(dsWeeklyReplaceDir, dsDailyReplaceDir, 'w2d', ['--mode', 'enforce', '--strict']);
        assert.equal(w2d.status, 0, 'WEEKLY->DAILY REPLACE below threshold must PASS');
        assert.equal(w2d.rep.summary.netMonthlyDeltaCredits, 9360, 'WEEKLY->DAILY delta must be +9,360 cr');
        assert.equal(Number(w2d.rep.summary.netMonthlyMarginalCashDeltaUsd.toFixed(2)), 46.8, 'WEEKLY->DAILY USD delta must be +USD 46.80');

        // (2) MW-17 REV-0013: Exact Scanner schedule calendar verification across HOURLY, DAILY, WEEKLY, MONTHLY, and NONE
        //     in BOTH local files AND VM scanLiveOrg! (USD 1,296 / 54 / 7.20 / 1.80; NONE -> 0 scheduled + unknown manual!)
        const ds360Loaded = vmLoadRateCard(ds360File);
        const calChecks = [
            { freq: 'HOURLY', dir: dsHourlyReplaceDir, expectedUsd: 1296, expectedCredits: 259200 },
            { freq: 'DAILY', dir: dsDailyReplaceDir, expectedUsd: 54, expectedCredits: 10800 },
            { freq: 'WEEKLY', dir: dsWeeklyReplaceDir, expectedUsd: 7.2, expectedCredits: 1440 },
            { freq: 'MONTHLY', dir: dsMonthlyReplaceDir, expectedUsd: 1.8, expectedCredits: 360 }
        ];
        for (const ck of calChecks) {
            const locA = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(ck.dir), ds360Loaded);
            mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
                ? { ok: true, records: [{ Id: `ds-${ck.freq}`, Name: 'Aggressive_Stream', RefreshFrequency: ck.freq, RefreshMode: 'REPLACE', Status: 'Active' }] }
                : { ok: true, records: [] };
            const liveA = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), ds360Loaded);
            const locFin4 = locA.findings.find((f) => f.id === 'FIN-004');
            assert.equal(locA.totalMonthlyCredits, ck.expectedCredits, `Local ${ck.freq} REPLACE credits = ${ck.expectedCredits}`);
            assert.equal(Number(locA.totalMonthlyMarginalCashUsd.toFixed(2)), ck.expectedUsd, `Local ${ck.freq} REPLACE USD = ${ck.expectedUsd}`);
            assert.equal(liveA.totalMonthlyCredits, ck.expectedCredits, `Live ${ck.freq} REPLACE credits = ${ck.expectedCredits}`);
            assert.equal(Number(liveA.totalMonthlyMarginalCashUsd.toFixed(2)), ck.expectedUsd, `Live ${ck.freq} REPLACE USD = ${ck.expectedUsd}`);
            assert.equal(locFin4.per1kRunsReferenceCredits, 360000, `${ck.freq} must separate per-1k reference (360,000 cr) from monthly`);
            assert.equal(locFin4.per1kRunsReferenceUsd, 1800, `${ck.freq} must separate per-1k reference (USD 1,800) from monthly`);
        }

        // NONE (manual/on-demand) -> MUST distinguish 0 scheduled vs unknown manual volume (NEVER USD 1,800/mo!)
        const locNone = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(dsNoneReplaceDir), ds360Loaded);
        mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
            ? { ok: true, records: [{ Id: 'ds-NONE', Name: 'Aggressive_Stream', RefreshFrequency: 'NONE', RefreshMode: 'REPLACE', Status: 'Active' }] }
            : { ok: true, records: [] };
        const liveNone = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), ds360Loaded);
        for (const [tag, res] of [['local', locNone], ['live', liveNone]]) {
            const fin4 = res.findings.find((f) => f.id === 'FIN-004');
            assert.equal(res.totalMonthlyCredits, null, `${tag} NONE REPLACE totalMonthlyCredits must be null (manual volume unknown, NEVER 360,000)`);
            assert.equal(res.totalMonthlyMarginalCashUsd, null, `${tag} NONE REPLACE totalMonthlyUsd must be null (NEVER USD 1,800)`);
            assert.equal(fin4.scheduledMonthlyCredits, 0, `${tag} NONE REPLACE scheduledMonthlyCredits must equal 0`);
            assert.equal(fin4.scheduledMonthlyMarginalCashUsd, 0, `${tag} NONE REPLACE scheduledMonthlyUsd must equal 0`);
            assert.equal(fin4.manualUsageStatus, 'MANUAL_ON_DEMAND_VOLUME_UNKNOWN', `${tag} NONE REPLACE must declare manual volume unknown`);
            assert.equal(fin4.per1kRunsReferenceCredits, 360000, `${tag} NONE REPLACE per-1k reference stays 360,000 cr`);
            assert.equal(fin4.per1kRunsReferenceUsd, 1800, `${tag} NONE REPLACE per-1k reference stays USD 1,800`);
            assert.equal(res.rateCardUsage.appliedParameters.includes('datastreamFullRefreshCreditsPerRun'), false, `${tag} NONE REPLACE must NOT claim datastreamFullRefreshCreditsPerRun drove a monthly estimate`);
        }

        // MW-17 REV-0014 regressions:
        // (1) DAILY, WEEKLY, MONTHLY without <refreshMode> MUST emit FIN-004 with null credits/USD, null scheduledMonthlyCredits,
        //     quantificationStatus='UNQUANTIFIED', and appliedParameters=[] across Local Scanner, VM scanLiveOrg, and CI Diff!
        // (2) NONE with UPSERT, REPLACE, and missing <refreshMode> MUST all preserve manualOnDemandDataStreamCount=1,
        //     scheduledMonthlyCredits=0, totalMonthlyCredits=null, quantificationStatus='SCHEDULED_ZERO_MANUAL_UNKNOWN', appliedParameters=[]!
        // (3) Mixtures with quantified streams (HOURLY+REPLACE + DAILY-missing, HOURLY+REPLACE + NONE+UPSERT, HOURLY+REPLACE + NONE-missing)
        //     MUST distinguish partial subtotal (259,200 cr / USD 1,296, totalsPartial=true) from complete totals and scheduled-zero!
        const rev14Cases = [
            { tag: 'daily-missing', freq: 'DAILY', mode: null, expectManual: 0, expectSched: null, expectStatus: 'UNQUANTIFIED', expectPer1k: null },
            { tag: 'weekly-missing', freq: 'WEEKLY', mode: null, expectManual: 0, expectSched: null, expectStatus: 'UNQUANTIFIED', expectPer1k: null },
            { tag: 'monthly-missing', freq: 'MONTHLY', mode: null, expectManual: 0, expectSched: null, expectStatus: 'UNQUANTIFIED', expectPer1k: null },
            { tag: 'none-upsert', freq: 'NONE', mode: 'UPSERT', expectManual: 1, expectSched: 0, expectStatus: 'SCHEDULED_ZERO_MANUAL_UNKNOWN', expectPer1k: 3000 },
            { tag: 'none-replace', freq: 'NONE', mode: 'REPLACE', expectManual: 1, expectSched: 0, expectStatus: 'SCHEDULED_ZERO_MANUAL_UNKNOWN', expectPer1k: 360000 },
            { tag: 'none-missing', freq: 'NONE', mode: null, expectManual: 1, expectSched: 0, expectStatus: 'SCHEDULED_ZERO_MANUAL_UNKNOWN', expectPer1k: null }
        ];
        for (const tc of rev14Cases) {
            const cDir = makeCustomDsDir(
                `rev14-${tc.tag}`,
                `<refreshFrequency>${tc.freq}</refreshFrequency>`,
                tc.mode ? `<refreshMode>${tc.mode}</refreshMode>` : ''
            );
            const locA = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(cDir), rc51Loaded);
            mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
                ? { ok: true, records: [{ Id: `ds-${tc.tag}`, Name: 'Aggressive_Stream', RefreshFrequency: tc.freq, RefreshMode: tc.mode, Status: 'Active' }] }
                : { ok: true, records: [] };
            const liveA = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
            for (const [route, res] of [['local', locA], ['live', liveA]]) {
                const fin4 = res.findings.find((f) => f.id === 'FIN-004');
                assert.equal(fin4.status, 'DETECTED', `REV-0014 ${route} ${tc.tag} must emit DETECTED FIN-004 (never PASS / USD 0)`);
                assert.equal(res.totalMonthlyCredits, null, `REV-0014 ${route} ${tc.tag} totalMonthlyCredits must be null`);
                assert.equal(res.totalMonthlyMarginalCashUsd, null, `REV-0014 ${route} ${tc.tag} totalMonthlyUsd must be null`);
                assert.equal(res.scheduledMonthlyCredits, tc.expectSched, `REV-0014 ${route} ${tc.tag} scheduledMonthlyCredits`);
                assert.equal(res.manualOnDemandDataStreamCount, tc.expectManual, `REV-0014 ${route} ${tc.tag} manualOnDemandDataStreamCount`);
                assert.equal(res.quantificationStatus, tc.expectStatus, `REV-0014 ${route} ${tc.tag} quantificationStatus`);
                assert.equal(res.totalsPartial, false, `REV-0014 ${route} ${tc.tag} totalsPartial must be false`);
                assert.equal(fin4.per1kRunsReferenceCredits, tc.expectPer1k, `REV-0014 ${route} ${tc.tag} per1kRunsReferenceCredits`);
                assert.equal(res.rateCardUsage.appliedParameters.length, 0, `REV-0014 ${route} ${tc.tag} appliedParameters must be []`);
            }
            const dJson = path.join(tmpBase, `rev14-diff-${tc.tag}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', cDir, '--rate-card', rc51File, '--json', dJson], { encoding: 'utf8' });
            const dRep = JSON.parse(fs.readFileSync(dJson, 'utf8'));
            assert.equal(dRep.summary.verdict, 'WARN', `REV-0014 CI ${tc.tag} verdict must be WARN`);
            assert.equal(dRep.summary.netMonthlyDeltaCredits, null, `REV-0014 CI ${tc.tag} netMonthlyDeltaCredits must be null`);
            assert.equal(dRep.summary.netMonthlyMarginalCashDeltaUsd, null, `REV-0014 CI ${tc.tag} netMonthlyMarginalCashDeltaUsd must be null`);
            assert.equal(dRep.summary.scheduledMonthlyCredits, tc.expectSched, `REV-0014 CI ${tc.tag} scheduledMonthlyCredits`);
            assert.equal(dRep.summary.quantificationStatus, tc.expectStatus, `REV-0014 CI ${tc.tag} quantificationStatus`);
        }

        // Mixed quantified (HOURLY+REPLACE = 259,200 cr / USD 1,296) + unquantified/manual stream across Local, Live, and CI
        const mixSpecs = [
            { tag: 'mix-daily-missing', extraFreq: 'DAILY', extraMode: null, expectManual: 0, expectSched: null },
            { tag: 'mix-none-upsert', extraFreq: 'NONE', extraMode: 'UPSERT', expectManual: 1, expectSched: 259200 },
            { tag: 'mix-none-missing', extraFreq: 'NONE', extraMode: null, expectManual: 1, expectSched: 259200 }
        ];
        for (const ms of mixSpecs) {
            const mDir = path.join(tmpBase, `rev14-${ms.tag}`);
            fs.mkdirSync(path.join(mDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(mDir, 'dataStreams', 'Hourly_Replace.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>HOURLY</refreshFrequency>\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            fs.writeFileSync(
                path.join(mDir, 'dataStreams', 'Extra_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${ms.extraFreq}</refreshFrequency>\n  ${ms.extraMode ? `<refreshMode>${ms.extraMode}</refreshMode>` : ''}\n</DataStream>\n`,
                'utf8'
            );
            const locMix = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(mDir), rc51Loaded);
            mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
                ? {
                      ok: true,
                      records: [
                          { Id: 'ds-hr', Name: 'Hourly_Replace', RefreshFrequency: 'HOURLY', RefreshMode: 'REPLACE', Status: 'Active' },
                          { Id: 'ds-ex', Name: 'Extra_Stream', RefreshFrequency: ms.extraFreq, RefreshMode: ms.extraMode, Status: 'Active' }
                      ]
                  }
                : { ok: true, records: [] };
            const liveMix = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
            for (const [route, res] of [['local', locMix], ['live', liveMix]]) {
                assert.equal(res.totalsPartial, true, `REV-0014 ${route} ${ms.tag} totalsPartial must be true`);
                assert.equal(res.quantificationStatus, 'PARTIAL_SUBTOTAL', `REV-0014 ${route} ${ms.tag} must be PARTIAL_SUBTOTAL`);
                assert.equal(res.quantifiedSubtotalMonthlyCredits, 259200, `REV-0014 ${route} ${ms.tag} partial subtotal credits = 259,200`);
                assert.equal(res.quantifiedSubtotalMonthlyMarginalCashUsd, 1296, `REV-0014 ${route} ${ms.tag} partial subtotal USD = 1,296`);
                assert.equal(res.scheduledMonthlyCredits, ms.expectSched, `REV-0014 ${route} ${ms.tag} scheduledMonthlyCredits`);
                assert.equal(res.manualOnDemandDataStreamCount, ms.expectManual, `REV-0014 ${route} ${ms.tag} manualOnDemandDataStreamCount`);
                assert.equal(res.unquantifiedDataStreamCount, 1, `REV-0014 ${route} ${ms.tag} unquantifiedDataStreamCount = 1`);
            }
            const dMixJson = path.join(tmpBase, `rev14-diff-${ms.tag}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', mDir, '--rate-card', rc51File, '--json', dMixJson], { encoding: 'utf8' });
            const dMixRep = JSON.parse(fs.readFileSync(dMixJson, 'utf8'));
            assert.equal(dMixRep.summary.verdict, 'BLOCK', `REV-0014 CI ${ms.tag} verdict must be BLOCK`);
            assert.equal(dMixRep.summary.totalsPartial, true, `REV-0014 CI ${ms.tag} totalsPartial must be true`);
            assert.equal(dMixRep.summary.quantificationStatus, 'PARTIAL_SUBTOTAL', `REV-0014 CI ${ms.tag} must be PARTIAL_SUBTOTAL`);
            assert.equal(dMixRep.summary.quantifiedSubtotalMonthlyDeltaCredits, 259200, `REV-0014 CI ${ms.tag} partial subtotal credits = 259,200`);
            assert.equal(dMixRep.summary.quantifiedSubtotalMonthlyDeltaUsd, 1296, `REV-0014 CI ${ms.tag} partial subtotal USD = 1,296`);
            assert.equal(dMixRep.summary.scheduledMonthlyCredits, ms.expectSched, `REV-0014 CI ${ms.tag} scheduledMonthlyCredits`);
        }

        // MW-17 REV-0015 regressions: Routine incremental UPSERT (DAILY=90, WEEKLY=12, MONTHLY=3 cr) MUST keep 0 alerts / 0 avoidable leak
        // while reporting exact scheduledMonthlyCredits (90/12/3) identically across Local Scanner, VM scanLiveOrg, and CI Diff,
        // preserving partial subtotals (90/12/3) when combined with DAILY missing mode, and reporting 259,290 cr scheduled for HOURLY REPLACE + DAILY UPSERT!
        for (const rt of [
            { freq: 'DAILY', expectedCr: 90, expectedUsd: 0.45 },
            { freq: 'WEEKLY', expectedCr: 12, expectedUsd: 0.06 },
            { freq: 'MONTHLY', expectedCr: 3, expectedUsd: 0.015 }
        ]) {
            const rtDir = makeCustomDsDir(`rev15-${rt.freq.toLowerCase()}-upsert`, `<refreshFrequency>${rt.freq}</refreshFrequency>`, '<refreshMode>UPSERT</refreshMode>');
            const locRt = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(rtDir), rc51Loaded);
            mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
                ? { ok: true, records: [{ Id: `ds-rt-${rt.freq}`, Name: 'Routine_Stream', RefreshFrequency: rt.freq, RefreshMode: 'UPSERT', Status: 'Active' }] }
                : { ok: true, records: [] };
            const liveRt = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
            const dRtJson = path.join(tmpBase, `rev15-diff-${rt.freq.toLowerCase()}-upsert.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', rtDir, '--rate-card', rc51File, '--json', dRtJson], { encoding: 'utf8' });
            const dRtRep = JSON.parse(fs.readFileSync(dRtJson, 'utf8'));

            for (const [route, res] of [['local', locRt], ['live', liveRt]]) {
                const fin4 = res.findings.find((f) => f.id === 'FIN-004');
                assert.equal(fin4.status, 'PASS', `REV-0015 ${route} ${rt.freq}+UPSERT must keep 0 alerts (FIN-004 PASS)`);
                assert.equal(res.totalMonthlyCredits, 0, `REV-0015 ${route} ${rt.freq}+UPSERT avoidable leak stays 0`);
                assert.equal(res.scheduledMonthlyCredits, rt.expectedCr, `REV-0015 ${route} ${rt.freq}+UPSERT scheduledMonthlyCredits = ${rt.expectedCr}`);
                assert.equal(res.scheduledMonthlyMarginalCashUsd, rt.expectedUsd, `REV-0015 ${route} ${rt.freq}+UPSERT scheduled USD = ${rt.expectedUsd}`);
                assert.equal(res.quantificationStatus, 'QUANTIFIED');
            }
            assert.equal(dRtRep.summary.verdict, 'PASS', `REV-0015 CI ${rt.freq}+UPSERT verdict = PASS`);
            assert.equal(dRtRep.summary.scheduledMonthlyCredits, rt.expectedCr, `REV-0015 CI ${rt.freq}+UPSERT scheduledMonthlyCredits = ${rt.expectedCr}`);

            // Add DAILY missing mode alongside routine UPSERT -> MUST preserve 90/12/3 partial subtotal across ALL 3 routes!
            const mixRtDir = path.join(tmpBase, `rev15-mix-${rt.freq.toLowerCase()}-plus-daily-missing`);
            fs.mkdirSync(path.join(mixRtDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(mixRtDir, 'dataStreams', 'Routine_Upsert.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${rt.freq}</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            fs.writeFileSync(
                path.join(mixRtDir, 'dataStreams', 'Daily_Missing.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n</DataStream>\n`,
                'utf8'
            );
            const locMixRt = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(mixRtDir), rc51Loaded);
            mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
                ? {
                      ok: true,
                      records: [
                          { Id: 'ds-r1', Name: 'Routine_Upsert', RefreshFrequency: rt.freq, RefreshMode: 'UPSERT', Status: 'Active' },
                          { Id: 'ds-m1', Name: 'Daily_Missing', RefreshFrequency: 'DAILY', RefreshMode: null, Status: 'Active' }
                      ]
                  }
                : { ok: true, records: [] };
            const liveMixRt = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
            const dMixRtJson = path.join(tmpBase, `rev15-diff-mix-${rt.freq.toLowerCase()}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', mixRtDir, '--rate-card', rc51File, '--json', dMixRtJson], { encoding: 'utf8' });
            const dMixRtRep = JSON.parse(fs.readFileSync(dMixRtJson, 'utf8'));
            for (const [route, res] of [['local', locMixRt], ['live', liveMixRt]]) {
                assert.equal(res.totalsPartial, true, `REV-0015 ${route} ${rt.freq}+UPSERT + DAILY missing totalsPartial must be true`);
                assert.equal(res.quantificationStatus, 'PARTIAL_SUBTOTAL');
                assert.equal(res.scheduledMonthlyCredits, null, `REV-0015 ${route} ${rt.freq}+UPSERT + DAILY missing total scheduled must be null`);
                assert.equal(res.quantifiedSubtotalMonthlyCredits, rt.expectedCr, `REV-0015 ${route} ${rt.freq}+UPSERT + DAILY missing must preserve subtotal ${rt.expectedCr}`);
                assert.equal(res.quantifiedSubtotalMonthlyMarginalCashUsd, rt.expectedUsd);
            }
            assert.equal(dMixRtRep.summary.totalsPartial, true);
            assert.equal(dMixRtRep.summary.quantificationStatus, 'PARTIAL_SUBTOTAL');
            assert.equal(dMixRtRep.summary.scheduledMonthlyCredits, null);
            assert.equal(dMixRtRep.summary.quantifiedSubtotalMonthlyDeltaCredits, rt.expectedCr);
            assert.equal(dMixRtRep.summary.quantifiedSubtotalMonthlyDeltaUsd, rt.expectedUsd);
        }

        // HOURLY REPLACE (259,200 cr) + DAILY UPSERT (90 cr) -> avoidable leak = 259,200 cr, complete scheduled = 259,290 cr (exact parity with CI!)
        const hrDuDir = path.join(tmpBase, 'rev15-hourly-replace-plus-daily-upsert');
        fs.mkdirSync(path.join(hrDuDir, 'dataStreams'), { recursive: true });
        fs.writeFileSync(
            path.join(hrDuDir, 'dataStreams', 'Hourly_Replace.dataStream-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>HOURLY</refreshFrequency>\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(hrDuDir, 'dataStreams', 'Daily_Upsert.dataStream-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
            'utf8'
        );
        const locHrDu = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(hrDuDir), rc51Loaded);
        mockedQueryHandler = (soql) => soql.includes('FROM DataStream')
            ? {
                  ok: true,
                  records: [
                      { Id: 'ds-hr', Name: 'Hourly_Replace', RefreshFrequency: 'HOURLY', RefreshMode: 'REPLACE', Status: 'Active' },
                      { Id: 'ds-du', Name: 'Daily_Upsert', RefreshFrequency: 'DAILY', RefreshMode: 'UPSERT', Status: 'Active' }
                  ]
              }
            : { ok: true, records: [] };
        const liveHrDu = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), rc51Loaded);
        const dHrDuJson = path.join(tmpBase, 'rev15-diff-hr-du.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', hrDuDir, '--rate-card', rc51File, '--json', dHrDuJson], { encoding: 'utf8' });
        const dHrDuRep = JSON.parse(fs.readFileSync(dHrDuJson, 'utf8'));
        for (const [route, res] of [['local', locHrDu], ['live', liveHrDu]]) {
            assert.equal(res.totalMonthlyCredits, 259200, `REV-0015 ${route} HOURLY REPLACE + DAILY UPSERT avoidable leak = 259,200`);
            assert.equal(res.scheduledMonthlyCredits, 259290, `REV-0015 ${route} HOURLY REPLACE + DAILY UPSERT complete scheduled = 259,290`);
            assert.equal(res.scheduledMonthlyMarginalCashUsd, 1296.45);
            assert.equal(res.routineIncrementalDataStreamCredits, 90);
            assert.equal(res.totalsPartial, false);
        }
        assert.equal(dHrDuRep.summary.scheduledMonthlyCredits, 259290, 'REV-0015 CI HOURLY REPLACE + DAILY UPSERT scheduled = 259,290');
        assert.equal(dHrDuRep.summary.netMonthlyDeltaCredits, 259290);
        assert.equal(dHrDuRep.summary.netMonthlyMarginalCashDeltaUsd, 1296.45);

        // MW-17 REV-0016 regression 1: Fractional rate-card precision (0.25, 3.125, and integer 3) across 1 and 100 distinct streams
        // MUST preserve exact precision before summing across Local Scanner, VM scanLiveOrg, and CI Diff while keeping 0 avoidable leak / 0 alerts for routine UPSERT!
        const fractionalCases = [
            { tag: 'm1_025', freq: 'MONTHLY', count: 1, incRate: 0.25, expCr: 0.25, expUsd: 0.00125 },
            { tag: 'm100_025', freq: 'MONTHLY', count: 100, incRate: 0.25, expCr: 25, expUsd: 0.125 },
            { tag: 'd1_3125', freq: 'DAILY', count: 1, incRate: 3.125, expCr: 93.75, expUsd: 0.46875 },
            { tag: 'd100_3125', freq: 'DAILY', count: 100, incRate: 3.125, expCr: 9375, expUsd: 46.875 },
            { tag: 'd1_3', freq: 'DAILY', count: 1, incRate: 3, expCr: 90, expUsd: 0.45 },
            { tag: 'd100_3', freq: 'DAILY', count: 100, incRate: 3, expCr: 9000, expUsd: 45 }
        ];
        for (const fc of fractionalCases) {
            const fRcFile = path.join(tmpBase, `mw17-rev16-rc-${fc.tag}.json`);
            fs.writeFileSync(
                fRcFile,
                JSON.stringify({
                    rateCardStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                    effectiveDate: '2026-12-30',
                    usdPerCredit: 0.005,
                    data360UsdPerCredit: 0.005,
                    data360TierModel: 'CONTRACT_VERIFIED_TEST',
                    commitmentBasis: 'MARGINAL_OVERAGE',
                    datastreamFullRefreshCreditsPerRun: 360,
                    datastreamIncrementalCreditsPerRun: fc.incRate
                }),
                'utf8'
            );
            const fDir = path.join(tmpBase, `mw17-rev16-${fc.tag}`);
            fs.mkdirSync(path.join(fDir, 'dataStreams'), { recursive: true });
            const liveRecs = [];
            for (let i = 1; i <= fc.count; i += 1) {
                const sName = `Stream_${fc.tag}_${String(i).padStart(3, '0')}`;
                fs.writeFileSync(
                    path.join(fDir, 'dataStreams', `${sName}.dataStream-meta.xml`),
                    `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${fc.freq}</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
                    'utf8'
                );
                liveRecs.push({
                    Id: `ds-${fc.tag}-${i}`,
                    Name: sName,
                    RefreshFrequency: fc.freq,
                    RefreshMode: 'UPSERT',
                    Status: 'Active'
                });
            }
            const fRcObj = vmLoadRateCard(fRcFile);
            const locRes = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(fDir), fRcObj);
            mockedQueryHandler = (soql) =>
                soql.includes('FROM DataStream') ? { ok: true, records: liveRecs } : { ok: true, records: [] };
            const liveRes = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), fRcObj);
            const fDiffJson = path.join(tmpBase, `mw17-rev16-diff-${fc.tag}.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', fDir, '--rate-card', fRcFile, '--json', fDiffJson], {
                encoding: 'utf8'
            });
            const diffRes = JSON.parse(fs.readFileSync(fDiffJson, 'utf8'));

            for (const [route, res] of [['local', locRes], ['live', liveRes]]) {
                assert.equal(res.quantificationStatus, 'QUANTIFIED', `REV-0016 ${fc.tag} ${route} must be QUANTIFIED`);
                assert.equal(res.totalMonthlyCredits, 0, `REV-0016 ${fc.tag} ${route} avoidable leak must remain 0`);
                assert.equal(res.totalMonthlyMarginalCashUsd, 0, `REV-0016 ${fc.tag} ${route} avoidable leak USD must remain 0`);
                assert.equal(res.findings.find((f) => f.id === 'FIN-004').severity, 'PASS', `REV-0016 ${fc.tag} ${route} FIN-004 must remain PASS`);
                assert.equal(res.scheduledMonthlyCredits, fc.expCr, `REV-0016 ${fc.tag} ${route} scheduledMonthlyCredits`);
                assert.equal(res.scheduledMonthlyConsumptionValueUsd, fc.expUsd, `REV-0016 ${fc.tag} ${route} scheduledMonthlyConsumptionValueUsd`);
                assert.equal(res.scheduledMonthlyMarginalCashUsd, fc.expUsd, `REV-0016 ${fc.tag} ${route} scheduledMonthlyMarginalCashUsd`);
            }
            assert.equal(diffRes.summary.verdict, 'PASS', `REV-0016 ${fc.tag} CI verdict must remain PASS`);
            assert.equal(diffRes.summary.quantificationStatus, 'QUANTIFIED', `REV-0016 ${fc.tag} CI must be QUANTIFIED`);
            assert.equal(diffRes.summary.scheduledMonthlyCredits, fc.expCr, `REV-0016 ${fc.tag} CI scheduledMonthlyCredits`);
            assert.equal(diffRes.summary.netMonthlyDeltaCredits, fc.expCr, `REV-0016 ${fc.tag} CI netMonthlyDeltaCredits`);
            assert.equal(diffRes.summary.netMonthlyMarginalCashDeltaUsd, fc.expUsd, `REV-0016 ${fc.tag} CI netMonthlyMarginalCashDeltaUsd`);
        }

        // MW-17 REV-0016 regression 2: Known zero-rate stream (HOURLY UPSERT @ 0 or DAILY UPSERT @ 0) mixed with DAILY missing mode
        // MUST align as PARTIAL_SUBTOTAL with quantifiedSubtotal=0 and scheduledMonthlyCredits=null across Local, VM scanLiveOrg, and CI Diff!
        // Meanwhile pure DAILY missing mode + clean unrelated Apex class MUST remain UNQUANTIFIED with quantifiedSubtotal=null!
        const zeroRcFile = path.join(tmpBase, 'mw17-rev16-zero-inc-rc.json');
        fs.writeFileSync(
            zeroRcFile,
            JSON.stringify({
                rateCardStatus: 'CONTRACT_RATE_CARD_VERIFIED',
                effectiveDate: '2026-12-30',
                usdPerCredit: 0.005,
                data360UsdPerCredit: 0.005,
                data360TierModel: 'CONTRACT_VERIFIED_TEST',
                commitmentBasis: 'MARGINAL_OVERAGE',
                datastreamFullRefreshCreditsPerRun: 360,
                datastreamIncrementalCreditsPerRun: 0
            }),
            'utf8'
        );
        const zeroRcObj = vmLoadRateCard(zeroRcFile);
        for (const knownFreq of ['HOURLY', 'DAILY']) {
            const zmDir = path.join(tmpBase, `mw17-rev16-zero-${knownFreq.toLowerCase()}-mix`);
            fs.mkdirSync(path.join(zmDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(zmDir, 'dataStreams', 'Known_Zero_Upsert.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${knownFreq}</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            fs.writeFileSync(
                path.join(zmDir, 'dataStreams', 'Daily_Missing.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n</DataStream>\n`,
                'utf8'
            );
            const locZm = vmAnalyzeInventory(vmCtx.__exports.scanLocalProject(zmDir), zeroRcObj);
            mockedQueryHandler = (soql) =>
                soql.includes('FROM DataStream')
                    ? {
                          ok: true,
                          records: [
                              { Id: 'ds-z1', Name: 'Known_Zero_Upsert', RefreshFrequency: knownFreq, RefreshMode: 'UPSERT', Status: 'Active' },
                              { Id: 'ds-z2', Name: 'Daily_Missing', RefreshFrequency: 'DAILY', RefreshMode: null, Status: 'Active' }
                          ]
                      }
                    : { ok: true, records: [] };
            const liveZm = vmAnalyzeInventory(vmScanLiveOrg('mock-org'), zeroRcObj);
            const zmDiffJson = path.join(tmpBase, `mw17-rev16-zero-${knownFreq.toLowerCase()}-diff.json`);
            spawnSync(process.execPath, [CREDIT_DIFF, '--dir', zmDir, '--rate-card', zeroRcFile, '--json', zmDiffJson], {
                encoding: 'utf8'
            });
            const diffZm = JSON.parse(fs.readFileSync(zmDiffJson, 'utf8'));

            for (const [route, res] of [['local', locZm], ['live', liveZm]]) {
                assert.equal(res.quantificationStatus, 'PARTIAL_SUBTOTAL', `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing ${route} must be PARTIAL_SUBTOTAL`);
                assert.equal(res.totalsPartial, true, `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing ${route} totalsPartial must be true`);
                assert.equal(res.scheduledMonthlyCredits, null, `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing ${route} scheduledMonthlyCredits must be null`);
                assert.equal(res.quantifiedSubtotalMonthlyCredits, 0, `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing ${route} quantifiedSubtotalMonthlyCredits must be 0`);
                assert.equal(res.quantifiedSubtotalMonthlyMarginalCashUsd, 0, `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing ${route} quantifiedSubtotalMonthlyMarginalCashUsd must be 0`);
            }
            assert.equal(diffZm.summary.quantificationStatus, 'PARTIAL_SUBTOTAL', `REV-0016 ${knownFreq} UPSERT(0) + DAILY missing CI must be PARTIAL_SUBTOTAL (aligned with scanner!)`);
            assert.equal(diffZm.summary.totalsPartial, true);
            assert.equal(diffZm.summary.scheduledMonthlyCredits, null);
            assert.equal(diffZm.summary.quantifiedSubtotalMonthlyDeltaCredits, 0);
            assert.equal(diffZm.summary.quantifiedSubtotalMonthlyDeltaUsd, 0);
            assert.equal(diffZm.summary.verdict, 'WARN');
        }

        // Control: DAILY missing mode + clean unrelated Apex helper MUST remain UNQUANTIFIED (never PARTIAL_SUBTOTAL!)
        const ctrlUnqDir = path.join(tmpBase, 'mw17-rev16-ctrl-unq-with-apex');
        fs.mkdirSync(path.join(ctrlUnqDir, 'dataStreams'), { recursive: true });
        fs.mkdirSync(path.join(ctrlUnqDir, 'classes'), { recursive: true });
        fs.writeFileSync(
            path.join(ctrlUnqDir, 'dataStreams', 'Daily_Missing.dataStream-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n</DataStream>\n`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(ctrlUnqDir, 'classes', 'PureUtilHelper.cls'),
            `public with sharing class PureUtilHelper { public static Integer addOne(Integer x) { return x + 1; } }\n`,
            'utf8'
        );
        const ctrlUnqJson = path.join(tmpBase, 'mw17-rev16-ctrl-unq-diff.json');
        spawnSync(process.execPath, [CREDIT_DIFF, '--dir', ctrlUnqDir, '--rate-card', zeroRcFile, '--json', ctrlUnqJson], {
            encoding: 'utf8'
        });
        const ctrlUnqDiff = JSON.parse(fs.readFileSync(ctrlUnqJson, 'utf8'));
        assert.equal(ctrlUnqDiff.summary.quantificationStatus, 'UNQUANTIFIED', 'Clean unrelated Apex class must NOT flip DAILY missing mode into PARTIAL_SUBTOTAL');
        assert.equal(ctrlUnqDiff.summary.totalsPartial, false);
        assert.equal(ctrlUnqDiff.summary.scheduledMonthlyCredits, null);
        assert.equal(ctrlUnqDiff.summary.quantifiedSubtotalMonthlyDeltaCredits, null);
    });

    runTest('Red-Team regressions: scanner rejects leading-dash org alias, comment spoofing, and creates nested output dirs', () => {
        const badOrgRes = spawnSync(process.execPath, [SCANNER, '--target-org', '-injected-flag'], { encoding: 'utf8' });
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
        execFileSync(process.execPath, [SCANNER, '--project-dir', spoofDir, '--out', nestedOut, '--json', nestedJson], {
            encoding: 'utf8'
        });
        assert.equal(fs.existsSync(nestedOut), true);
        const parsed = JSON.parse(fs.readFileSync(nestedJson, 'utf8'));
        assert.equal(parsed.inventory.hasGuardrailWrapper, false, 'Comment must NOT spoof guardrail presence');
        assert.equal(parsed.inventory.trap10xApex.length, 1, 'Spoofed Apex class must still be flagged');
    });

    runTest('Red-Team regressions: cicd-credit-diff blocks comment exempt bypass, rejects bad git ref, and accepts checkBudgetBulk', () => {
        const badRefRes = spawnSync(process.execPath, [CREDIT_DIFF, '--git-diff', '--output=/tmp/evil'], {
            encoding: 'utf8'
        });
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
        const bypassRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', bypassDir, '--mode', 'enforce'], { encoding: 'utf8' });
        assert.notEqual(bypassRes.status, 0, '@finops-guardrail-exempt comment bypass must be blocked in enforce mode');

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
        const safeRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', safeBulkDir, '--json', safeJson], {
            encoding: 'utf8'
        });
        assert.equal(safeRes.status, 0, `checkBudgetBulk guarded class should PASS, got ${safeRes.status}: ${safeRes.stderr}`);
        const parsedSafe = JSON.parse(fs.readFileSync(safeJson, 'utf8'));
        assert.equal(parsedSafe.summary.verdict, 'PASS');
        assert.equal(parsedSafe.summary.totalSandboxCredits, 0, 'PASS file must not inflate Sandbox risk credits');
        assert.equal(parsedSafe.results[0].guardrailStatus, 'PROTECTED');
    });

    runTest('HTML Executive Report XSS escaping, SLDS 2 / Apple typography, print CSS, and zero external assets', () => {
        const xssDir = path.join(tmpBase, "xss'&org");
        fs.mkdirSync(path.join(xssDir, 'bots'), { recursive: true });
        fs.mkdirSync(path.join(xssDir, 'dataStreams'), { recursive: true });
        fs.writeFileSync(
            path.join(xssDir, 'bots', 'EvilBot.botVersion-meta.xml'),
            `<BotVersion><status>Active</status><masterLabel>Bot "onload=alert(1)" &amp; 'xss'</masterLabel></BotVersion>`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(xssDir, 'dataStreams', 'Stream.dataStream-meta.xml'),
            `<DataStream><refreshFrequency>EVERY_15_MINUTES" onclick="alert(1)</refreshFrequency><refreshMode>FULL_REFRESH</refreshMode></DataStream>`,
            'utf8'
        );
        const outHtml = path.join(tmpBase, 'xss-report.html');
        execFileSync(process.execPath, [SCANNER, '--project-dir', xssDir, '--out', outHtml], { encoding: 'utf8' });
        const html = fs.readFileSync(outHtml, 'utf8');

        assert.equal(/<script\b/i.test(html), false, 'HTML report must contain zero <script> tags');
        assert.equal(html.includes('onclick="alert(1)"'), false, 'Malicious attribute payload must be HTML-escaped');
        assert.equal(html.includes('onload=alert(1)'), true, 'Escaped text content should still be visible');
        assert.equal(html.includes('&quot;onload=alert(1)&quot;'), true, 'Quotes inside metadata must be escaped to &quot;');
        assert.equal(html.includes('&#39;xss&#39;'), true, 'Single quotes must be escaped to &#39;');
        assert.equal(/https?:\/\//i.test(html), false, 'Self-contained HTML report must have zero external http/https URLs');
        assert.equal(html.includes('SF Pro Text'), true, 'Report should include Apple-grade SF Pro / system font stack');
        assert.equal(html.includes('font-variant-numeric: tabular-nums'), true, 'Report should use tabular-nums for financial metrics');
        assert.equal(html.includes('@page'), true, 'Report should define print @page margins');
        assert.equal(html.includes('display: table-header-group'), true, 'Report should repeat table headers on print page breaks');
        assert.equal(html.includes('viewBox="0 0 640'), true, 'Exposure chart SVG should use wide 640px viewBox to prevent clipping');
    });

    runTest('cicd-credit-diff DataStream, GenAiFunction, PromptTemplate, XML comments, and --strict mode checks', () => {
        const edgeDir = path.join(tmpBase, 'cicd-edge-pr');
        fs.mkdirSync(edgeDir, { recursive: true });
        fs.writeFileSync(
            path.join(edgeDir, 'CleanCommented.flow-meta.xml'),
            `<Flow>
                <!-- <loops><name>CommentedLoop</name></loops><actionType>generatePromptResponse</actionType> -->
                <description>Never use generatePromptResponse inside loops</description>
                <processType>AutoLaunchedFlow</processType>
            </Flow>`,
            'utf8'
        );
        fs.writeFileSync(
            path.join(edgeDir, 'SafeStream.dataStream-meta.xml'),
            `<DataStream>
                <!-- <refreshFrequency>EVERY_15_MINUTES</refreshFrequency><refreshMode>FULL_REFRESH</refreshMode> -->
                <refreshFrequency>DAILY</refreshFrequency>
                <refreshMode>UPSERT</refreshMode>
            </DataStream>`,
            'utf8'
        );
        const cleanRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', edgeDir], { encoding: 'utf8' });
        assert.equal(cleanRes.status, 0, `Commented XML should PASS cleanly, got ${cleanRes.status}: ${cleanRes.stderr}`);

        const badStreamDir = path.join(tmpBase, 'bad-stream-pr');
        fs.mkdirSync(badStreamDir, { recursive: true });
        fs.writeFileSync(
            path.join(badStreamDir, 'BurnStream.dataStream-meta.xml'),
            `<DataStream><refreshFrequency>EVERY_15_MINUTES</refreshFrequency><refreshMode>FULL_REFRESH</refreshMode></DataStream>`,
            'utf8'
        );
        const badStreamJson = path.join(tmpBase, 'bad-stream.json');
        const badStreamRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', badStreamDir, '--mode', 'enforce', '--json', badStreamJson], {
            encoding: 'utf8'
        });
        assert.notEqual(badStreamRes.status, 0, 'Aggressive FULL_REFRESH DataStream must BLOCK in enforce mode');
        const streamReport = JSON.parse(fs.readFileSync(badStreamJson, 'utf8'));
        assert.equal(streamReport.results[0].findings[0].ruleId, 'RULE-03-AGGRESSIVE-DATASTREAM');

        const warnDir = path.join(tmpBase, 'warn-strict-pr');
        fs.mkdirSync(warnDir, { recursive: true });
        fs.writeFileSync(
            path.join(warnDir, 'GuardedFn.genAiFunction-meta.xml'),
            `<GenAiFunction>
                <masterLabel>Guarded Lookup</masterLabel>
                <invocationTarget>FinOpsGuardrailService</invocationTarget>
                <invocationTargetType>apex</invocationTargetType>
            </GenAiFunction>`,
            'utf8'
        );
        const nonStrictRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', warnDir, '--mode', 'enforce', '--block-usd', '999999'], {
            encoding: 'utf8'
        });
        assert.equal(nonStrictRes.status, 0, 'WARN should exit 0 without --strict');
        const strictRes = spawnSync(process.execPath, [CREDIT_DIFF, '--dir', warnDir, '--mode', 'enforce', '--block-usd', '999999', '--strict'], {
            encoding: 'utf8'
        });
        assert.notEqual(strictRes.status, 0, 'WARN should exit non-zero under --mode enforce --strict');
    });

    runTest('MW-21: static-security-audit check #8 catches Runtime User allowCreate=true on FinOps_Circuit_Trip__e and passes when removed', () => {
        const badRepo = path.join(tmpBase, 'sod-fail-repo');
        const badPermDir = path.join(badRepo, 'force-app', 'main', 'default', 'permissionsets');
        fs.mkdirSync(badPermDir, { recursive: true });
        fs.writeFileSync(
            path.join(badPermDir, 'FinOps_Guard_Runtime_User.permissionset-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>
<PermissionSet xmlns="http://soap.sforce.com/2006/04/metadata">
  <objectPermissions>
    <allowCreate>true</allowCreate>
    <object>FinOps_Circuit_Trip__e</object>
  </objectPermissions>
</PermissionSet>`,
            'utf8'
        );
        const failRes = runStaticSecurityAudit(badRepo);
        assert.equal(failRes.failures.some((f) => f.includes('[SEPARATION-OF-DUTIES]')), true, 'Check #8 must catch allowCreate=true on FinOps_Circuit_Trip__e');

        const goodRepo = path.join(tmpBase, 'sod-pass-repo');
        const goodPermDir = path.join(goodRepo, 'force-app', 'main', 'default', 'permissionsets');
        fs.mkdirSync(goodPermDir, { recursive: true });
        fs.writeFileSync(
            path.join(goodPermDir, 'FinOps_Guard_Runtime_User.permissionset-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>
<PermissionSet xmlns="http://soap.sforce.com/2006/04/metadata">
  <objectPermissions>
    <allowCreate>true</allowCreate>
    <object>FinOps_Usage_Pulse__e</object>
  </objectPermissions>
</PermissionSet>`,
            'utf8'
        );
        const passRes = runStaticSecurityAudit(goodRepo);
        assert.equal(passRes.failures.length, 0, `Expected 0 failures on compliant PermSet, got: ${passRes.failures.join('; ')}`);
        assert.equal(passRes.checks.length, 8);
        assert.equal(passRes.checks[7].includes('PASS'), true);
    });

    console.log(`\nCLI Suite Result: ${passed} passed, ${process.exitCode ? 'FAILURES DETECTED' : '0 failed'}`);
} finally {
    fs.rmSync(tmpBase, { recursive: true, force: true });
}
