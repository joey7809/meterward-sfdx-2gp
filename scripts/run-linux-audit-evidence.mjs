#!/usr/bin/env node
/**
 * MeterWard FinOps Guard — Deterministic Linux Container Audit Evidence Runner
 * Computes OS-independent LF git-blob SHA-1 + SHA-256 provenance across 100% of
 * workspace source files and executes MW-01, MW-16, and MW-17 matrix proofs.
 * Zero-Egress (strictly local filesystem & child Node executions; 0 network calls).
 */
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';

const IGNORE_DIRS = new Set(['.git', 'node_modules', 'coverage', 'out', '.sfdx', '.sf']);

function parseCliArgs(argv) {
    const out = { buildId: 'LOCAL', commitSha: 'UNSET', outDir: 'out' };
    for (let i = 0; i < argv.length; i += 1) {
        if (argv[i] === '--build-id' && argv[i + 1]) {
            out.buildId = argv[++i];
        } else if (argv[i] === '--commit-sha' && argv[i + 1]) {
            out.commitSha = argv[++i];
        } else if (argv[i] === '--out-dir' && argv[i + 1]) {
            out.outDir = argv[++i];
        }
    }
    return out;
}

function collectSourceTreeFiles(dir, acc) {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        if (IGNORE_DIRS.has(entry.name)) {
            continue;
        }
        const full = dir === '.' ? entry.name : path.join(dir, entry.name);
        if (entry.isDirectory()) {
            collectSourceTreeFiles(full, acc);
        } else if (entry.isFile() && entry.name !== '.DS_Store') {
            acc.push(full.replace(/\\/g, '/'));
        }
    }
}

function writeSourceTreeProvenance(outDir) {
    const files = [];
    collectSourceTreeFiles('.', files);
    files.sort();
    const lines = files.map((filePath) => {
        const raw = fs.readFileSync(filePath);
        const lf = Buffer.from(raw.toString('utf8').replace(/\r\n/g, '\n'), 'utf8');
        const header = Buffer.from(`blob ${lf.length}\0`);
        const gitBlobSha1 = crypto.createHash('sha1').update(Buffer.concat([header, lf])).digest('hex');
        const lfSha256 = crypto.createHash('sha256').update(lf).digest('hex');
        return `${gitBlobSha1}  ${lfSha256}  ${filePath}`;
    });
    const body = `${lines.join('\n')}\n`;
    fs.writeFileSync(path.join(outDir, 'source-tree-git-blobs.txt'), body, 'utf8');
    const rootSha256 = crypto.createHash('sha256').update(body, 'utf8').digest('hex');
    fs.writeFileSync(path.join(outDir, 'source-tree-root-sha256.txt'), `${rootSha256}\n`, 'utf8');
    console.log(`SOURCE_TREE_FILES=${files.length} SOURCE_TREE_ROOT_SHA256=${rootSha256}`);
    return { fileCount: files.length, rootSha256 };
}

function runNodeScript(scriptPath, args, consoleOutPath, expectExitCode = 0) {
    let stdout = '';
    let exitCode = 0;
    try {
        stdout = execFileSync(process.execPath, [scriptPath, ...args], {
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'pipe']
        });
    } catch (err) {
        exitCode = typeof err.status === 'number' ? err.status : 1;
        stdout = `${err.stdout || ''}${err.stderr || ''}`;
    }
    if (consoleOutPath) {
        fs.writeFileSync(consoleOutPath, stdout, 'utf8');
    }
    if (exitCode !== expectExitCode) {
        throw new Error(
            `Expected exit ${expectExitCode} for ${scriptPath} ${args.join(' ')}, got ${exitCode}\n${stdout}`
        );
    }
    return { exitCode, stdout };
}

function ensureDir(dirPath) {
    fs.mkdirSync(dirPath, { recursive: true });
    return dirPath;
}

function writeFlow(dirPath, fileName, xmlContent) {
    const flowsDir = ensureDir(path.join(dirPath, 'flows'));
    fs.writeFileSync(path.join(flowsDir, fileName), xmlContent, 'utf8');
}

