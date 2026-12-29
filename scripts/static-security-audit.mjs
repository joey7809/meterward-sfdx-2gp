#!/usr/bin/env node
/**
 * MeterWard Local Static Security Pre-Check (v2.5.1)
 * ============================================================================
 * SCOPE & HONESTY NOTICE (MW-21):
 *   This script performs local static regex and XML structure checks across
 *   force-app/ and scripts/. Passing these 8 static checks does NOT constitute
 *   Salesforce AppExchange Security Review passage, Checkmarx / Salesforce Code
 *   Analyzer Graph Engine full-path proof, BYO-DAST exemption, or live-org
 *   Apex CRUD/FLS test verification. Those require Salesforce Partner Security
 *   Portal review and live-org execution.
 *
 * Static Checks Executed:
 *  1. Zero-Egress Static Check (0 Apex HTTP callout classes, 0 egress metadata folders, 0 fetch/XHR in LWC/CLI)
 *  2. Zero Hardcoded Secrets / Credentials / SessionId Exfiltration Patterns
 *  3. Explicit Sharing Keywords (with/inherited sharing on production Apex; 0 without sharing)
 *  4. Least-Privilege PermissionSets (0 ModifyAllRecords / ViewAllRecords)
 *  5. Safe-by-Default Shipped Budget Policies (MONITOR_ONLY, Auto_Kill_Enabled = false)
 *  6. Metadata XML Envelope Integrity across force-app XML files
 *  7. Brand Hygiene (0 residual internal C29 codename leaks in production files)
 *  8. Separation of Duties — FinOps_Guard_Runtime_User MUST NOT grant allowCreate=true
 *     on FinOps_Circuit_Trip__e (and FinOps_Guard_Auditor MUST remain read-only)
 * ============================================================================
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const VERSION = '2.5.1';
const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');

function walk(dir, out = []) {
    if (!fs.existsSync(dir)) return out;
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        if (['node_modules', '.git', 'coverage'].includes(entry.name)) continue;
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) walk(full, out);
        else out.push(full);
    }
    return out;
}

function stripComments(src) {
    return src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\r\n]*/g, '');
}

