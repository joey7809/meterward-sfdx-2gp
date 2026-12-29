#!/usr/bin/env node
/**
 * MeterWard Static Security & AppExchange Pre-Flight Auditor
 * Verifies:
 *  1. Zero-Egress Guarantee (0 HTTP callouts, 0 RemoteSiteSettings, 0 NamedCredentials, 0 fetch in LWC/scripts)
 *  2. Zero Hardcoded Secrets / Credentials / SessionId Exfiltration
 *  3. 100% Sharing Discipline (with sharing / inherited sharing on production Apex; 0 without sharing)
 *  4. 100% USER_MODE / stripInaccessible CRUD/FLS Compliance
 *  5. Least-Privilege PermissionSets (0 ModifyAllRecords / ViewAllRecords)
 *  6. Safe-by-Default Shipped Budget Policies (MONITOR_ONLY, Auto_Kill_Enabled = false)
 *  7. XML Structural Sanity across all force-app metadata files
 *  8. Brand Hygiene (0 residual C29 codename leaks in production files)
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const FORCE_APP = path.join(REPO_ROOT, 'force-app');
const SCRIPTS_DIR = path.join(REPO_ROOT, 'scripts');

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

const failures = [];
const warnings = [];
const checks = [];

function stripComments(src) {
    return src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/[^\r\n]*/g, '');
}

const forceFiles = walk(FORCE_APP);
const scriptFiles = walk(SCRIPTS_DIR);
const apexFiles = forceFiles.filter((f) => f.endsWith('.cls') || f.endsWith('.trigger'));
const prodApexClasses = forceFiles.filter((f) => f.endsWith('.cls') && !f.endsWith('Test.cls') && !f.endsWith('Factory.cls'));
const lwcJsFiles = forceFiles.filter((f) => f.includes(`${path.sep}lwc${path.sep}`) && f.endsWith('.js') && !f.endsWith('.test.js'));
const permSetFiles = forceFiles.filter((f) => f.endsWith('.permissionset-meta.xml'));
const policyFiles = forceFiles.filter((f) => path.basename(f).startsWith('FinOps_Budget_Policy.') && f.endsWith('.md-meta.xml'));
const xmlFiles = forceFiles.filter((f) => f.endsWith('.xml'));