function main() {
    const opts = parseCliArgs(process.argv.slice(2));
    ensureDir(opts.outDir);
    const provenance = writeSourceTreeProvenance(opts.outDir);

    const sampleXml = fs.readFileSync(path.join('samples', 'bad-runaway-flow.flow-meta.xml'), 'utf8');
    const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'mw-linux-ev-'));

    try {
        const dirs = {
            empty: ensureDir(path.join(tmpRoot, 'empty')),
            badAmp: ensureDir(path.join(tmpRoot, 'bad_amp')),
            badAttr: ensureDir(path.join(tmpRoot, 'bad_attr')),
            badDecl: ensureDir(path.join(tmpRoot, 'bad_decl')),
            badRefNull: ensureDir(path.join(tmpRoot, 'bad_ref_null')),
            badRefX1: ensureDir(path.join(tmpRoot, 'bad_ref_x1')),
            validRef: ensureDir(path.join(tmpRoot, 'valid_ref')),
            validDummy: ensureDir(path.join(tmpRoot, 'valid_dummy')),
            validCopy: ensureDir(path.join(tmpRoot, 'valid_copy')),
            dsCopy: ensureDir(path.join(tmpRoot, 'ds_copy')),
            beforeEmpty: ensureDir(path.join(tmpRoot, 'before_empty')),
            beforeLeak: ensureDir(path.join(tmpRoot, 'before_leak')),
            afterLeak: ensureDir(path.join(tmpRoot, 'after_leak')),
            rcDir: ensureDir(path.join(tmpRoot, 'rc'))
        };

        writeFlow(dirs.badAmp, 'BadAmp.flow-meta.xml', sampleXml.replace('Case Summarizer', 'Case & Summarizer'));
        writeFlow(
            dirs.badAttr,
            'Unquoted.flow-meta.xml',
            '<Flow attr=unquoted><processType>AutoLaunchedFlow</processType></Flow>\n'
        );
        writeFlow(
            dirs.badDecl,
            'BadDecl.flow-meta.xml',
            '<?xml version=1.0?>\n<Flow xmlns="http://soap.sforce.com/2006/04/metadata"><processType>AutoLaunchedFlow</processType></Flow>\n'
        );
        writeFlow(dirs.badRefNull, 'BadRefNull.flow-meta.xml', sampleXml.replace('Case Summarizer', 'Case &#0; Summarizer'));
        writeFlow(dirs.badRefX1, 'BadRefX1.flow-meta.xml', sampleXml.replace('Case Summarizer', 'Case &#x1; Summarizer'));
        writeFlow(dirs.validRef, 'ValidRef.flow-meta.xml', sampleXml.replace('Case Summarizer', 'Case &#x26; Summarizer'));
        writeFlow(dirs.validDummy, 'ValidDummy.flow-meta.xml', sampleXml.replace('<start>', '<dummy attr="a"/><start>'));
        writeFlow(dirs.validCopy, 'ValidSample.flow-meta.xml', sampleXml);
        const dsXml = fs.readFileSync(path.join('samples', 'aggressive-datastream.dataStream-meta.xml'), 'utf8');
        const dsDir = ensureDir(path.join(dirs.dsCopy, 'dataStreams'));
        fs.writeFileSync(path.join(dsDir, 'AggressiveStream.dataStream-meta.xml'), dsXml, 'utf8');

        // MW-01 Linux scanner proofs
        const mw01Cases = [
            ['empty', dirs.empty],
            ['bad_amp', dirs.badAmp],
            ['bad_attr', dirs.badAttr],
            ['bad_decl', dirs.badDecl],
            ['bad_ref_null', dirs.badRefNull],
            ['bad_ref_x1', dirs.badRefX1],
            ['valid_ref', dirs.validRef],
            ['valid_dummy', dirs.validDummy],
            ['valid_copy', dirs.validCopy],
            ['samples', 'samples']
        ];
        for (const [label, targetDir] of mw01Cases) {
            runNodeScript(
                'scripts/sf-credit-leak-scanner.mjs',
                [
                    '--project-dir', targetDir,
                    '--no-delay',
                    '--json', path.join(opts.outDir, `linux_mw01_${label}.json`),
                    '--out', path.join(opts.outDir, `linux_mw01_${label}.html`)
                ],
                path.join(opts.outDir, `linux_mw01_${label}_console.txt`)
            );
        }

        // MW-16 Linux CI/CD diff proofs
        writeFlow(dirs.beforeLeak, 'Legacy.flow-meta.xml', sampleXml);
        writeFlow(dirs.afterLeak, 'NewLeak.flow-meta.xml', sampleXml);

        runNodeScript(
            'scripts/cicd-credit-diff.mjs',
            [
                '--before-dir', dirs.beforeEmpty,
                '--after-dir', dirs.afterLeak,
                '--output', path.join(opts.outDir, 'linux_mw16_add_leak_advisory.md'),
                '--json', path.join(opts.outDir, 'linux_mw16_add_leak_advisory.json')
            ],
            path.join(opts.outDir, 'linux_mw16_add_leak_advisory_console.txt'),
            0
        );
        runNodeScript(
            'scripts/cicd-credit-diff.mjs',
            [
                '--before-dir', dirs.beforeEmpty,
                '--after-dir', dirs.afterLeak,
                '--mode', 'enforce',
                '--output', path.join(opts.outDir, 'linux_mw16_add_leak_enforce.md'),
                '--json', path.join(opts.outDir, 'linux_mw16_add_leak_enforce.json')
            ],
            path.join(opts.outDir, 'linux_mw16_add_leak_enforce_console.txt'),
            1
        );
        fs.unlinkSync(path.join(dirs.afterLeak, 'flows', 'NewLeak.flow-meta.xml'));
        runNodeScript(
            'scripts/cicd-credit-diff.mjs',
            [
                '--before-dir', dirs.beforeLeak,
                '--after-dir', dirs.afterLeak,
                '--output', path.join(opts.outDir, 'linux_mw16_delete_negative.md'),
                '--json', path.join(opts.outDir, 'linux_mw16_delete_negative.json')
            ],
            path.join(opts.outDir, 'linux_mw16_delete_negative_console.txt'),
            0
        );

        // MW-17 Linux rate-card proofs (bad date, price mismatch, PREPAID_UNUSED, HYBRID omitted/null/0.2/1.5)
        const baseCard = {
            usdPerCredit: 0.005,
            packSizeCredits: 100000,
            packPriceUsd: 500,
            effectiveDate: '2026-01-15',
            expiresAt: '2027-12-31',
            standardActionCredits: 20,
            voiceActionCredits: 30,
            sandboxActionCredits: 16,
            registeredExternalSimpleActionCredits: 2,
            data360TierModel: 'TIER_A'
        };
        const rateCardCases = {
            bad_date: { ...baseCard, effectiveDate: '2026-02-30', commitmentBasis: 'MARGINAL_OVERAGE' },
            mismatch: { ...baseCard, packPriceUsd: 100, commitmentBasis: 'MARGINAL_OVERAGE' },
            prepaid: { ...baseCard, commitmentBasis: 'PREPAID_UNUSED' },
            hybrid_omitted: { ...baseCard, commitmentBasis: 'HYBRID' },
            hybrid_null: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: null },
            hybrid_false: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: false },
            hybrid_true: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: true },
            hybrid_arr_empty: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: [] },
            hybrid_arr_02: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: [0.2] },
            hybrid_02: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: 0.2 },
            hybrid_bad: { ...baseCard, commitmentBasis: 'HYBRID', marginalCashFactor: 1.5 },
            qty_std_neg: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', standardActionCredits: -20 },
            qty_std_frac: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', standardActionCredits: 0.5 },
            qty_ds_full_neg: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', datastreamFullRefreshCreditsPerRun: -10 },
            qty_valid_min: {
                ...baseCard,
                commitmentBasis: 'MARGINAL_OVERAGE',
                standardActionCredits: 1,
                voiceActionCredits: 1,
                sandboxActionCredits: 1,
                registeredExternalSimpleActionCredits: 0,
                promptActionCredits: 1,
                datastreamFullRefreshCreditsPerRun: 1,
                datastreamIncrementalCreditsPerRun: 0
            },
            null_std: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', standardActionCredits: null },
            null_prompt: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', promptActionCredits: null },
            null_ds_mult: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', data360TierMultiplier: null },
            conflict_exp_past: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', expiresAt: '2026-12-10', validUntil: '2026-12-20' },
            conflict_fac_overage: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
            conflict_fac_prepaid: { ...baseCard, commitmentBasis: 'PREPAID_UNUSED', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
            conflict_fac_aela: { ...baseCard, commitmentBasis: 'AELA_FLAT', marginalCashFactor: 0, MARGINAL_CASH_FACTOR: 1 },
            sens_upper_std40: {
                USD_PER_CREDIT: 0.005,
                EFFECTIVE_DATE: '2026-12-01',
                STANDARD_ACTION_CREDITS: 40,
                VOICE_ACTION_CREDITS: 30,
                SANDBOX_ACTION_CREDITS: 16,
                REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS: 2,
                DATA_360_TIER_MODEL: 'TIERED_CONTRACT_BAND_A',
                COMMITMENT_BASIS: 'MARGINAL_OVERAGE'
            },
            sens_prompt40: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', promptActionCredits: 40 },
            sens_ds360: { ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 0 }
        };
        for (const [rcName, rcObj] of Object.entries(rateCardCases)) {
            const rcPath = path.join(dirs.rcDir, `${rcName}.json`);
            fs.writeFileSync(rcPath, `${JSON.stringify(rcObj)}\n`, 'utf8');
            const targetDir = (rcName === 'qty_ds_full_neg' || rcName === 'null_ds_mult' || rcName === 'sens_ds360') ? dirs.dsCopy : dirs.validCopy;
            runNodeScript('scripts/sf-credit-leak-scanner.mjs', [
                '--project-dir', targetDir,
                '--rate-card', rcPath,
                '--no-delay',
                '--json', path.join(opts.outDir, `linux_mw17_scan_${rcName}.json`),
                '--out', path.join(opts.outDir, `linux_mw17_scan_${rcName}.html`)
            ]);
            runNodeScript('scripts/cicd-credit-diff.mjs', [
                '--dir', targetDir,
                '--rate-card', rcPath,
                '--json', path.join(opts.outDir, `linux_mw17_diff_${rcName}.json`),
                '--output', path.join(opts.outDir, `linux_mw17_diff_${rcName}.md`)
            ]);
        }

        // MW-17 REV-0010 Linux proofs: DataStream refreshMode unity (REPLACE, UPSERT, UNKNOWN, MISSING) + scanLiveOrg prompt parity
        const ds360RcPath = path.join(dirs.rcDir, 'sens_ds360.json');
        const dsModeSpecs = [
            { tag: 'ds_mode_replace', freqTag: '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', modeTag: '<refreshMode>REPLACE</refreshMode>' },
            { tag: 'ds_mode_ingest_replace', freqTag: '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', modeTag: '<ingestMode>REPLACE</ingestMode>' },
            { tag: 'ds_mode_upsert', freqTag: '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', modeTag: '<refreshMode>UPSERT</refreshMode>' },
            { tag: 'ds_mode_unknown', freqTag: '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', modeTag: '<refreshMode>CUSTOM_SYNC_MODE</refreshMode>' },
            { tag: 'ds_mode_missing', freqTag: '<refreshFrequency>EVERY_15_MINUTES</refreshFrequency>', modeTag: '' },
            { tag: 'ds_mode_hourly_missing', freqTag: '<refreshFrequency>HOURLY</refreshFrequency>', modeTag: '' }
        ];
        const dsModeDirs = {};
        for (const spec of dsModeSpecs) {
            const mDir = path.join(tmpRoot, spec.tag);
            dsModeDirs[spec.tag] = mDir;
            fs.mkdirSync(path.join(mDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(mDir, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  ${spec.freqTag}\n  ${spec.modeTag}\n</DataStream>\n`,
                'utf8'
            );
            runNodeScript('scripts/sf-credit-leak-scanner.mjs', [
                '--project-dir', mDir,
                '--rate-card', ds360RcPath,
                '--no-delay',
                '--json', path.join(opts.outDir, `linux_mw17_scan_${spec.tag}.json`),
                '--out', path.join(opts.outDir, `linux_mw17_scan_${spec.tag}.html`)
            ]);
            runNodeScript('scripts/cicd-credit-diff.mjs', [
                '--dir', mDir,
                '--rate-card', ds360RcPath,
                '--json', path.join(opts.outDir, `linux_mw17_diff_${spec.tag}.json`),
                '--output', path.join(opts.outDir, `linux_mw17_diff_${spec.tag}.md`)
            ]);
        }

        // MW-16 REV-0011 bidirectional pair diffs (HOURLY REPLACE -> missing mode & 15m missing mode -> REPLACE)
        const dsHourlyReplaceDir = path.join(tmpRoot, 'ds_mode_hourly_replace');
        fs.mkdirSync(path.join(dsHourlyReplaceDir, 'dataStreams'), { recursive: true });
        fs.writeFileSync(
            path.join(dsHourlyReplaceDir, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>HOURLY</refreshFrequency>\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
            'utf8'
        );
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsHourlyReplaceDir,
            '--after-dir', dsModeDirs.ds_mode_hourly_missing,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_hourly_replace_to_missing.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_hourly_replace_to_missing.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsModeDirs.ds_mode_missing,
            '--after-dir', dsModeDirs.ds_mode_replace,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_15m_missing_to_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_15m_missing_to_replace.md')
        ]);

        // MW-16 REV-0012 Linux proofs: missing <refreshFrequency> with REPLACE (both directions) + real file deletion control
        const dsMissingFreqReplaceDir = path.join(tmpRoot, 'ds_missing_freq_replace');
        const dsEmptyDeletedDir = path.join(tmpRoot, 'ds_empty_deleted');
        fs.mkdirSync(path.join(dsMissingFreqReplaceDir, 'dataStreams'), { recursive: true });
        fs.mkdirSync(dsEmptyDeletedDir, { recursive: true });
        fs.writeFileSync(
            path.join(dsMissingFreqReplaceDir, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
            `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
            'utf8'
        );
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsHourlyReplaceDir,
            '--after-dir', dsMissingFreqReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_hourly_replace_to_missing_freq.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_hourly_replace_to_missing_freq.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsMissingFreqReplaceDir,
            '--after-dir', dsHourlyReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_missing_freq_to_hourly_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_missing_freq_to_hourly_replace.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsHourlyReplaceDir,
            '--after-dir', dsEmptyDeletedDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_hourly_replace_deleted.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_hourly_replace_deleted.md')
        ]);

        // MW-16 REV-0013 Linux proofs: valid non-alert schedule transitions (HOURLY<->DAILY, DAILY<->WEEKLY)
        const makeSchedDir = (tag, freqVal) => {
            const d = path.join(tmpRoot, `ds_sched_${tag}`);
            fs.mkdirSync(path.join(d, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(d, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${freqVal}</refreshFrequency>\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            return d;
        };
        const dsDailyReplaceDir = makeSchedDir('daily', 'DAILY');
        const dsWeeklyReplaceDir = makeSchedDir('weekly', 'WEEKLY');
        const dsMonthlyReplaceDir = makeSchedDir('monthly', 'MONTHLY');
        const dsNoneReplaceDir = makeSchedDir('none', 'NONE');

        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsHourlyReplaceDir,
            '--after-dir', dsDailyReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_hourly_to_daily_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_hourly_to_daily_replace.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsDailyReplaceDir,
            '--after-dir', dsHourlyReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_daily_to_hourly_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_daily_to_hourly_replace.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsDailyReplaceDir,
            '--after-dir', dsWeeklyReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_daily_to_weekly_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_daily_to_weekly_replace.md')
        ]);
        runNodeScript('scripts/cicd-credit-diff.mjs', [
            '--before-dir', dsWeeklyReplaceDir,
            '--after-dir', dsDailyReplaceDir,
            '--rate-card', ds360RcPath,
            '--json', path.join(opts.outDir, 'linux_mw16_weekly_to_daily_replace.json'),
            '--output', path.join(opts.outDir, 'linux_mw16_weekly_to_daily_replace.md')
        ]);

        const p20RcPath = path.join(dirs.rcDir, 'sens_prompt20_ctrl.json');
        fs.writeFileSync(p20RcPath, `${JSON.stringify({ ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', promptActionCredits: 20 })}\n`, 'utf8');
        const p40RcPath = path.join(dirs.rcDir, 'sens_prompt40.json');
        const promptTrigBody = `trigger Demo on Case (after insert) { ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('SummaryPrompt', null); }`;
        const ctrlTrigBody = `trigger DemoCtrl on Case (after insert) { System.enqueueJob(new CaseSyncQueueable(Trigger.new)); }`;
        const scannerAbsPath = path.resolve('scripts/sf-credit-leak-scanner.mjs');
        const scannerFullSrc = fs.readFileSync(scannerAbsPath, 'utf8');
        const vmScannerSrc = scannerFullSrc
            .replace(/^#!.*\r?\n/, '')
            .replace(/^import\s+.*?;\s*$/gm, '')
            .replace(/fileURLToPath\(import\.meta\.url\)/g, JSON.stringify(scannerAbsPath))
            .replace(/main\(\)\.catch\([\s\S]*?\);\s*$/, '\n;globalThis.__exports = { scanLocalProject, scanLiveOrg, analyzeInventory, loadRateCard };\n');
        let vmMockQuery = () => ({ ok: true, records: [] });
        const vmCtx = vm.createContext({
            fs, path, os, process, console, URL, Math, Date, JSON, Number, String, Boolean, Array, Object, RegExp, Map, Set, Error, Intl,
            execFileSync: () => { throw new Error('sf CLI disabled in VM parity proof'); },
            fileURLToPath: () => scannerAbsPath
        });
        vm.runInContext(vmScannerSrc, vmCtx, { filename: 'sf-credit-leak-scanner.vm.js' });
        vmCtx.runSfReadOnlyQuery = (_org, soql) => vmMockQuery(soql);
        const vmExp = vmCtx.__exports;

        const trigPromptDir = path.join(tmpRoot, 'trig_prompt');
        const trigCtrlDir = path.join(tmpRoot, 'trig_ctrl');
        fs.mkdirSync(path.join(trigPromptDir, 'triggers'), { recursive: true });
        fs.mkdirSync(path.join(trigCtrlDir, 'triggers'), { recursive: true });
        fs.writeFileSync(path.join(trigPromptDir, 'triggers', 'Demo.trigger'), promptTrigBody, 'utf8');
        fs.writeFileSync(path.join(trigCtrlDir, 'triggers', 'DemoCtrl.trigger'), ctrlTrigBody, 'utf8');

        const evalVmOrg = (name, body, rcFile) => {
            vmMockQuery = (soql) => soql.includes('FROM ApexTrigger')
                ? { ok: true, records: [{ Name: name, TableEnumOrId: 'Case', Status: 'Active', Body: body }] }
                : { ok: true, records: [] };
            return vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), vmExp.loadRateCard(rcFile)).totalMonthlyMarginalCashUsd;
        };
        const evalLocal = (dir, rcFile) =>
            vmExp.analyzeInventory(vmExp.scanLocalProject(dir), vmExp.loadRateCard(rcFile)).totalMonthlyMarginalCashUsd;

        vmMockQuery = (soql) => soql.includes('FROM DataStream')
            ? { ok: true, records: [{ Id: 'ds1', Name: 'Aggressive_Stream', RefreshFrequency: 'EVERY_15_MINUTES', RefreshMode: 'REPLACE', Status: 'Active' }] }
            : { ok: true, records: [] };
        const liveReplaceUsd = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), vmExp.loadRateCard(ds360RcPath)).totalMonthlyMarginalCashUsd;

        vmMockQuery = (soql) => soql.includes('FROM DataStream')
            ? { ok: true, records: [{ Id: 'dsUnk', Name: 'UnkModeStream', RefreshFrequency: 'HOURLY', RefreshMode: null, Status: 'Active' }] }
            : { ok: true, records: [] };
        const liveUnkAnalysis = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), vmExp.loadRateCard(ds360RcPath));

        const parityProof = {
            promptTrigger: {
                localPrompt20Usd: evalLocal(trigPromptDir, p20RcPath),
                liveOrgPrompt20Usd: evalVmOrg('Demo', promptTrigBody, p20RcPath),
                localPrompt40Usd: evalLocal(trigPromptDir, p40RcPath),
                liveOrgPrompt40Usd: evalVmOrg('Demo', promptTrigBody, p40RcPath)
            },
            nonPromptControlTrigger: {
                localPrompt20Usd: evalLocal(trigCtrlDir, p20RcPath),
                liveOrgPrompt20Usd: evalVmOrg('DemoCtrl', ctrlTrigBody, p20RcPath),
                localPrompt40Usd: evalLocal(trigCtrlDir, p40RcPath),
                liveOrgPrompt40Usd: evalVmOrg('DemoCtrl', ctrlTrigBody, p40RcPath)
            },
            liveOrgDataStreamReplaceUsd: liveReplaceUsd,
            liveOrgUnknownModeStream: {
                totalMonthlyCredits: liveUnkAnalysis.totalMonthlyCredits,
                totalMonthlyMarginalCashUsd: liveUnkAnalysis.totalMonthlyMarginalCashUsd,
                totalsPartial: liveUnkAnalysis.totalsPartial
            }
        };
        fs.writeFileSync(path.join(opts.outDir, 'linux_mw17_live_org_parity.json'), `${JSON.stringify(parityProof, null, 2)}\n`, 'utf8');

        // MW-17 REV-0012 Linux proof: ALL 17 frequencies x 3 modes = 51 combinations across Local Scanner, VM scanLiveOrg, and CI Diff
        const rc51Path = path.join(dirs.rcDir, 'mw17_51combo_rc.json');
        fs.writeFileSync(
            rc51Path,
            `${JSON.stringify({ ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 3 })}\n`,
            'utf8'
        );
        const rc51Obj = vmExp.loadRateCard(rc51Path);
        const freqGroups51 = [
            { canonical: 'REAL_TIME', aliases: ['REALTIME', 'REAL_TIME'], runsPerMonth: 43200 },
            { canonical: 'EVERY_5_MINUTES', aliases: ['5_MIN', 'EVERY_5_MINUTES', 'FIVE_MINUTES'], runsPerMonth: 8640 },
            { canonical: 'EVERY_15_MINUTES', aliases: ['15_MIN', 'EVERY_15_MINUTES', 'FIFTEEN_MINUTES'], runsPerMonth: 2880 },
            { canonical: 'EVERY_30_MINUTES', aliases: ['30_MIN', 'EVERY_30_MINUTES', 'THIRTY_MINUTES'], runsPerMonth: 1440 },
            { canonical: 'HOURLY', aliases: ['HOURLY', 'EVERY_HOUR', 'ONE_HOUR'], runsPerMonth: 720 },
            { canonical: 'DAILY', aliases: ['DAILY', 'EVERY_DAY'], runsPerMonth: 30 },
            { canonical: 'WEEKLY', aliases: ['WEEKLY'], runsPerMonth: 4 }
        ];
        const modes51 = ['UPSERT', 'REPLACE', null];
        const matrix51 = [];
        let mismatchCount51 = 0;
        for (const grp of freqGroups51) {
            for (const modeVal of modes51) {
                const expectedScheduledCredits =
                    modeVal === null ? null : grp.runsPerMonth * (modeVal === 'REPLACE' ? 360 : 3);
                let firstLocalUsd;
                let firstLiveUsd;
                let firstDiffCredits;
                let firstDiffVerdict;
                for (let idx = 0; idx < grp.aliases.length; idx += 1) {
                    const alias = grp.aliases[idx];
                    const comboDir = path.join(tmpRoot, `combo51_${alias}_${modeVal || 'missing'}`);
                    fs.mkdirSync(path.join(comboDir, 'dataStreams'), { recursive: true });
                    fs.writeFileSync(
                        path.join(comboDir, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                        `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${alias}</refreshFrequency>\n  ${modeVal ? `<refreshMode>${modeVal}</refreshMode>` : ''}\n</DataStream>\n`,
                        'utf8'
                    );
                    const locAnalysis51 = vmExp.analyzeInventory(vmExp.scanLocalProject(comboDir), rc51Obj);
                    const locUsd = locAnalysis51.totalMonthlyMarginalCashUsd;
                    const locSchedCr = locAnalysis51.scheduledMonthlyCredits;
                    vmMockQuery = (soql) => soql.includes('FROM DataStream')
                        ? { ok: true, records: [{ Id: 'ds51', Name: 'Aggressive_Stream', RefreshFrequency: alias, RefreshMode: modeVal, Status: 'Active' }] }
                        : { ok: true, records: [] };
                    const liveAnalysis51 = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), rc51Obj);
                    const liveUsd = liveAnalysis51.totalMonthlyMarginalCashUsd;
                    const liveSchedCr = liveAnalysis51.scheduledMonthlyCredits;
                    const diffTmpJson = path.join(tmpRoot, `combo51_diff_${alias}_${modeVal || 'missing'}.json`);
                    runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', comboDir, '--rate-card', rc51Path, '--json', diffTmpJson]);
                    const diffObj = JSON.parse(fs.readFileSync(diffTmpJson, 'utf8'));
                    const diffCr = diffObj.summary.netMonthlyDeltaCredits;
                    const diffSchedCr = diffObj.summary.scheduledMonthlyCredits;
                    const diffVerdict = diffObj.summary.verdict;
                    if (
                        locUsd !== liveUsd ||
                        locSchedCr !== expectedScheduledCredits ||
                        liveSchedCr !== expectedScheduledCredits ||
                        diffSchedCr !== expectedScheduledCredits
                    ) {
                        mismatchCount51 += 1;
                    }
                    if (idx === 0) {
                        firstLocalUsd = locUsd;
                        firstLiveUsd = liveUsd;
                        firstDiffCredits = diffCr;
                        firstDiffVerdict = diffVerdict;
                    } else if (locUsd !== firstLocalUsd || liveUsd !== firstLiveUsd || diffCr !== firstDiffCredits || diffVerdict !== firstDiffVerdict) {
                        mismatchCount51 += 1;
                    }
                    matrix51.push({
                        canonicalFrequency: grp.canonical,
                        frequencyAlias: alias,
                        refreshMode: modeVal || 'MISSING',
                        expectedScheduledCredits,
                        scannerLocalScheduledCredits: locSchedCr,
                        scannerLiveOrgScheduledCredits: liveSchedCr,
                        ciDiffScheduledCredits: diffSchedCr,
                        scannerLocalAvoidableLeakUsd: locUsd,
                        scannerLiveOrgAvoidableLeakUsd: liveUsd,
                        ciDiffMonthlyDeltaCredits: diffCr,
                        ciDiffVerdict: diffVerdict
                    });
                }
            }
        }
        const combo51Proof = {
            totalCombinationsTested: matrix51.length,
            mismatchCount: mismatchCount51,
            rateCard: { datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 3, usdPerCredit: 0.005 },
            combinations: matrix51
        };
        fs.writeFileSync(path.join(opts.outDir, 'linux_mw17_51_combo_parity.json'), `${JSON.stringify(combo51Proof, null, 2)}\n`, 'utf8');

        // MW-17 REV-0013 Linux proof: schedule calendar across HOURLY, DAILY, WEEKLY, MONTHLY, and NONE (Local + VM scanLiveOrg)
        const ds360Obj = vmExp.loadRateCard(ds360RcPath);
        const schedRows = [];
        for (const spec of [
            { freq: 'HOURLY', dir: dsHourlyReplaceDir },
            { freq: 'DAILY', dir: dsDailyReplaceDir },
            { freq: 'WEEKLY', dir: dsWeeklyReplaceDir },
            { freq: 'MONTHLY', dir: dsMonthlyReplaceDir },
            { freq: 'NONE', dir: dsNoneReplaceDir }
        ]) {
            const locA = vmExp.analyzeInventory(vmExp.scanLocalProject(spec.dir), ds360Obj);
            vmMockQuery = (soql) => soql.includes('FROM DataStream')
                ? { ok: true, records: [{ Id: `ds-${spec.freq}`, Name: 'Aggressive_Stream', RefreshFrequency: spec.freq, RefreshMode: 'REPLACE', Status: 'Active' }] }
                : { ok: true, records: [] };
            const liveA = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), ds360Obj);
            const locFin4 = locA.findings.find((f) => f.id === 'FIN-004');
            const liveFin4 = liveA.findings.find((f) => f.id === 'FIN-004');
            schedRows.push({
                frequency: spec.freq,
                localMonthlyCredits: locA.totalMonthlyCredits,
                localMonthlyUsd: locA.totalMonthlyMarginalCashUsd,
                liveMonthlyCredits: liveA.totalMonthlyCredits,
                liveMonthlyUsd: liveA.totalMonthlyMarginalCashUsd,
                localScheduledCredits: locFin4 ? locFin4.scheduledMonthlyCredits : null,
                liveScheduledCredits: liveFin4 ? liveFin4.scheduledMonthlyCredits : null,
                manualUsageStatus: locFin4 ? locFin4.manualUsageStatus : null,
                per1kRunsReferenceCredits: locFin4 ? locFin4.per1kRunsReferenceCredits : null,
                per1kRunsReferenceUsd: locFin4 ? locFin4.per1kRunsReferenceUsd : null,
                appliedParameters: locA.rateCardUsage.appliedParameters
            });
        }
        fs.writeFileSync(
            path.join(opts.outDir, 'linux_mw17_schedule_calendar_parity.json'),
            `${JSON.stringify({ rateCard: { datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 0, usdPerCredit: 0.005 }, schedules: schedRows }, null, 2)}\n`,
            'utf8'
        );

        // MW-17 REV-0014 Linux proof: DAILY/WEEKLY/MONTHLY missing mode, NONE+UPSERT/REPLACE/missing, and quantified+unquantified mixtures
        const rev14Matrix = [];
        for (const tc of [
            { tag: 'daily_missing_mode', freq: 'DAILY', mode: null },
            { tag: 'weekly_missing_mode', freq: 'WEEKLY', mode: null },
            { tag: 'monthly_missing_mode', freq: 'MONTHLY', mode: null },
            { tag: 'none_upsert', freq: 'NONE', mode: 'UPSERT' },
            { tag: 'none_replace', freq: 'NONE', mode: 'REPLACE' },
            { tag: 'none_missing_mode', freq: 'NONE', mode: null }
        ]) {
            const cDir = path.join(tmpRoot, `rev14_${tc.tag}`);
            fs.mkdirSync(path.join(cDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(cDir, 'dataStreams', 'Aggressive_Stream.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${tc.freq}</refreshFrequency>\n  ${tc.mode ? `<refreshMode>${tc.mode}</refreshMode>` : ''}\n</DataStream>\n`,
                'utf8'
            );
            const locA = vmExp.analyzeInventory(vmExp.scanLocalProject(cDir), rc51Obj);
            vmMockQuery = (soql) => soql.includes('FROM DataStream')
                ? { ok: true, records: [{ Id: `ds-${tc.tag}`, Name: 'Aggressive_Stream', RefreshFrequency: tc.freq, RefreshMode: tc.mode, Status: 'Active' }] }
                : { ok: true, records: [] };
            const liveA = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), rc51Obj);
            const dJson = path.join(tmpRoot, `rev14_diff_${tc.tag}.json`);
            runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', cDir, '--rate-card', rc51Path, '--json', dJson]);
            const dObj = JSON.parse(fs.readFileSync(dJson, 'utf8'));
            const fin4 = locA.findings.find((f) => f.id === 'FIN-004');
            rev14Matrix.push({
                case: tc.tag,
                frequency: tc.freq,
                refreshMode: tc.mode || 'MISSING',
                localQuantificationStatus: locA.quantificationStatus,
                liveQuantificationStatus: liveA.quantificationStatus,
                ciQuantificationStatus: dObj.summary.quantificationStatus,
                localMonthlyUsd: locA.totalMonthlyMarginalCashUsd,
                liveMonthlyUsd: liveA.totalMonthlyMarginalCashUsd,
                ciMonthlyDeltaUsd: dObj.summary.netMonthlyMarginalCashDeltaUsd,
                localScheduledCredits: locA.scheduledMonthlyCredits,
                liveScheduledCredits: liveA.scheduledMonthlyCredits,
                ciScheduledCredits: dObj.summary.scheduledMonthlyCredits,
                manualOnDemandCount: locA.manualOnDemandDataStreamCount,
                per1kRunsReferenceCredits: fin4 ? fin4.per1kRunsReferenceCredits : null,
                appliedParameters: locA.rateCardUsage.appliedParameters,
                ciVerdict: dObj.summary.verdict
            });
        }
        const rev14Mixtures = [];
        for (const ms of [
            { tag: 'mix_hourly_replace_plus_daily_missing', extraFreq: 'DAILY', extraMode: null },
            { tag: 'mix_hourly_replace_plus_none_upsert', extraFreq: 'NONE', extraMode: 'UPSERT' },
            { tag: 'mix_hourly_replace_plus_none_missing', extraFreq: 'NONE', extraMode: null }
        ]) {
            const mDir = path.join(tmpRoot, `rev14_${ms.tag}`);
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
            const locM = vmExp.analyzeInventory(vmExp.scanLocalProject(mDir), rc51Obj);
            vmMockQuery = (soql) => soql.includes('FROM DataStream')
                ? {
                      ok: true,
                      records: [
                          { Id: 'ds-hr', Name: 'Hourly_Replace', RefreshFrequency: 'HOURLY', RefreshMode: 'REPLACE', Status: 'Active' },
                          { Id: 'ds-ex', Name: 'Extra_Stream', RefreshFrequency: ms.extraFreq, RefreshMode: ms.extraMode, Status: 'Active' }
                      ]
                  }
                : { ok: true, records: [] };
            const liveM = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), rc51Obj);
            const dmJson = path.join(tmpRoot, `rev14_diff_${ms.tag}.json`);
            runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', mDir, '--rate-card', rc51Path, '--json', dmJson]);
            const dmObj = JSON.parse(fs.readFileSync(dmJson, 'utf8'));
            rev14Mixtures.push({
                case: ms.tag,
                localQuantificationStatus: locM.quantificationStatus,
                liveQuantificationStatus: liveM.quantificationStatus,
                ciQuantificationStatus: dmObj.summary.quantificationStatus,
                localTotalsPartial: locM.totalsPartial,
                liveTotalsPartial: liveM.totalsPartial,
                ciTotalsPartial: dmObj.summary.totalsPartial,
                localPartialSubtotalCredits: locM.quantifiedSubtotalMonthlyCredits,
                localPartialSubtotalUsd: locM.quantifiedSubtotalMonthlyMarginalCashUsd,
                livePartialSubtotalUsd: liveM.quantifiedSubtotalMonthlyMarginalCashUsd,
                ciPartialSubtotalUsd: dmObj.summary.quantifiedSubtotalMonthlyDeltaUsd,
                localScheduledCredits: locM.scheduledMonthlyCredits,
                liveScheduledCredits: liveM.scheduledMonthlyCredits,
                ciScheduledCredits: dmObj.summary.scheduledMonthlyCredits,
                manualOnDemandCount: locM.manualOnDemandDataStreamCount,
                ciVerdict: dmObj.summary.verdict
            });
        }
        const rev15RoutineChecks = [];
        for (const rt of [
            { tag: 'daily_upsert_alone', freq: 'DAILY', mode: 'UPSERT', addDailyMissing: false, addHourlyReplace: false },
            { tag: 'weekly_upsert_alone', freq: 'WEEKLY', mode: 'UPSERT', addDailyMissing: false, addHourlyReplace: false },
            { tag: 'monthly_upsert_alone', freq: 'MONTHLY', mode: 'UPSERT', addDailyMissing: false, addHourlyReplace: false },
            { tag: 'daily_upsert_plus_daily_missing', freq: 'DAILY', mode: 'UPSERT', addDailyMissing: true, addHourlyReplace: false },
            { tag: 'weekly_upsert_plus_daily_missing', freq: 'WEEKLY', mode: 'UPSERT', addDailyMissing: true, addHourlyReplace: false },
            { tag: 'monthly_upsert_plus_daily_missing', freq: 'MONTHLY', mode: 'UPSERT', addDailyMissing: true, addHourlyReplace: false },
            { tag: 'hourly_replace_plus_daily_upsert', freq: 'DAILY', mode: 'UPSERT', addDailyMissing: false, addHourlyReplace: true }
        ]) {
            const rDir = path.join(tmpRoot, `rev15_${rt.tag}`);
            fs.mkdirSync(path.join(rDir, 'dataStreams'), { recursive: true });
            const liveRecs = [];
            fs.writeFileSync(
                path.join(rDir, 'dataStreams', 'Routine_Upsert.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${rt.freq}</refreshFrequency>\n  <refreshMode>${rt.mode}</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            liveRecs.push({ Id: 'ds-rt', Name: 'Routine_Upsert', RefreshFrequency: rt.freq, RefreshMode: rt.mode, Status: 'Active' });
            if (rt.addDailyMissing) {
                fs.writeFileSync(
                    path.join(rDir, 'dataStreams', 'Daily_Missing.dataStream-meta.xml'),
                    `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n</DataStream>\n`,
                    'utf8'
                );
                liveRecs.push({ Id: 'ds-dm', Name: 'Daily_Missing', RefreshFrequency: 'DAILY', RefreshMode: null, Status: 'Active' });
            }
            if (rt.addHourlyReplace) {
                fs.writeFileSync(
                    path.join(rDir, 'dataStreams', 'Hourly_Replace.dataStream-meta.xml'),
                    `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>HOURLY</refreshFrequency>\n  <refreshMode>REPLACE</refreshMode>\n</DataStream>\n`,
                    'utf8'
                );
                liveRecs.push({ Id: 'ds-hr', Name: 'Hourly_Replace', RefreshFrequency: 'HOURLY', RefreshMode: 'REPLACE', Status: 'Active' });
            }
            const locR = vmExp.analyzeInventory(vmExp.scanLocalProject(rDir), rc51Obj);
            vmMockQuery = (soql) => soql.includes('FROM DataStream') ? { ok: true, records: liveRecs } : { ok: true, records: [] };
            const liveR = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), rc51Obj);
            const drJson = path.join(tmpRoot, `rev15_diff_${rt.tag}.json`);
            runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', rDir, '--rate-card', rc51Path, '--json', drJson]);
            const drObj = JSON.parse(fs.readFileSync(drJson, 'utf8'));
            rev15RoutineChecks.push({
                case: rt.tag,
                localAvoidableLeakCredits: locR.totalMonthlyCredits,
                localScheduledCredits: locR.scheduledMonthlyCredits,
                liveScheduledCredits: liveR.scheduledMonthlyCredits,
                ciScheduledCredits: drObj.summary.scheduledMonthlyCredits,
                localQuantifiedSubtotalCredits: locR.quantifiedSubtotalMonthlyCredits,
                liveQuantifiedSubtotalCredits: liveR.quantifiedSubtotalMonthlyCredits,
                ciQuantifiedSubtotalCredits: drObj.summary.quantifiedSubtotalMonthlyDeltaCredits,
                localTotalsPartial: locR.totalsPartial,
                liveTotalsPartial: liveR.totalsPartial,
                ciTotalsPartial: drObj.summary.totalsPartial,
                localQuantificationStatus: locR.quantificationStatus,
                ciQuantificationStatus: drObj.summary.quantificationStatus,
                ciVerdict: drObj.summary.verdict
            });
        }
        fs.writeFileSync(
            path.join(opts.outDir, 'linux_mw17_missing_mode_none_and_mix_parity.json'),
            `${JSON.stringify({ rateCard: { datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 3, usdPerCredit: 0.005 }, singleCases: rev14Matrix, mixtures: rev14Mixtures, routineIncrementalAndMixtures: rev15RoutineChecks }, null, 2)}\n`,
            'utf8'
        );

        // MW-17 REV-0016 Linux proof: fractional rates (0.25, 3.125, and integer 3 across 1 and 100 distinct streams)
        // plus zero-rate known stream (HOURLY UPSERT @ 0 and DAILY UPSERT @ 0) mixed with DAILY missing mode across Local, VM scanLiveOrg, and CI Diff
        const rev16FractionalChecks = [];
        let rev16Mismatches = 0;
        for (const fc of [
            { tag: 'monthly_upsert_1x_025', freq: 'MONTHLY', count: 1, incRate: 0.25, expectedCredits: 0.25, expectedUsd: 0.00125 },
            { tag: 'monthly_upsert_100x_025', freq: 'MONTHLY', count: 100, incRate: 0.25, expectedCredits: 25, expectedUsd: 0.125 },
            { tag: 'daily_upsert_1x_3125', freq: 'DAILY', count: 1, incRate: 3.125, expectedCredits: 93.75, expectedUsd: 0.46875 },
            { tag: 'daily_upsert_100x_3125', freq: 'DAILY', count: 100, incRate: 3.125, expectedCredits: 9375, expectedUsd: 46.875 },
            { tag: 'daily_upsert_1x_3', freq: 'DAILY', count: 1, incRate: 3, expectedCredits: 90, expectedUsd: 0.45 },
            { tag: 'daily_upsert_100x_3', freq: 'DAILY', count: 100, incRate: 3, expectedCredits: 9000, expectedUsd: 45 }
        ]) {
            const fcRcPath = path.join(dirs.rcDir, `rev16_${fc.tag}.json`);
            fs.writeFileSync(
                fcRcPath,
                `${JSON.stringify({ ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: fc.incRate })}\n`,
                'utf8'
            );
            const fcRcObj = vmExp.loadRateCard(fcRcPath);
            const fcDir = path.join(tmpRoot, `rev16_${fc.tag}`);
            fs.mkdirSync(path.join(fcDir, 'dataStreams'), { recursive: true });
            const fcRecs = [];
            for (let i = 1; i <= fc.count; i += 1) {
                const nm = `Stream_${fc.tag}_${String(i).padStart(3, '0')}`;
                fs.writeFileSync(
                    path.join(fcDir, 'dataStreams', `${nm}.dataStream-meta.xml`),
                    `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${fc.freq}</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
                    'utf8'
                );
                fcRecs.push({ Id: `ds-${fc.tag}-${i}`, Name: nm, RefreshFrequency: fc.freq, RefreshMode: 'UPSERT', Status: 'Active' });
            }
            const locF = vmExp.analyzeInventory(vmExp.scanLocalProject(fcDir), fcRcObj);
            vmMockQuery = (soql) => (soql.includes('FROM DataStream') ? { ok: true, records: fcRecs } : { ok: true, records: [] });
            const liveF = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), fcRcObj);
            const dfJson = path.join(tmpRoot, `rev16_diff_${fc.tag}.json`);
            runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', fcDir, '--rate-card', fcRcPath, '--json', dfJson]);
            const dfObj = JSON.parse(fs.readFileSync(dfJson, 'utf8'));
            const rowMatches =
                locF.totalMonthlyCredits === 0 &&
                liveF.totalMonthlyCredits === 0 &&
                locF.scheduledMonthlyCredits === fc.expectedCredits &&
                liveF.scheduledMonthlyCredits === fc.expectedCredits &&
                dfObj.summary.scheduledMonthlyCredits === fc.expectedCredits &&
                locF.scheduledMonthlyMarginalCashUsd === fc.expectedUsd &&
                liveF.scheduledMonthlyMarginalCashUsd === fc.expectedUsd &&
                dfObj.summary.netMonthlyMarginalCashDeltaUsd === fc.expectedUsd;
            if (!rowMatches) rev16Mismatches += 1;
            rev16FractionalChecks.push({
                case: fc.tag,
                frequency: fc.freq,
                streamCount: fc.count,
                incrementalCreditsPerRun: fc.incRate,
                expectedScheduledCredits: fc.expectedCredits,
                expectedScheduledUsd: fc.expectedUsd,
                localAvoidableLeakCredits: locF.totalMonthlyCredits,
                liveAvoidableLeakCredits: liveF.totalMonthlyCredits,
                localScheduledCredits: locF.scheduledMonthlyCredits,
                liveScheduledCredits: liveF.scheduledMonthlyCredits,
                ciScheduledCredits: dfObj.summary.scheduledMonthlyCredits,
                localScheduledUsd: locF.scheduledMonthlyMarginalCashUsd,
                liveScheduledUsd: liveF.scheduledMonthlyMarginalCashUsd,
                ciScheduledUsd: dfObj.summary.netMonthlyMarginalCashDeltaUsd,
                ciVerdict: dfObj.summary.verdict,
                exactParity: rowMatches
            });
        }

        const rev16ZeroRcPath = path.join(dirs.rcDir, 'rev16_zero_inc.json');
        fs.writeFileSync(
            rev16ZeroRcPath,
            `${JSON.stringify({ ...baseCard, commitmentBasis: 'MARGINAL_OVERAGE', datastreamFullRefreshCreditsPerRun: 360, datastreamIncrementalCreditsPerRun: 0 })}\n`,
            'utf8'
        );
        const rev16ZeroRcObj = vmExp.loadRateCard(rev16ZeroRcPath);
        const rev16ZeroMixChecks = [];
        for (const knownFreq of ['HOURLY', 'DAILY']) {
            const zDir = path.join(tmpRoot, `rev16_zero_${knownFreq.toLowerCase()}_mix`);
            fs.mkdirSync(path.join(zDir, 'dataStreams'), { recursive: true });
            fs.writeFileSync(
                path.join(zDir, 'dataStreams', 'Known_Zero_Upsert.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>${knownFreq}</refreshFrequency>\n  <refreshMode>UPSERT</refreshMode>\n</DataStream>\n`,
                'utf8'
            );
            fs.writeFileSync(
                path.join(zDir, 'dataStreams', 'Daily_Missing.dataStream-meta.xml'),
                `<?xml version="1.0" encoding="UTF-8"?>\n<DataStream xmlns="http://soap.sforce.com/2006/04/metadata">\n  <refreshFrequency>DAILY</refreshFrequency>\n</DataStream>\n`,
                'utf8'
            );
            const locZ = vmExp.analyzeInventory(vmExp.scanLocalProject(zDir), rev16ZeroRcObj);
            vmMockQuery = (soql) =>
                soql.includes('FROM DataStream')
                    ? {
                          ok: true,
                          records: [
                              { Id: 'ds-z1', Name: 'Known_Zero_Upsert', RefreshFrequency: knownFreq, RefreshMode: 'UPSERT', Status: 'Active' },
                              { Id: 'ds-z2', Name: 'Daily_Missing', RefreshFrequency: 'DAILY', RefreshMode: null, Status: 'Active' }
                          ]
                      }
                    : { ok: true, records: [] };
            const liveZ = vmExp.analyzeInventory(vmExp.scanLiveOrg('mock-org'), rev16ZeroRcObj);
            const dzJson = path.join(tmpRoot, `rev16_zero_${knownFreq.toLowerCase()}_diff.json`);
            runNodeScript('scripts/cicd-credit-diff.mjs', ['--dir', zDir, '--rate-card', rev16ZeroRcPath, '--json', dzJson]);
            const dzObj = JSON.parse(fs.readFileSync(dzJson, 'utf8'));
            const zMatches =
                locZ.quantificationStatus === 'PARTIAL_SUBTOTAL' &&
                liveZ.quantificationStatus === 'PARTIAL_SUBTOTAL' &&
                dzObj.summary.quantificationStatus === 'PARTIAL_SUBTOTAL' &&
                locZ.scheduledMonthlyCredits === null &&
                liveZ.scheduledMonthlyCredits === null &&
                dzObj.summary.scheduledMonthlyCredits === null &&
                locZ.quantifiedSubtotalMonthlyCredits === 0 &&
                liveZ.quantifiedSubtotalMonthlyCredits === 0 &&
                dzObj.summary.quantifiedSubtotalMonthlyDeltaCredits === 0;
            if (!zMatches) rev16Mismatches += 1;
            rev16ZeroMixChecks.push({
                case: `${knownFreq.toLowerCase()}_upsert_zero_plus_daily_missing`,
                localQuantificationStatus: locZ.quantificationStatus,
                liveQuantificationStatus: liveZ.quantificationStatus,
                ciQuantificationStatus: dzObj.summary.quantificationStatus,
                localScheduledCredits: locZ.scheduledMonthlyCredits,
                liveScheduledCredits: liveZ.scheduledMonthlyCredits,
                ciScheduledCredits: dzObj.summary.scheduledMonthlyCredits,
                localQuantifiedSubtotalCredits: locZ.quantifiedSubtotalMonthlyCredits,
                liveQuantifiedSubtotalCredits: liveZ.quantifiedSubtotalMonthlyCredits,
                ciQuantifiedSubtotalCredits: dzObj.summary.quantifiedSubtotalMonthlyDeltaCredits,
                ciVerdict: dzObj.summary.verdict,
                exactParity: zMatches
            });
        }
        fs.writeFileSync(
            path.join(opts.outDir, 'linux_mw17_fractional_and_zero_mix_parity.json'),
            `${JSON.stringify({ totalChecks: rev16FractionalChecks.length + rev16ZeroMixChecks.length, mismatchCount: rev16Mismatches, fractionalCases: rev16FractionalChecks, zeroRateMixCases: rev16ZeroMixChecks }, null, 2)}\n`,
            'utf8'
        );

        const buildMeta = {
            buildId: opts.buildId,
            commitSha: opts.commitSha,
            sourceTreeFileCount: provenance.fileCount,
            sourceTreeRootSha256: provenance.rootSha256,
            nodeVersion: process.version,
            platform: `${os.type()} ${os.release()} ${os.arch()}`,
            timestampUtc: new Date().toISOString()
        };
        fs.writeFileSync(path.join(opts.outDir, 'build-provenance.json'), `${JSON.stringify(buildMeta, null, 2)}\n`, 'utf8');
        console.log(`LINUX_AUDIT_EVIDENCE_OK=TRUE FILES=${provenance.fileCount}`);
    } finally {
        fs.rmSync(tmpRoot, { recursive: true, force: true });
    }
}

main();