export function runStaticSecurityAudit(repoRoot = REPO_ROOT) {
    const forceAppDir = path.join(repoRoot, 'force-app');
    const scriptsDir = path.join(repoRoot, 'scripts');

    const failures = [];
    const warnings = [];
    const checks = [];

    const forceFiles = walk(forceAppDir);
    const scriptFiles = walk(scriptsDir);
    const apexFiles = forceFiles.filter((f) => f.endsWith('.cls') || f.endsWith('.trigger'));
    const prodApexClasses = forceFiles.filter(
        (f) => f.endsWith('.cls') && !f.endsWith('Test.cls') && !f.endsWith('Factory.cls')
    );
    const lwcJsFiles = forceFiles.filter(
        (f) => f.includes(`${path.sep}lwc${path.sep}`) && f.endsWith('.js') && !f.endsWith('.test.js')
    );
    const permSetFiles = forceFiles.filter((f) => f.endsWith('.permissionset-meta.xml'));
    const policyFiles = forceFiles.filter(
        (f) => path.basename(f).startsWith('FinOps_Budget_Policy.') && f.endsWith('.md-meta.xml')
    );
    const xmlFiles = forceFiles.filter((f) => f.endsWith('.xml'));

    // 1. Zero-Egress Static Check (Apex/LWC/CLI core)
    const forbiddenCalloutPatterns = [
        /\bnew\s+Http\s*\(/i,
        /\bHttpRequest\b/i,
        /\bHttpResponse\b/i,
        /\bWebServiceCallout\b/i,
        /\bcallout:/i
    ];
    let calloutHits = 0;
    for (const f of apexFiles) {
        const code = stripComments(fs.readFileSync(f, 'utf8'));
        for (const rx of forbiddenCalloutPatterns) {
            if (rx.test(code)) {
                failures.push(`[ZERO-EGRESS] Forbidden callout pattern ${rx} in ${path.relative(repoRoot, f)}`);
                calloutHits += 1;
            }
        }
    }
    for (const f of lwcJsFiles) {
        const code = stripComments(fs.readFileSync(f, 'utf8'));
        if (/\bfetch\s*\(|\bXMLHttpRequest\b|\bWebSocket\b/.test(code)) {
            failures.push(`[ZERO-EGRESS] External network API found in LWC ${path.relative(repoRoot, f)}`);
            calloutHits += 1;
        }
    }
    const forbiddenMetaDirs = ['remoteSiteSettings', 'namedCredentials', 'externalCredentials', 'cspTrustedSites'];
    for (const d of forbiddenMetaDirs) {
        if (fs.existsSync(path.join(forceAppDir, 'main', 'default', d))) {
            failures.push(`[ZERO-EGRESS] Forbidden egress metadata folder exists: ${d}`);
            calloutHits += 1;
        }
    }
    checks.push(`1. Zero-Egress Core Static Check (0 HTTP callouts / 0 egress metadata): ${calloutHits === 0 ? 'PASS' : 'FAIL'}`);

    // 2. Zero Hardcoded Secrets & SessionId Exfiltration Patterns
    let secretHits = 0;
    const secretRegexes = [
        /AKIA[0-9A-Z]{16}/,
        /sk-[a-zA-Z0-9]{24,}/,
        /ghp_[a-zA-Z0-9]{20,}/,
        /UserInfo\.getSessionId\s*\(/i
    ];
    for (const f of [...apexFiles, ...lwcJsFiles, ...scriptFiles]) {
        const rel = path.relative(repoRoot, f);
        if (rel.endsWith('static-security-audit.mjs')) continue;
        const code = stripComments(fs.readFileSync(f, 'utf8'));
        for (const rx of secretRegexes) {
            if (rx.test(code)) {
                failures.push(`[SECRET/SESSION] Pattern ${rx} matched in ${rel}`);
                secretHits += 1;
            }
        }
    }
    checks.push(`2. Zero Hardcoded Secrets & SessionId Pattern Check: ${secretHits === 0 ? 'PASS' : 'FAIL'}`);

    // 3. Explicit Sharing Keywords on Production Apex
    let sharingHits = 0;
    for (const f of prodApexClasses) {
        const code = stripComments(fs.readFileSync(f, 'utf8'));
        const rel = path.relative(repoRoot, f);
        if (/\bwithout\s+sharing\b/i.test(code)) {
            failures.push(`[SHARING] Forbidden 'without sharing' in ${rel}`);
            sharingHits += 1;
        }
        const isInterface = /\b(public|global)\s+interface\b/i.test(code);
        if (!isInterface && !/\b(with|inherited)\s+sharing\b/i.test(code)) {
            failures.push(`[SHARING] Missing explicit 'with/inherited sharing' in ${rel}`);
            sharingHits += 1;
        }
    }
    checks.push(`3. Explicit with/inherited sharing (${prodApexClasses.length} prod classes): ${sharingHits === 0 ? 'PASS' : 'FAIL'}`);

    // 4. Least-Privilege PermissionSets (0 ModifyAll / ViewAll)
    let permHits = 0;
    for (const f of permSetFiles) {
        const xml = fs.readFileSync(f, 'utf8');
        if (
            /<modifyAllRecords>\s*true\s*<\/modifyAllRecords>/i.test(xml) ||
            /<viewAllRecords>\s*true\s*<\/viewAllRecords>/i.test(xml)
        ) {
            failures.push(`[LEAST-PRIVILEGE] ModifyAll/ViewAll enabled in ${path.relative(repoRoot, f)}`);
            permHits += 1;
        }
    }
    checks.push(`4. Least-Privilege PermissionSets — 0 ModifyAll/ViewAll (${permSetFiles.length} sets): ${permHits === 0 ? 'PASS' : 'FAIL'}`);

    // 5. Safe-by-Default Shipped Budget Policies (MONITOR_ONLY & Auto_Kill_Enabled = false)
    let policyHits = 0;
    for (const f of policyFiles) {
        const xml = fs.readFileSync(f, 'utf8');
        const rel = path.relative(repoRoot, f);
        if (!/<field>Action_Mode__c<\/field>\s*<value[^>]*>MONITOR_ONLY<\/value>/i.test(xml)) {
            failures.push(`[SAFE-DEFAULT] Shipped policy must default to MONITOR_ONLY: ${rel}`);
            policyHits += 1;
        }
        if (!/<field>Auto_Kill_Enabled__c<\/field>\s*<value[^>]*>false<\/value>/i.test(xml)) {
            failures.push(`[SAFE-DEFAULT] Shipped policy must default Auto_Kill_Enabled__c=false: ${rel}`);
            policyHits += 1;
        }
    }
    checks.push(`5. Safe-by-Default Observe-Only Policies (${policyFiles.length} CMDT): ${policyHits === 0 ? 'PASS' : 'FAIL'}`);

    // 6. XML Envelope Well-Formedness Check
    let xmlHits = 0;
    for (const f of xmlFiles) {
        const xml = fs.readFileSync(f, 'utf8').trim();
        if (!xml.startsWith('<?xml') || !xml.endsWith('>')) {
            failures.push(`[XML] Malformed XML envelope in ${path.relative(repoRoot, f)}`);
            xmlHits += 1;
        }
    }
    checks.push(`6. Metadata XML Envelope Integrity (${xmlFiles.length} files): ${xmlHits === 0 ? 'PASS' : 'FAIL'}`);

    // 7. Brand Hygiene (0 residual internal C29 references)
    let brandHits = 0;
    for (const f of [...forceFiles, ...scriptFiles]) {
        const rel = path.relative(repoRoot, f);
        if (rel.endsWith('static-security-audit.mjs') || rel.endsWith('test-cli-tools.mjs')) continue;
        const text = fs.readFileSync(f, 'utf8');
        if (/\bC29\b/.test(text)) {
            failures.push(`[BRAND] Residual internal codename 'C29' found in ${rel}`);
            brandHits += 1;
        }
    }
    checks.push(`7. Brand Hygiene (MeterWard, 0 residual C29): ${brandHits === 0 ? 'PASS' : 'FAIL'}`);

    // 8. Separation of Duties (MW-06 / MW-21):
    //    FinOps_Guard_Runtime_User MUST NOT grant allowCreate=true on FinOps_Circuit_Trip__e
    //    and FinOps_Guard_Auditor MUST remain strictly read-only.
    let sodHits = 0;
    const runtimePermSet = permSetFiles.find(
        (f) => path.basename(f).toLowerCase() === 'finops_guard_runtime_user.permissionset-meta.xml'
    );
    if (!runtimePermSet) {
        warnings.push('[SEPARATION-OF-DUTIES] FinOps_Guard_Runtime_User.permissionset-meta.xml not found in force-app.');
    } else {
        const xml = fs.readFileSync(runtimePermSet, 'utf8');
        const objBlocks = [...xml.matchAll(/<objectPermissions>[\s\S]*?<\/objectPermissions>/gi)].map((m) => m[0]);
        for (const block of objBlocks) {
            const isTripEvent = /<object>\s*FinOps_Circuit_Trip__e\s*<\/object>/i.test(block);
            const grantsCreate = /<allowCreate>\s*true\s*<\/allowCreate>/i.test(block);
            if (isTripEvent && grantsCreate) {
                failures.push(
                    `[SEPARATION-OF-DUTIES] ${path.relative(repoRoot, runtimePermSet)} grants allowCreate=true on FinOps_Circuit_Trip__e. ` +
                        'Runtime users must only publish FinOps_Usage_Pulse__e; kill-switch trips require independent authorization (MW-06).'
                );
                sodHits += 1;
            }
        }
    }

    const auditorPermSet = permSetFiles.find(
        (f) => path.basename(f).toLowerCase() === 'finops_guard_auditor.permissionset-meta.xml'
    );
    if (auditorPermSet) {
        const xml = fs.readFileSync(auditorPermSet, 'utf8');
        const objBlocks = [...xml.matchAll(/<objectPermissions>[\s\S]*?<\/objectPermissions>/gi)].map((m) => m[0]);
        for (const block of objBlocks) {
            if (/<(allowCreate|allowEdit|allowDelete)>\s*true\s*<\/(allowCreate|allowEdit|allowDelete)>/i.test(block)) {
                const objMatch = block.match(/<object>\s*([^<]+)\s*<\/object>/i);
                failures.push(
                    `[SEPARATION-OF-DUTIES] ${path.relative(repoRoot, auditorPermSet)} grants write permission on ${objMatch ? objMatch[1] : 'unknown object'}. Auditor role must be strictly read-only.`
                );
                sodHits += 1;
            }
        }
    }
    checks.push(
        `8. Separation of Duties (Runtime != FinOps_Circuit_Trip__e create; Auditor read-only): ${sodHits === 0 ? 'PASS' : 'FAIL'}`
    );

    return {
        version: VERSION,
        filesScanned: forceFiles.length + scriptFiles.length,
        checks,
        warnings,
        failures
    };
}

function main() {
    const res = runStaticSecurityAudit(REPO_ROOT);

    console.log(`=== MeterWard Local Static Security Pre-Check v${res.version} ===`);
    console.log(
        'Scope Notice: Static regex/XML verification only. Does NOT certify AppExchange Security Review passage, Checkmarx/SFGE path coverage, or BYO-DAST exemption.'
    );
    for (const line of res.checks) console.log(`  [CHECK] ${line}`);
    for (const w of res.warnings) console.warn(`  [WARN]  ${w}`);
    for (const e of res.failures) console.error(`  [FAIL]  ${e}`);

    if (res.failures.length > 0) {
        console.error(`\nSTATIC PRE-CHECK FAILED with ${res.failures.length} violation(s).`);
        process.exit(1);
    }
    console.log(`\nSTATIC PRE-CHECK PASSED: 0 violations across ${res.filesScanned} files (8/8 static checks).`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
    main();
}