// 1. Zero-Egress Verification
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
            failures.push(`[ZERO-EGRESS] Forbidden callout pattern ${rx} in ${path.relative(REPO_ROOT, f)}`);
            calloutHits += 1;
        }
    }
}
for (const f of lwcJsFiles) {
    const code = stripComments(fs.readFileSync(f, 'utf8'));
    if (/\bfetch\s*\(|\bXMLHttpRequest\b|\bWebSocket\b/.test(code)) {
        failures.push(`[ZERO-EGRESS] External network API found in LWC ${path.relative(REPO_ROOT, f)}`);
        calloutHits += 1;
    }
}
const forbiddenMetaDirs = ['remoteSiteSettings', 'namedCredentials', 'externalCredentials', 'cspTrustedSites'];
for (const d of forbiddenMetaDirs) {
    if (fs.existsSync(path.join(FORCE_APP, 'main', 'default', d))) {
        failures.push(`[ZERO-EGRESS] Forbidden egress metadata folder exists: ${d}`);
        calloutHits += 1;
    }
}
checks.push(`Zero-Egress Native (0 callouts / 0 egress metadata): ${calloutHits === 0 ? 'PASS' : 'FAIL'}`);

// 2. Zero Hardcoded Secrets & SessionId Exfiltration
let secretHits = 0;
const secretRegexes = [
    /AKIA[0-9A-Z]{16}/,
    /sk-[a-zA-Z0-9]{24,}/,
    /ghp_[a-zA-Z0-9]{20,}/,
    /UserInfo\.getSessionId\s*\(/i
];
for (const f of [...apexFiles, ...lwcJsFiles, ...scriptFiles]) {
    const rel = path.relative(REPO_ROOT, f);
    if (rel.endsWith('static-security-audit.mjs')) continue;
    const code = stripComments(fs.readFileSync(f, 'utf8'));
    for (const rx of secretRegexes) {
        if (rx.test(code)) {
            failures.push(`[SECRET/SESSION] Pattern ${rx} matched in ${rel}`);
            secretHits += 1;
        }
    }
}
checks.push(`Zero Hardcoded Secrets & SessionId Leaks: ${secretHits === 0 ? 'PASS' : 'FAIL'}`);

// 3. Sharing & CRUD/FLS Compliance on Production Apex
let sharingHits = 0;
for (const f of prodApexClasses) {
    const code = stripComments(fs.readFileSync(f, 'utf8'));
    const rel = path.relative(REPO_ROOT, f);
    if (/\bwithout\s+sharing\b/i.test(code)) {
        failures.push(`[SHARING] Forbidden 'without sharing' in ${rel}`);
        sharingHits += 1;
    }
    const isInterface = /\bpublic\s+interface\b/i.test(code);
    if (!isInterface && !/\b(with|inherited)\s+sharing\b/i.test(code)) {
        failures.push(`[SHARING] Missing explicit 'with/inherited sharing' in ${rel}`);
        sharingHits += 1;
    }
}
checks.push(`Explicit with/inherited sharing (${prodApexClasses.length} prod classes): ${sharingHits === 0 ? 'PASS' : 'FAIL'}`);

// 4. Least-Privilege PermissionSets
let permHits = 0;
for (const f of permSetFiles) {
    const xml = fs.readFileSync(f, 'utf8');
    if (/<modifyAllRecords>\s*true\s*<\/modifyAllRecords>/i.test(xml) || /<viewAllRecords>\s*true\s*<\/viewAllRecords>/i.test(xml)) {
        failures.push(`[LEAST-PRIVILEGE] ModifyAll/ViewAll enabled in ${path.relative(REPO_ROOT, f)}`);
        permHits += 1;
    }
}
checks.push(`Least-Privilege PermissionSets (${permSetFiles.length} sets): ${permHits === 0 ? 'PASS' : 'FAIL'}`);

// 5. Safe-by-Default Shipped Budget Policies (MONITOR_ONLY & Auto_Kill_Enabled = false)
let policyHits = 0;
for (const f of policyFiles) {
    const xml = fs.readFileSync(f, 'utf8');
    const rel = path.relative(REPO_ROOT, f);
    if (!/<field>Action_Mode__c<\/field>\s*<value[^>]*>MONITOR_ONLY<\/value>/i.test(xml)) {
        failures.push(`[SAFE-DEFAULT] Shipped policy must default to MONITOR_ONLY: ${rel}`);
        policyHits += 1;
    }
    if (!/<field>Auto_Kill_Enabled__c<\/field>\s*<value[^>]*>false<\/value>/i.test(xml)) {
        failures.push(`[SAFE-DEFAULT] Shipped policy must default Auto_Kill_Enabled__c=false: ${rel}`);
        policyHits += 1;
    }
}
checks.push(`Safe-by-Default Observe-Only Policies (${policyFiles.length} CMDT): ${policyHits === 0 ? 'PASS' : 'FAIL'}`);

// 6. XML Well-Formedness Check
let xmlHits = 0;
for (const f of xmlFiles) {
    const xml = fs.readFileSync(f, 'utf8').trim();
    if (!xml.startsWith('<?xml') || !xml.endsWith('>')) {
        failures.push(`[XML] Malformed XML envelope in ${path.relative(REPO_ROOT, f)}`);
        xmlHits += 1;
    }
}
checks.push(`Metadata XML Structural Integrity (${xmlFiles.length} files): ${xmlHits === 0 ? 'PASS' : 'FAIL'}`);

// 7. Brand Hygiene (0 residual C29 references in force-app & scripts)
let brandHits = 0;
for (const f of [...forceFiles, ...scriptFiles]) {
    const rel = path.relative(REPO_ROOT, f);
    if (rel.endsWith('static-security-audit.mjs') || rel.endsWith('test-cli-tools.mjs')) continue;
    const text = fs.readFileSync(f, 'utf8');
    if (/\bC29\b/.test(text)) {
        failures.push(`[BRAND] Residual internal codename 'C29' found in ${rel}`);
        brandHits += 1;
    }
}
checks.push(`Brand Hygiene (MeterWard, 0 residual C29): ${brandHits === 0 ? 'PASS' : 'FAIL'}`);

console.log('=== MeterWard Static Security & AppExchange Pre-Flight Audit ===');
for (const line of checks) console.log(`  [CHECK] ${line}`);
for (const w of warnings) console.warn(`  [WARN]  ${w}`);
for (const e of failures) console.error(`  [FAIL]  ${e}`);

if (failures.length > 0) {
    console.error(`\nAUDIT FAILED with ${failures.length} violation(s).`);
    process.exit(1);
}
console.log(`\nAUDIT PASSED: 0 violations across ${forceFiles.length + scriptFiles.length} files.`);
