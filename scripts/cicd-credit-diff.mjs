#!/usr/bin/env node
/**
 * Pre-Deploy CI/CD Credit-Diff Estimator (v2.5.1)
 * ------------------------------------------------------------------------
 * License: MIT — see LICENSE-MIT-CLI.txt (covers standalone CLI diagnostic
 *          utilities ONLY; force-app/ 2GP managed package is proprietary under
 *          separate license).
 * 100% Local Zero-Egress Static Analyzer for Salesforce Agentforce & Data 360 PRs.
 * Zero external npm dependencies (pure Node.js >= 20 ESM).
 *
 * Supports true before-vs-after diffing (--git-diff <baseRef> with ACMRD including
 * deletions and renames, or --before-dir <dir> --after-dir <dir>) as well as
 * single-snapshot static scans (--dir / --files), --mode advisory, --monthly-volume unknown,
 * and customer-supplied --rate-card <json>.
 *
 * Rules:
 *  1. RULE-01-UNFILTERED-DML-AI-FANOUT : Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard)
 *  2. RULE-02-ASYNC-RECURSION-LOOP     : Queueable self-chaining, Platform Events in loops,
 *                                        Flow loops calling Prompt Builder / GenAI actions
 *  3. RULE-03-AGGRESSIVE-DATASTREAM    : High-frequency FULL_REFRESH Data 360 streams (tiered consumption)
 *  4. RULE-04-MISSING-FINOPS-GUARDRAIL : Credit-bearing customer Apex/Flow/GenAiFunction/Prompt missing
 *                                        FinOpsGuardrailService.checkBudget() / FinOpsGuardrailFacade wrapper
 *
 * Honest Rate Card Notice:
 *  - Standard Agentforce Action: 20 Flex Credits (prod list) / 16 (sandbox list)
 *  - Applicable Voice Action: 30 Flex Credits (prod list; voice may also meter per-minute)
 *  - Registered External / Third-Party Simple Agent: 2 Flex Credits where applicable
 *    (does NOT mean every Agentforce Flow universally jumps 2 -> 20 / 10x)
 *  - Data 360: tiered consumption (credits depend on row volume and contract tier)
 *  - Default USD 500 / 100,000 Flex Credits (USD 0.005/credit) is ILLUSTRATIVE_LIST_PRICING_UNVERIFIED
 *    until customer supplies contracted rates via --rate-card <json>.
 */

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';

const VERSION = '2.5.1';

const DEFAULT_RATE_CARD = Object.freeze({
    USD_PER_CREDIT: 0.005, // USD 500 per 100,000 Flex Credits (public list reference)
    PACK_SIZE_CREDITS: 100000,
    PACK_PRICE_USD: 500,
    STANDARD_ACTION_CREDITS: 20, // Standard Agentforce action (prod)
    VOICE_ACTION_CREDITS: 30, // Applicable voice Agentforce action (prod)
    SANDBOX_ACTION_CREDITS: 16, // Sandbox Agentforce action (shared pool)
    REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS: 2, // Registered external/simple agent metering where applicable
    PROMPT_LOOP_AVG_ITERATIONS: 25,
    PROMPT_ACTION_CREDITS: 20,
    ASYNC_RECURSION_RUNAWAY_FACTOR: 40,
    DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN: 180,
    DATASTREAM_INCREMENTAL_CREDITS_PER_RUN: 25,
    DATA_360_TIER_MODEL: 'UNSPECIFIED_ILLUSTRATIVE',
    DATA_360_TIER_MULTIPLIER: 1.0,
    DATA_360_USD_PER_CREDIT: 0.005,
    COMMITMENT_BASIS: 'UNSPECIFIED_ILLUSTRATIVE',
    MARGINAL_CASH_FACTOR: 1.0,
    EFFECTIVE_DATE: '2026-01-15',
    EXPIRES_AT: null,
    VALIDITY_STATUS: 'UNVERIFIED_DEFAULT',
    RATE_CARD_STATUS: 'ILLUSTRATIVE_LIST_PRICING_UNVERIFIED',
    SOURCE: 'Default Public Salesforce List Reference (Unverified — Supply --rate-card for Contract Rates)'
});

const VALID_COMMITMENT_BASIS = new Set([
    'MARGINAL_OVERAGE',
    'PREPAID_UNUSED',
    'PREPAID_POOL',
    'AELA_FLAT',
    'INCLUDED_ENTITLEMENT',
    'HYBRID',
    'PARTIAL_OVERAGE'
]);

function parseStrictIsoDate(raw) {
    if (typeof raw !== 'string') return null;
    const trimmed = raw.trim();
    const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(trimmed);
    if (!match) return null;
    const year = Number(match[1]);
    const month = Number(match[2]);
    const day = Number(match[3]);
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    const dt = new Date(Date.UTC(year, month - 1, day));
    if (dt.getUTCFullYear() !== year || dt.getUTCMonth() + 1 !== month || dt.getUTCDate() !== day) {
        return null;
    }
    return trimmed;
}

function toStrictJsonNumber(rawValue) {
    return typeof rawValue === 'number' && Number.isFinite(rawValue) ? rawValue : NaN;
}

function resolveRateCardField(raw, ...keys) {
    let found = false;
    let firstVal;
    const presentKeys = [];
    let conflict = false;
    for (const key of keys) {
        if (Object.prototype.hasOwnProperty.call(raw, key)) {
            presentKeys.push(key);
            const candidate = raw[key];
            if (!found) {
                found = true;
                firstVal = candidate;
            } else {
                const bothStrings = typeof candidate === 'string' && typeof firstVal === 'string';
                const sameVal = bothStrings
                    ? candidate.trim() === firstVal.trim()
                    : typeof candidate === typeof firstVal && candidate === firstVal;
                if (!sameVal) {
                    conflict = true;
                }
            }
        }
    }
    return { present: found, value: conflict ? undefined : firstVal, conflict, keys: presentKeys };
}

function resolveMarginalCashFactor(commitmentBasis, marginalField, missingFields, commitmentConflict = false) {
    const field =
        marginalField && typeof marginalField === 'object' && Object.prototype.hasOwnProperty.call(marginalField, 'present')
            ? marginalField
            : { present: marginalField !== undefined, value: marginalField, conflict: false, keys: [] };
    if (field.conflict) {
        missingFields.push(`marginalCashFactor (conflicting alias values: ${field.keys.join(', ')})`);
        return null;
    }
    if (commitmentConflict) {
        return null;
    }
    const upper = String(commitmentBasis || '').trim().toUpperCase();
    const rawFactor = field.value;
    if (field.present && (rawFactor === null || (typeof rawFactor === 'string' && rawFactor.trim() === ''))) {
        missingFields.push('marginalCashFactor (explicit null/empty invalid; omit key or supply a valid JSON number)');
        return null;
    }
    const isMissingFactor = !field.present;
    if (!upper) return 1.0;
    if (!VALID_COMMITMENT_BASIS.has(upper)) {
        missingFields.push(
            `commitmentBasis (unsupported value "${upper}"; expected MARGINAL_OVERAGE, PREPAID_UNUSED, AELA_FLAT, or HYBRID)`
        );
        return null;
    }
    if (upper === 'MARGINAL_OVERAGE') {
        if (!isMissingFactor) {
            const n = toStrictJsonNumber(rawFactor);
            if (n !== 1) {
                missingFields.push('marginalCashFactor (must be JSON number 1 when commitmentBasis is MARGINAL_OVERAGE)');
                return null;
            }
        }
        return 1.0;
    }
    if (upper === 'PREPAID_UNUSED' || upper === 'PREPAID_POOL' || upper === 'AELA_FLAT' || upper === 'INCLUDED_ENTITLEMENT') {
        if (!isMissingFactor) {
            const n = toStrictJsonNumber(rawFactor);
            if (n !== 0) {
                missingFields.push(`marginalCashFactor (must be JSON number 0 when commitmentBasis is ${upper})`);
                return null;
            }
        }
        return 0.0;
    }
    // HYBRID / PARTIAL_OVERAGE (MW-17): NEVER invent 0.5 and NEVER coerce boolean/array/object via Number()!
    if (isMissingFactor) {
        missingFields.push('marginalCashFactor (required explicit numeric factor in [0, 1] for HYBRID commitmentBasis)');
        return null;
    }
    const f = toStrictJsonNumber(rawFactor);
    if (!Number.isFinite(f) || f < 0 || f > 1) {
        missingFields.push('marginalCashFactor (invalid type or out of range; must be a JSON number between 0 and 1 for HYBRID commitmentBasis)');
        return null;
    }
    return f;
}

const SUPPORTED_SUFFIXES = [
    '.flow-meta.xml',
    '.cls',
    '.trigger',
    '.genAiFunction-meta.xml',
    '.promptTemplate-meta.xml',
    '.dataStream-meta.xml'
];

const SEVERITY_RANK = Object.freeze({ PASS: 0, WARN: 1, BLOCK: 2 });

const CORE_FRAMEWORK_FILES = new Set([
    'agentkillswitchhelper.cls',
    'agentkillswitchqueueable.cls',
    'agentkillswitchverificationloader.cls',
    'agentkillswitchverifier.cls',
    'botactivationresult.cls',
    'cfochargebackmodelhelper.cls',
    'cfochargebackqueueable.cls',
    'cfochargebackrolluphelper.cls',
    'connectapibotactivationgateway.cls',
    'defaultsqlquerygateway.cls',
    'digitalwalletanomalyhelper.cls',
    'digitalwalletcardparser.cls',
    'digitalwalletsqlbuilder.cls',
    'digitalwallettelemetryhelper.cls',
    'digitalwallettelemetryservice.cls',
    'finopsagentcircuitcarddto.cls',
    'finopsalertdeliveryhelper.cls',
    'finopsalertdispatcher.cls',
    'finopsalertitemdto.cls',
    'finopsalertsanitizer.cls',
    'finopsanomalywatchdogscheduler.cls',
    'finopsauditlogdto.cls',
    'finopsbudgetcounterhelper.cls',
    'finopsbudgetcounterstore.cls',
    'finopscachepartitionresolver.cls',
    'finopschargebackmatrixdto.cls',
    'finopschargebackrowdto.cls',
    'finopscircuitactiondto.cls',
    'finopscircuittriptrigger.trigger',
    'finopscircuittriptriggerhandler.cls',
    'finopscommandaudithelper.cls',
    'finopscommandcircuithelper.cls',
    'finopscommandcontroller.cls',
    'finopscommandfinancehelper.cls',
    'finopscommandsummarydto.cls',
    'finopscommandsummaryhelper.cls',
    'finopsdisputepacketdto.cls',
    'finopsguardrailbatchhelper.cls',
    'finopsguardrailcachehelper.cls',
    'finopsguardrailcontrolhelper.cls',
    'finopsguardraildecisionhelper.cls',
    'finopsguardrailevaluator.cls',
    'finopsguardrailfacade.cls',
    'finopsguardrailpolicyhelper.cls',
    'finopsguardrailruntimehelper.cls',
    'finopsguardrailservice.cls',
    'finopsinvoicediscrepancydto.cls',
    'finopspostinstallhandler.cls',
    'finopsreadinessitemdto.cls',
    'finopsreconciliationresultdto.cls',
    'finopsstoragehealthdto.cls',
    'finopsstorageretentionbatch.cls',
    'finopsstorageretentionscheduler.cls',
    'finopsusagepulsetrigger.trigger',
    'finopsusagepulsetriggerhandler.cls',
    'finopswalletcarddto.cls',
    'finopswatchdoghelper.cls',
    'finopswatchdogstatehelper.cls',
    'ibotactivationgateway.cls',
    'invoicedisputeaudithelper.cls',
    'invoicedisputeauditservice.cls',
    'invoicedisputeevidencehelper.cls',
    'isqlquerygateway.cls',
    'meterward_budget_check_subflow.flow-meta.xml'
]);

function formatNumber(num, decimals = 0) {
    if (num === null || num === undefined || Number.isNaN(Number(num))) return 'N/A';
    return Number(num).toLocaleString('en-US', {
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals
    });
}

function formatSignedNumber(num, decimals = 0) {
    if (num === null || num === undefined || Number.isNaN(Number(num))) return 'N/A (volume unknown)';
    const n = Number(num);
    if (n > 0) return `+${formatNumber(n, decimals)}`;
    if (n < 0) return `-${formatNumber(Math.abs(n), decimals)}`;
    return formatNumber(0, decimals);
}

function formatUsd(amount) {
    if (amount === null || amount === undefined || Number.isNaN(Number(amount))) return 'N/A';
    const n = Number(amount);
    const sign = n < 0 ? '-' : '';
    return `${sign}USD ${formatNumber(Math.abs(n), 2)}`;
}

function formatSignedUsd(amount) {
    if (amount === null || amount === undefined || Number.isNaN(Number(amount))) {
        return 'N/A (volume or marginal factor unknown)';
    }
    const n = Number(amount);
    if (n > 0) return `+USD ${formatNumber(n, 2)}`;
    if (n < 0) return `-USD ${formatNumber(Math.abs(n), 2)}`;
    return 'USD 0.00';
}

function loadRateCard(rateCardPath) {
    if (!rateCardPath) {
        return { ...DEFAULT_RATE_CARD, MISSING_FIELDS: [] };
    }
    const absPath = path.resolve(rateCardPath);
    if (!fs.existsSync(absPath)) {
        throw new Error(`Rate card JSON file not found: ${absPath}`);
    }
    let raw;
    try {
        raw = JSON.parse(fs.readFileSync(absPath, 'utf8'));
    } catch (err) {
        throw new Error(`Invalid JSON in --rate-card "${absPath}": ${err.message}`);
    }
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
        throw new Error(`Invalid --rate-card "${absPath}": root JSON value must be an object.`);
    }

    // MW-17: Strict contract verification — calendar validity, vigencia/expiry, pricing coherence,
    // key-presence alias resolution (never turning explicit null into key omission via ??),
    // unified quantity bounds (>= 1 for standard/voice/sandbox/prompt/fullRefresh, >= 0 for external/incremental,
    // > 0 for prices/multipliers), and commitment basis (Consumption Valuation vs Marginal Cash).
    const missingFields = [];
    const invalidQuantityFields = [];
    const usdField = resolveRateCardField(raw, 'usdPerCredit', 'USD_PER_CREDIT');
    const packSizeField = resolveRateCardField(raw, 'packSizeCredits', 'PACK_SIZE_CREDITS');
    const packPriceField = resolveRateCardField(raw, 'packPriceUsd', 'PACK_PRICE_USD');
    const parsedUsd = toStrictJsonNumber(usdField.value);
    const parsedPackSize = toStrictJsonNumber(packSizeField.value);
    const parsedPackPrice = toStrictJsonNumber(packPriceField.value);
    const hasUsd = usdField.present && Number.isFinite(parsedUsd) && parsedUsd > 0;
    const hasPack =
        packSizeField.present &&
        packPriceField.present &&
        Number.isFinite(parsedPackSize) &&
        parsedPackSize > 0 &&
        Number.isFinite(parsedPackPrice) &&
        parsedPackPrice > 0;
    if (usdField.present && !hasUsd) {
        missingFields.push('usdPerCredit (invalid type or must be JSON number > 0)');
        invalidQuantityFields.push('usdPerCredit');
    }
    if (packSizeField.present && !(Number.isFinite(parsedPackSize) && parsedPackSize > 0)) {
        missingFields.push('packSizeCredits (invalid type or must be JSON number > 0)');
        invalidQuantityFields.push('packSizeCredits');
    }
    if (packPriceField.present && !(Number.isFinite(parsedPackPrice) && parsedPackPrice > 0)) {
        missingFields.push('packPriceUsd (invalid type or must be JSON number > 0)');
        invalidQuantityFields.push('packPriceUsd');
    }
    if (!hasUsd && !hasPack) {
        missingFields.push('usdPerCredit (or packSizeCredits + packPriceUsd)');
    }
    if (hasUsd && hasPack) {
        const derived = parsedPackPrice / parsedPackSize;
        const tol = Math.max(1e-7, derived * 1e-4);
        if (Math.abs(parsedUsd - derived) > tol) {
            missingFields.push(
                `pricing coherence mismatch (usdPerCredit=${parsedUsd} != packPriceUsd/packSizeCredits=${derived.toFixed(6)})`
            );
        }
    }

    const todayUtc = new Date().toISOString().slice(0, 10);
    const effDateField = resolveRateCardField(raw, 'effectiveDate', 'EFFECTIVE_DATE');
    const rawEffStr = !effDateField.conflict && typeof effDateField.value === 'string' ? effDateField.value.trim() : '';
    const validEffDate = parseStrictIsoDate(rawEffStr);
    if (effDateField.conflict) {
        missingFields.push(`effectiveDate (conflicting alias values: ${effDateField.keys.join(', ')})`);
    } else if (!validEffDate) {
        missingFields.push(
            rawEffStr
                ? `effectiveDate (invalid calendar date "${rawEffStr}")`
                : 'effectiveDate (YYYY-MM-DD)'
        );
    }

    const expField = resolveRateCardField(raw, 'expiresAt', 'validUntil', 'expirationDate', 'EXPIRES_AT');
    let validExpiresAt = null;
    let validityStatus = 'ACTIVE';
    if (expField.conflict) {
        missingFields.push(`expiresAt (conflicting alias values: ${expField.keys.join(', ')})`);
        validityStatus = 'CONFLICTING_EXPIRY_ALIASES';
    } else if (expField.present && expField.value !== null) {
        if (typeof expField.value !== 'string' || !expField.value.trim()) {
            missingFields.push('expiresAt (invalid type or empty string; omit key or supply YYYY-MM-DD)');
            validityStatus = 'INVALID_EXPIRY';
        } else {
            validExpiresAt = parseStrictIsoDate(expField.value.trim());
            if (!validExpiresAt) {
                missingFields.push(`expiresAt (invalid calendar date "${expField.value.trim()}")`);
                validityStatus = 'INVALID_EXPIRY';
            } else if (validEffDate && validExpiresAt < validEffDate) {
                missingFields.push(`expiresAt (${validExpiresAt} precedes effectiveDate ${validEffDate})`);
                validityStatus = 'INVALID_EXPIRY';
            } else if (validExpiresAt < todayUtc) {
                validityStatus = 'EXPIRED';
            }
        }
    }
    if (validEffDate && validEffDate > todayUtc && validityStatus === 'ACTIVE') {
        validityStatus = 'FUTURE_NOT_YET_EFFECTIVE';
    }

    const stdField = resolveRateCardField(raw, 'standardActionCredits', 'STANDARD_ACTION_CREDITS');
    const voiceField = resolveRateCardField(raw, 'voiceActionCredits', 'VOICE_ACTION_CREDITS');
    const sbxField = resolveRateCardField(raw, 'sandboxActionCredits', 'SANDBOX_ACTION_CREDITS');
    const extField = resolveRateCardField(
        raw,
        'registeredExternalSimpleActionCredits',
        'REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS'
    );
    const promptField = resolveRateCardField(raw, 'promptActionCredits', 'PROMPT_ACTION_CREDITS');
    const dsFullField = resolveRateCardField(
        raw,
        'datastreamFullRefreshCreditsPerRun',
        'DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN'
    );
    const dsIncField = resolveRateCardField(
        raw,
        'datastreamIncrementalCreditsPerRun',
        'DATASTREAM_INCREMENTAL_CREDITS_PER_RUN'
    );
    const data360ModelField = resolveRateCardField(raw, 'data360TierModel', 'DATA_360_TIER_MODEL');
    const data360ModelRaw = !data360ModelField.conflict ? data360ModelField.value : undefined;
    const commitmentField = resolveRateCardField(raw, 'commitmentBasis', 'COMMITMENT_BASIS');
    const commitmentRaw = !commitmentField.conflict ? commitmentField.value : undefined;
    const marginalField = resolveRateCardField(raw, 'marginalCashFactor', 'MARGINAL_CASH_FACTOR');

    function validateRequiredQty(field, name, minVal, defaultVal) {
        if (!field.present) {
            missingFields.push(name);
            return defaultVal;
        }
        const n = toStrictJsonNumber(field.value);
        if (!Number.isFinite(n) || n < minVal) {
            missingFields.push(`${name} (invalid type or out of range; must be JSON number >= ${minVal})`);
            invalidQuantityFields.push(name);
            return null;
        }
        return n;
    }

    function validateOptionalQty(field, name, minVal, fallbackVal) {
        if (!field.present) {
            return fallbackVal;
        }
        const n = toStrictJsonNumber(field.value);
        if (!Number.isFinite(n) || n < minVal) {
            missingFields.push(`${name} (invalid type or out of range; must be JSON number >= ${minVal})`);
            invalidQuantityFields.push(name);
            return null;
        }
        return n;
    }

    const validStd = validateRequiredQty(stdField, 'standardActionCredits', 1, DEFAULT_RATE_CARD.STANDARD_ACTION_CREDITS);
    const validVoice = validateRequiredQty(voiceField, 'voiceActionCredits', 1, DEFAULT_RATE_CARD.VOICE_ACTION_CREDITS);
    const validSbx = validateRequiredQty(sbxField, 'sandboxActionCredits', 1, DEFAULT_RATE_CARD.SANDBOX_ACTION_CREDITS);
    const validExt = validateRequiredQty(
        extField,
        'registeredExternalSimpleActionCredits',
        0,
        DEFAULT_RATE_CARD.REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS
    );
    const validPrompt = validateOptionalQty(
        promptField,
        'promptActionCredits',
        1,
        validStd ?? DEFAULT_RATE_CARD.PROMPT_ACTION_CREDITS
    );
    const validDsFull = validateOptionalQty(
        dsFullField,
        'datastreamFullRefreshCreditsPerRun',
        1,
        DEFAULT_RATE_CARD.DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN
    );
    const validDsInc = validateOptionalQty(
        dsIncField,
        'datastreamIncrementalCreditsPerRun',
        0,
        DEFAULT_RATE_CARD.DATASTREAM_INCREMENTAL_CREDITS_PER_RUN
    );
    if (data360ModelField.conflict) {
        missingFields.push(`data360TierModel (conflicting alias values: ${data360ModelField.keys.join(', ')})`);
    } else if (typeof data360ModelRaw !== 'string' || !data360ModelRaw.trim()) {
        missingFields.push('data360TierModel');
    }
    const commitmentBasis =
        typeof commitmentRaw === 'string' && commitmentRaw.trim() ? commitmentRaw.trim().toUpperCase() : '';
    if (commitmentField.conflict) {
        missingFields.push(`commitmentBasis (conflicting alias values: ${commitmentField.keys.join(', ')})`);
    } else if (!commitmentBasis) {
        missingFields.push('commitmentBasis');
    }
    const marginalCashFactor = resolveMarginalCashFactor(
        commitmentBasis,
        marginalField,
        missingFields,
        commitmentField.conflict
    );

    const packSize = hasPack ? parsedPackSize : DEFAULT_RATE_CARD.PACK_SIZE_CREDITS;
    const packPrice = hasPack ? parsedPackPrice : DEFAULT_RATE_CARD.PACK_PRICE_USD;
    const usdPerCredit = hasUsd ? parsedUsd : hasPack ? packPrice / packSize : DEFAULT_RATE_CARD.USD_PER_CREDIT;

    if (!Number.isFinite(usdPerCredit) || usdPerCredit <= 0) {
        throw new Error(`Invalid usdPerCredit in --rate-card "${absPath}". Must be a positive number.`);
    }

    let data360TierMultiplier = 1.0;
    const d360MultField = resolveRateCardField(raw, 'data360TierMultiplier', 'DATA_360_TIER_MULTIPLIER');
    if (d360MultField.present) {
        const m = toStrictJsonNumber(d360MultField.value);
        if (!Number.isFinite(m) || m <= 0) {
            missingFields.push('data360TierMultiplier (must be JSON number > 0)');
            invalidQuantityFields.push('data360TierMultiplier');
        } else {
            data360TierMultiplier = m;
        }
    }
    let data360UsdPerCredit = usdPerCredit * data360TierMultiplier;
    const d360UsdField = resolveRateCardField(raw, 'data360UsdPerCredit', 'DATA_360_USD_PER_CREDIT');
    if (d360UsdField.present) {
        const d360Rate = toStrictJsonNumber(d360UsdField.value);
        if (!Number.isFinite(d360Rate) || d360Rate <= 0) {
            missingFields.push('data360UsdPerCredit (must be JSON number > 0)');
            invalidQuantityFields.push('data360UsdPerCredit');
        } else {
            data360UsdPerCredit = d360Rate;
        }
    }

    const hasInvalidQuantities = invalidQuantityFields.length > 0;

    let rateCardStatus = 'CONTRACT_RATE_CARD_VERIFIED';
    if (missingFields.length > 0) {
        rateCardStatus = 'INCOMPLETE_RATE_CARD_ILLUSTRATIVE_FALLBACK';
    } else if (validityStatus === 'EXPIRED') {
        rateCardStatus = 'EXPIRED_RATE_CARD_ILLUSTRATIVE_FALLBACK';
        missingFields.push(`expiresAt (${validExpiresAt} expired before ${todayUtc})`);
    } else if (validityStatus === 'FUTURE_NOT_YET_EFFECTIVE') {
        rateCardStatus = 'FUTURE_RATE_CARD_NOT_YET_EFFECTIVE';
        missingFields.push(`effectiveDate (${validEffDate} is after ${todayUtc})`);
    }

    return {
        ...DEFAULT_RATE_CARD,
        USD_PER_CREDIT: usdPerCredit,
        PACK_SIZE_CREDITS: Number.isFinite(packSize) && packSize > 0 ? packSize : DEFAULT_RATE_CARD.PACK_SIZE_CREDITS,
        PACK_PRICE_USD: Number.isFinite(packPrice) && packPrice > 0 ? packPrice : usdPerCredit * 100000,
        STANDARD_ACTION_CREDITS: validStd,
        VOICE_ACTION_CREDITS: validVoice,
        SANDBOX_ACTION_CREDITS: validSbx,
        REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS: validExt,
        PROMPT_ACTION_CREDITS: validPrompt,
        DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN: validDsFull,
        DATASTREAM_INCREMENTAL_CREDITS_PER_RUN: validDsInc,
        DATA_360_TIER_MODEL:
            typeof data360ModelRaw === 'string' && data360ModelRaw.trim()
                ? data360ModelRaw.trim()
                : 'UNSPECIFIED_ILLUSTRATIVE',
        DATA_360_TIER_MULTIPLIER: data360TierMultiplier,
        DATA_360_USD_PER_CREDIT: data360UsdPerCredit,
        COMMITMENT_BASIS: commitmentBasis || 'UNSPECIFIED_ILLUSTRATIVE',
        MARGINAL_CASH_FACTOR: marginalCashFactor,
        HAS_INVALID_QUANTITIES: hasInvalidQuantities,
        INVALID_QUANTITY_FIELDS: invalidQuantityFields,
        EFFECTIVE_DATE: validEffDate || rawEffStr || 'UNSPECIFIED',
        EXPIRES_AT: validExpiresAt,
        VALIDITY_STATUS: validityStatus,
        RATE_CARD_STATUS: rateCardStatus,
        MISSING_FIELDS: missingFields,
        SOURCE: path.basename(absPath)
    };
}

function isSupportedMetadataFile(filePath) {
    const normalized = String(filePath || '').toLowerCase();
    return SUPPORTED_SUFFIXES.some((suffix) => normalized.endsWith(suffix.toLowerCase()));
}

function getMetadataKind(filePath) {
    const lower = String(filePath || '').toLowerCase();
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
    if (!baseRef || baseRef.startsWith('-') || !/^[a-zA-Z0-9._/^~@{}-]{1,128}$/.test(baseRef)) {
        throw new Error(
            `Invalid --git-diff base ref "${baseRef}". Must not start with '-' and may contain only safe Git ref characters.`
        );
    }
}

function gitShowFile(baseRef, relPosixPath, cwd) {
    try {
        return execFileSync('git', ['-c', 'core.quotepath=false', 'show', `${baseRef}:${relPosixPath}`], {
            cwd,
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'pipe'],
            maxBuffer: 10 * 1024 * 1024
        });
    } catch {
        return null;
    }
}

function collectGitDiffEntries(baseRef, cwd) {
    validateGitRef(baseRef);
    let output;
    try {
        output = execFileSync(
            'git',
            ['-c', 'core.quotepath=false', 'diff', '--name-status', '-M', '--diff-filter=ACMRD', baseRef, '--'],
            { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }
        );
    } catch (err) {
        throw new Error(`Unable to compute git diff against "${baseRef}": ${err.message}`);
    }

    const entries = [];
    const lines = output
        .split(/\r?\n/)
        .map((line) => line.trim())
        .filter(Boolean);

    for (const line of lines) {
        const parts = line.split('\t');
        const statusCode = parts[0] || '';
        const codeLetter = statusCode[0];

        if (codeLetter === 'R' || codeLetter === 'C') {
            const oldRel = parts[1];
            const newRel = parts[2];
            if (!isSupportedMetadataFile(oldRel) && !isSupportedMetadataFile(newRel)) continue;
            const beforeContent = codeLetter === 'R' && isSupportedMetadataFile(oldRel) ? gitShowFile(baseRef, oldRel, cwd) : null;
            const afterAbs = path.resolve(cwd, newRel);
            const afterContent =
                isSupportedMetadataFile(newRel) && fs.existsSync(afterAbs) ? fs.readFileSync(afterAbs, 'utf8') : null;
            entries.push({
                file: newRel.replace(/\\/g, '/'),
                previousFile: codeLetter === 'R' ? oldRel.replace(/\\/g, '/') : null,
                changeType: codeLetter === 'R' ? 'RENAMED' : 'ADDED',
                beforeContent,
                afterContent
            });
        } else if (codeLetter === 'D') {
            const oldRel = parts[1];
            if (!isSupportedMetadataFile(oldRel)) continue;
            entries.push({
                file: oldRel.replace(/\\/g, '/'),
                previousFile: oldRel.replace(/\\/g, '/'),
                changeType: 'DELETED',
                beforeContent: gitShowFile(baseRef, oldRel, cwd),
                afterContent: null
            });
        } else if (codeLetter === 'A') {
            const newRel = parts[1];
            if (!isSupportedMetadataFile(newRel)) continue;
            const afterAbs = path.resolve(cwd, newRel);
            if (!fs.existsSync(afterAbs)) continue;
            entries.push({
                file: newRel.replace(/\\/g, '/'),
                previousFile: null,
                changeType: 'ADDED',
                beforeContent: null,
                afterContent: fs.readFileSync(afterAbs, 'utf8')
            });
        } else if (codeLetter === 'M') {
            const modRel = parts[1];
            if (!isSupportedMetadataFile(modRel)) continue;
            const afterAbs = path.resolve(cwd, modRel);
            if (!fs.existsSync(afterAbs)) continue;
            entries.push({
                file: modRel.replace(/\\/g, '/'),
                previousFile: modRel.replace(/\\/g, '/'),
                changeType: 'MODIFIED',
                beforeContent: gitShowFile(baseRef, modRel, cwd),
                afterContent: fs.readFileSync(afterAbs, 'utf8')
            });
        }
    }

    return entries.sort((a, b) => a.file.localeCompare(b.file));
}

function normalizeLinesSet(content) {
    return new Set(
        String(content || '')
            .split(/\r?\n/)
            .map((l) => l.trim())
            .filter((l) => l.length > 0)
    );
}

function lineSimilarity(contentA, contentB) {
    if (contentA === contentB) return 1.0;
    const setA = normalizeLinesSet(contentA);
    const setB = normalizeLinesSet(contentB);
    if (setA.size === 0 && setB.size === 0) return 1.0;
    let intersection = 0;
    for (const line of setA) {
        if (setB.has(line)) intersection += 1;
    }
    const union = setA.size + setB.size - intersection;
    return union > 0 ? intersection / union : 0;
}

function collectSnapshotDirDiffEntries(beforeDir, afterDir) {
    const absBefore = path.resolve(beforeDir);
    const absAfter = path.resolve(afterDir);
    if (!fs.existsSync(absBefore) || !fs.statSync(absBefore).isDirectory()) {
        throw new Error(`--before-dir does not exist or is not a directory: ${absBefore}`);
    }
    if (!fs.existsSync(absAfter) || !fs.statSync(absAfter).isDirectory()) {
        throw new Error(`--after-dir does not exist or is not a directory: ${absAfter}`);
    }

    const beforeMap = new Map();
    for (const abs of collectFilesRecursively(absBefore)) {
        const rel = path.relative(absBefore, abs).replace(/\\/g, '/');
        const content = fs.readFileSync(abs, 'utf8');
        beforeMap.set(rel, {
            rel,
            kind: getMetadataKind(abs),
            content,
            hash: crypto.createHash('sha256').update(content).digest('hex')
        });
    }

    const afterMap = new Map();
    for (const abs of collectFilesRecursively(absAfter)) {
        const rel = path.relative(absAfter, abs).replace(/\\/g, '/');
        const content = fs.readFileSync(abs, 'utf8');
        afterMap.set(rel, {
            rel,
            kind: getMetadataKind(abs),
            content,
            hash: crypto.createHash('sha256').update(content).digest('hex')
        });
    }

    const entries = [];
    const onlyBefore = [];
    const onlyAfter = [];

    for (const [rel, bItem] of beforeMap.entries()) {
        if (afterMap.has(rel)) {
            const aItem = afterMap.get(rel);
            entries.push({
                file: rel,
                previousFile: rel,
                changeType: bItem.content === aItem.content ? 'UNCHANGED' : 'MODIFIED',
                beforeContent: bItem.content,
                afterContent: aItem.content
            });
        } else {
            onlyBefore.push(bItem);
        }
    }

    for (const [rel, aItem] of afterMap.entries()) {
        if (!beforeMap.has(rel)) {
            onlyAfter.push(aItem);
        }
    }

    // Detect renames among onlyBefore <-> onlyAfter (exact hash first, then line similarity >= 0.65)
    const matchedBefore = new Set();
    const matchedAfter = new Set();
    const candidates = [];

    for (const bItem of onlyBefore) {
        for (const aItem of onlyAfter) {
            if (bItem.kind !== aItem.kind) continue;
            const sim = bItem.hash === aItem.hash ? 1.0 : lineSimilarity(bItem.content, aItem.content);
            if (sim >= 0.65) {
                candidates.push({ bItem, aItem, sim });
            }
        }
    }
    candidates.sort((x, y) => y.sim - x.sim);

    for (const cand of candidates) {
        if (matchedBefore.has(cand.bItem.rel) || matchedAfter.has(cand.aItem.rel)) continue;
        matchedBefore.add(cand.bItem.rel);
        matchedAfter.add(cand.aItem.rel);
        entries.push({
            file: cand.aItem.rel,
            previousFile: cand.bItem.rel,
            changeType: 'RENAMED',
            beforeContent: cand.bItem.content,
            afterContent: cand.aItem.content
        });
    }

    for (const bItem of onlyBefore) {
        if (matchedBefore.has(bItem.rel)) continue;
        entries.push({
            file: bItem.rel,
            previousFile: bItem.rel,
            changeType: 'DELETED',
            beforeContent: bItem.content,
            afterContent: null
        });
    }

    for (const aItem of onlyAfter) {
        if (matchedAfter.has(aItem.rel)) continue;
        entries.push({
            file: aItem.rel,
            previousFile: null,
            changeType: 'ADDED',
            beforeContent: null,
            afterContent: aItem.content
        });
    }

    return entries.sort((a, b) => a.file.localeCompare(b.file));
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
    return content
        .replace(/<!--[\s\S]*?-->/g, (m) => m.replace(/[^\r\n]/g, ' '))
        .replace(/<description>[\s\S]*?<\/description>/gi, (m) => m.replace(/[^\r\n]/g, ' '));
}

function hasGuardrailWrapper(content, kind) {
    const executable = stripCommentsAndDescriptions(content, kind);
    if (kind === 'ApexClass' || kind === 'ApexTrigger') {
        return /\b(FinOpsGuardrailService|FinOpsGuardrailFacade)\s*\.\s*(checkBudget|checkBudgetBulk|evaluateGuardrail)\s*\(/i.test(
            executable
        );
    }
    if (kind === 'Flow') {
        return (
            /<actionName>[^<]*(FinOpsGuardrail|FinOpsGuardrailFacade|evaluateGuardrail|FinOps_Guardrail)[^<]*<\/actionName>/i.test(
                executable
            ) ||
            /<flowName>[^<]*(FinOps_Guardrail|MeterWard_Budget_Check)[^<]*<\/flowName>/i.test(executable)
        );
    }
    if (kind === 'GenAiFunction' || kind === 'PromptTemplate') {
        return /<(invocationTarget|templateDataProviders|content)>[\s\S]*?(FinOpsGuardrailService|FinOpsGuardrailFacade|FinOps_Guardrail|evaluateGuardrail)/i.test(
            executable
        );
    }
    return false;
}

function isTestApexClass(content, filePath) {
    const base = path.basename(filePath).toLowerCase();
    return /@isTest\b/i.test(content) || base.endsWith('test.cls');
}

function isFinOpsFrameworkFile(relPath) {
    const base = path.basename(relPath).toLowerCase();
    return CORE_FRAMEWORK_FILES.has(base);
}

function scaleCreditsForVolume(per1kCredits, monthlyVolume) {
    if (per1kCredits === null || per1kCredits === undefined || monthlyVolume === null || monthlyVolume === undefined) return null;
    return Math.round(((per1kCredits / 1000) * monthlyVolume) * 1e6) / 1e6;
}

function buildFinding(rateCard, monthlyVolume, fields) {
    const invalidQty = Boolean(rateCard.HAS_INVALID_QUANTITIES);
    const unitRate =
        fields.unitUsdRate !== undefined ? fields.unitUsdRate : rateCard.USD_PER_CREDIT;
    const marginalFactor =
        !invalidQty &&
        typeof rateCard.MARGINAL_CASH_FACTOR === 'number' &&
        Number.isFinite(rateCard.MARGINAL_CASH_FACTOR)
            ? rateCard.MARGINAL_CASH_FACTOR
            : null;
    const per1kCredits =
        invalidQty || fields.per1kInvocationsCredits === null
            ? null
            : Math.round((fields.per1kInvocationsCredits || 0) * 1e6) / 1e6;
    const per1kConsumptionUsd = per1kCredits !== null ? per1kCredits * unitRate : null;
    const per1kMarginalCashUsd =
        per1kConsumptionUsd !== null && marginalFactor !== null ? per1kConsumptionUsd * marginalFactor : null;
    const monthlyCredits = invalidQty
        ? null
        : fields.fixedMonthlyCredits !== undefined
          ? fields.fixedMonthlyCredits
          : scaleCreditsForVolume(per1kCredits, monthlyVolume);
    const monthlyConsumptionValueUsd = monthlyCredits !== null ? monthlyCredits * unitRate : null;
    const monthlyMarginalCashUsd =
        monthlyConsumptionValueUsd !== null && marginalFactor !== null
            ? monthlyConsumptionValueUsd * marginalFactor
            : null;

    return {
        ruleId: fields.ruleId,
        severity: fields.severity,
        line: fields.line,
        excerpt: fields.excerpt,
        title: fields.title,
        detail: fields.detail,
        remediation: fields.remediation,
        per1kInvocationsCredits: per1kCredits,
        per1kInvocationsConsumptionValueUsd: per1kConsumptionUsd,
        per1kInvocationsMarginalCashUsd: per1kMarginalCashUsd,
        per1kInvocationsUsd: per1kMarginalCashUsd,
        monthlyDeltaCredits: monthlyCredits,
        monthlyConsumptionValueUsd,
        monthlyMarginalCashUsd,
        monthlyDeltaUsd: monthlyMarginalCashUsd
    };
}

function analyzeApexClass(content, relPath, options, rateCard) {
    if (isTestApexClass(content, relPath)) {
        return {
            file: relPath,
            kind: 'ApexClass (Test)',
            status: 'TEST_CLASS',
            guardrailStatus: 'NOT_APPLICABLE',
            guardrailProtected: false,
            findings: [],
            per1kInvocationsCredits: 0,
            per1kInvocationsUsd: 0,
            monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
            monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
            sandboxTestRunCredits: 0,
            sandboxTestRunUsd: 0,
            severity: 'PASS'
        };
    }
    if (isFinOpsFrameworkFile(relPath)) {
        return {
            file: relPath,
            kind: 'ApexClass (FinOps Core)',
            status: 'FRAMEWORK_CLASS',
            guardrailStatus: 'EXEMPT_FRAMEWORK',
            guardrailProtected: false,
            findings: [],
            per1kInvocationsCredits: 0,
            per1kInvocationsUsd: 0,
            monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
            monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
            sandboxTestRunCredits: 0,
            sandboxTestRunUsd: 0,
            severity: 'PASS'
        };
    }

    const executable = stripCommentsAndDescriptions(content, 'ApexClass');
    const isPureInterface = /^\s*(global|public)\s+interface\s+/im.test(executable);
    if (isPureInterface) {
        return {
            file: relPath,
            kind: 'ApexClass (Interface)',
            status: 'INTERFACE',
            guardrailStatus: 'NOT_APPLICABLE',
            guardrailProtected: false,
            findings: [],
            per1kInvocationsCredits: 0,
            per1kInvocationsUsd: 0,
            monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
            monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
            sandboxTestRunCredits: 0,
            sandboxTestRunUsd: 0,
            severity: 'PASS'
        };
    }

    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const hasGuardrail = hasGuardrailWrapper(content, 'ApexClass');
    const isInvocable = /@InvocableMethod\b/i.test(executable);
    const isQueueable = /implements\s+[^{]*\bQueueable\b/i.test(executable);
    const strippedZeroCredit = executable.replace(/createStandardAction\s*\(\s*['"]computeConsumption['"]\s*\)/gi, '');
    const usesLlmOrAgent =
        /(ConnectApi\.EinsteinLLM|generateMessagesForPromptTemplate|AiAgentRuntime|Invocable\.Action\.createCustomAction|createStandardAction\s*\(\s*['"](generatePromptResponse|createAiAgent|runAgent))/i.test(
            strippedZeroCredit
        );
    const hasDml = /\b(insert|update|upsert|delete)\s+[a-zA-Z_]|Database\.(insert|update|upsert|delete)\s*\(/i.test(executable);
    const hasEnqueueJob = /System\.enqueueJob\s*\(/i.test(executable);
    const hasEventPublish = /EventBus\.publish\s*\(/i.test(executable);
    const hasLoop = /\b(for|while)\s*\(/i.test(executable);

    // RULE-01: Unfiltered DML-to-AI Fan-Out Risk
    if (isInvocable && (hasDml || hasEventPublish || /Flow\.Interview/i.test(executable))) {
        const loc = findLineNumber(
            executable,
            /\b(insert|update|upsert|delete)\s+[a-zA-Z_]|Database\.(insert|update|upsert|delete)|EventBus\.publish|Flow\.Interview/i
        );
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-01-UNFILTERED-DML-AI-FANOUT',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard) in @InvocableMethod',
                detail:
                    `Invocable Agentforce action performs DML/EventBus writes directly, which can cascade into downstream Flows/Triggers ` +
                    `and amplify Standard Agentforce Actions (${rateCard.STANDARD_ACTION_CREDITS} Flex Credits prod / ${rateCard.SANDBOX_ACTION_CREDITS} sandbox; ` +
                    `note: ${rateCard.REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS}-credit metering applies to eligible registered external/simple agents, not all Flows universally).`,
                per1kInvocationsCredits: 1000 * rateCard.STANDARD_ACTION_CREDITS,
                remediation:
                    `Gate DML/cascade behind FinOpsGuardrailService.checkBudget(req) (or FinOpsGuardrailFacade) and ensure downstream Flows/Triggers enforce strict Entry Filters / ISCHANGED guards.`
            })
        );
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
        const multiplier = hasGuardrail ? 2 : rateCard.ASYNC_RECURSION_RUNAWAY_FACTOR / 4;
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Unbounded Async Fan-Out / Queueable Chaining Risk',
                detail:
                    `Async execution (${hasEnqueueJob ? 'System.enqueueJob' : 'EventBus/LLM loop'}) can spawn runaway ` +
                    `execution cascades faster than Digital Wallet alerting latency.`,
                per1kInvocationsCredits: Math.round(250 * rateCard.PROMPT_ACTION_CREDITS * multiplier),
                remediation:
                    `Enforce a max recursion depth counter AND invoke FinOpsGuardrailService.checkBudget(req) at the start of execute(QueueableContext).`
            })
        );
    }

    // RULE-04: Missing Inline Guardrail
    const isCreditBearingApex = isInvocable || usesLlmOrAgent || (isQueueable && (hasDml || hasEnqueueJob));
    if (isCreditBearingApex && !hasGuardrail) {
        const loc = findLineNumber(executable, /@InvocableMethod|implements\s+[^{]*Queueable|ConnectApi\.EinsteinLLM/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
                severity: 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Missing Inline FinOpsGuardrailService.checkBudget() Wrapper',
                detail:
                    `Credit-consuming customer Apex entrypoint lacks per-resource inline guardrail protection. ` +
                    `Native Digital Wallet alerts notify administrators without halting execution at 100%.`,
                per1kInvocationsCredits: Math.round(500 * rateCard.STANDARD_ACTION_CREDITS),
                remediation:
                    `Invoke FinOpsGuardrailService.checkBudget(req) (or FinOpsGuardrailFacade.checkBudget) at method entry and start in Observe-Only mode before enforcing hard caps.`
            })
        );
    }

    return summarizeSingleAnalysis(
        relPath,
        'ApexClass',
        'CUSTOMER_METADATA',
        hasGuardrail ? 'PROTECTED' : isCreditBearingApex ? 'UNPROTECTED' : 'NOT_APPLICABLE',
        hasGuardrail,
        findings,
        isCreditBearingApex,
        options,
        rateCard
    );
}

function analyzeApexTrigger(content, relPath, options, rateCard) {
    if (isFinOpsFrameworkFile(relPath)) {
        return {
            file: relPath,
            kind: 'ApexTrigger (FinOps Core)',
            status: 'FRAMEWORK_CLASS',
            guardrailStatus: 'EXEMPT_FRAMEWORK',
            guardrailProtected: false,
            findings: [],
            per1kInvocationsCredits: 0,
            per1kInvocationsUsd: 0,
            monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
            monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
            sandboxTestRunCredits: 0,
            sandboxTestRunUsd: 0,
            severity: 'PASS'
        };
    }

    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'ApexTrigger');
    const hasGuardrail = hasGuardrailWrapper(content, 'ApexTrigger');
    const triggersAiOrAsync =
        /(ConnectApi\.EinsteinLLM|generateMessagesForPromptTemplate|System\.enqueueJob|@future|EventBus\.publish|Invocable\.Action)/i.test(
            executable
        );
    const hasLoopCall = /\bfor\s*\([\s\S]*?\{[\s\S]*?(System\.enqueueJob|EventBus\.publish|ConnectApi)/i.test(executable);

    if (triggersAiOrAsync) {
        const loc = findLineNumber(executable, /System\.enqueueJob|EventBus\.publish|ConnectApi\.EinsteinLLM|Invocable\.Action/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-01-UNFILTERED-DML-AI-FANOUT',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard) in Apex Trigger',
                detail:
                    `Trigger dispatches AI/async processing directly on DML events, creating bulk fan-out exposure ` +
                    `(Standard Agentforce Actions: ${rateCard.STANDARD_ACTION_CREDITS} Flex Credits prod / ${rateCard.SANDBOX_ACTION_CREDITS} sandbox).`,
                per1kInvocationsCredits: 1000 * rateCard.STANDARD_ACTION_CREDITS,
                remediation:
                    `Guard trigger handler with static recursion prevention (Set<Id>), changed-field checks, and FinOpsGuardrailService.checkBudget(req).`
            })
        );
    }

    if (hasLoopCall) {
        const loc = findLineNumber(executable, /for\s*\(/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
                severity: 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Async/AI Dispatch Inside Trigger Loop',
                detail: `Trigger dispatches async jobs or AI calls inside a record iteration loop, risking bulk amplification.`,
                per1kInvocationsCredits: 1000 * rateCard.PROMPT_ACTION_CREDITS * 5,
                remediation: `Bulkify into a single post-loop dispatch protected by FinOpsGuardrailService.checkBudget(req).`
            })
        );
    }

    if (triggersAiOrAsync && !hasGuardrail) {
        const loc = findLineNumber(executable, /trigger\s+\w+/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
                severity: 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Apex Trigger Missing FinOpsGuardrailService.checkBudget() Gate',
                detail: `AI/Async-connected trigger has no inline budget guardrail check.`,
                per1kInvocationsCredits: Math.round(250 * rateCard.STANDARD_ACTION_CREDITS),
                remediation: `Route trigger logic through a Handler invoking FinOpsGuardrailService.checkBudget(req) prior to AI/async execution.`
            })
        );
    }

    return summarizeSingleAnalysis(
        relPath,
        'ApexTrigger',
        'CUSTOMER_METADATA',
        hasGuardrail ? 'PROTECTED' : triggersAiOrAsync ? 'UNPROTECTED' : 'NOT_APPLICABLE',
        hasGuardrail,
        findings,
        triggersAiOrAsync,
        options,
        rateCard
    );
}

function analyzeFlow(content, relPath, options, rateCard) {
    if (isFinOpsFrameworkFile(relPath)) {
        return {
            file: relPath,
            kind: 'Flow (FinOps Core)',
            status: 'FRAMEWORK_CLASS',
            guardrailStatus: 'EXEMPT_FRAMEWORK',
            guardrailProtected: false,
            findings: [],
            per1kInvocationsCredits: 0,
            per1kInvocationsUsd: 0,
            monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
            monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
            sandboxTestRunCredits: 0,
            sandboxTestRunUsd: 0,
            severity: 'PASS'
        };
    }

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
    const hasEntryFilter = /<filters>[\s\S]*?<\/filters>|ISCHANGED\s*\(|<filterFormula>/i.test(executable);
    const isAutoLaunchedOrPrompt = /<processType>\s*(AutoLaunchedFlow|PromptFlow|RoutingFlow)\s*<\/processType>/i.test(executable);
    const hasFaultConnector = /<faultConnector>/i.test(executable);

    let loopCallsPromptOrAction = false;
    if (hasLoop && (hasPromptAction || hasApexAction)) {
        const loopNextTargets = [...executable.matchAll(/<nextValueConnector>[\s\S]*?<targetReference>([^<]+)<\/targetReference>/gi)].map(
            (m) => m[1].trim()
        );
        const actionNames = [...executable.matchAll(/<actionCalls>[\s\S]*?<name>([^<]+)<\/name>[\s\S]*?<\/actionCalls>/gi)].map(
            (m) => m[1].trim()
        );
        const directLoopHit = loopNextTargets.some((target) => actionNames.includes(target));
        loopCallsPromptOrAction = directLoopHit || (hasLoop && hasPromptAction);
    }

    // RULE-02: Prompt Builder / GenAI Action Inside Flow Loop
    if (loopCallsPromptOrAction) {
        const loc = findLineNumber(executable, /<loops>|<actionType>\s*generatePromptResponse/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
                severity: 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Runaway Flow Loop Invoking Prompt Builder / AI Action',
                detail:
                    `Flow contains a <loops> element wired to Prompt Builder / Apex AI execution (~${rateCard.PROMPT_LOOP_AVG_ITERATIONS} avg records/run ` +
                    `x ${rateCard.PROMPT_ACTION_CREDITS} Flex Credits per standard action). Bulk record updates can multiply Flex Credit burn rapidly.`,
                per1kInvocationsCredits: Math.round(400 * rateCard.PROMPT_LOOP_AVG_ITERATIONS * rateCard.PROMPT_ACTION_CREDITS),
                remediation:
                    `Remove generatePromptResponse / AI Apex actions from inside Flow <loops>. Aggregate records into a single bulk payload and gate with MeterWard_Budget_Check_Subflow.`
            })
        );
    }

    // RULE-01: Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard)
    if (
        (isRecordTriggered && (hasPromptAction || hasApexAction)) ||
        (isAutoLaunchedOrPrompt && hasDmlInFlow && (hasPromptAction || hasApexAction))
    ) {
        const loc = findLineNumber(executable, /<recordUpdates>|<recordCreates>|<triggerType>/i);
        const filterNote = !hasEntryFilter ? 'No <filters> or ISCHANGED guard detected. ' : '';
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-01-UNFILTERED-DML-AI-FANOUT',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard)',
                detail:
                    `${filterNote}Flow combines ${isRecordTriggered ? 'Record-Triggered DML automation' : 'AutoLaunched Flow DML'} with AI/Apex execution ` +
                    `(Standard Agentforce Actions: ${rateCard.STANDARD_ACTION_CREDITS} Flex Credits prod / ${rateCard.SANDBOX_ACTION_CREDITS} sandbox; ` +
                    `distinct from ${rateCard.REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS}-credit registered external simple agent metering)` +
                    `${!hasFaultConnector ? ' and lacks <faultConnector> error containment' : ''}.`,
                per1kInvocationsCredits: 1000 * rateCard.STANDARD_ACTION_CREDITS,
                remediation:
                    `Add strict Entry Criteria / ISCHANGED guards, attach a safe <faultConnector>, and insert MeterWard_Budget_Check_Subflow before the AI step.`
            })
        );
    }

    // RULE-04: Missing Guardrail in AI/Agent Flow
    const isAiFlow = hasPromptAction || (isAutoLaunchedOrPrompt && hasApexAction);
    if (isAiFlow && !hasGuardrail) {
        const loc = findLineNumber(executable, /<actionCalls>|<processType>/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
                severity: 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'Flow Missing FinOpsGuardrailService Pre-Execution Check',
                detail: `AI/Agent Flow invokes credit-bearing actions without checking FinOpsGuardrailService.`,
                per1kInvocationsCredits: Math.round(500 * rateCard.STANDARD_ACTION_CREDITS),
                remediation: `Insert MeterWard_Budget_Check_Subflow (Observe-Only first) prior to invoking AI actions.`
            })
        );
    }

    return summarizeSingleAnalysis(
        relPath,
        'Flow',
        'CUSTOMER_METADATA',
        hasGuardrail ? 'PROTECTED' : isAiFlow ? 'UNPROTECTED' : 'NOT_APPLICABLE',
        hasGuardrail,
        findings,
        isAiFlow,
        options,
        rateCard
    );
}

function analyzeGenAiFunction(content, relPath, options, rateCard) {
    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const executable = stripCommentsAndDescriptions(content, 'GenAiFunction');
    const hasGuardrail = hasGuardrailWrapper(content, 'GenAiFunction');
    const targetTypeMatch = /<invocationTargetType>([^<]+)<\/invocationTargetType>/i.exec(executable);
    const targetType = targetTypeMatch ? targetTypeMatch[1].trim().toLowerCase() : '';

    if (targetType === 'flow' || targetType === 'apex') {
        const loc = findLineNumber(executable, /<invocationTargetType>/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-01-UNFILTERED-DML-AI-FANOUT',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: `Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard) — GenAiFunction -> ${targetType}`,
                detail:
                    `Agentforce GenAiFunction dispatches to "${targetType}" (Standard Agentforce Action: ${rateCard.STANDARD_ACTION_CREDITS} Flex Credits prod / ${rateCard.SANDBOX_ACTION_CREDITS} sandbox). ` +
                    `Verify the target enforces entry filters, recursion guards, and per-resource budget checks.`,
                per1kInvocationsCredits: 1000 * rateCard.STANDARD_ACTION_CREDITS,
                remediation: `Wrap the target ${targetType} with FinOpsGuardrailService.checkBudget() and verify no unfiltered DML cascades occur.`
            })
        );
    }

    if (!hasGuardrail) {
        const loc = findLineNumber(executable, /<invocationTarget>|<masterLabel>/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
                severity: 'WARN',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'GenAiFunction Unverified for FinOps Guardrail Coverage',
                detail: `No FinOpsGuardrail reference detected in GenAiFunction target specification.`,
                per1kInvocationsCredits: Math.round(200 * rateCard.STANDARD_ACTION_CREDITS),
                remediation: `Ensure the backing Apex/Flow invokes FinOpsGuardrailService.checkBudget().`
            })
        );
    }

    return summarizeSingleAnalysis(
        relPath,
        'GenAiFunction',
        'CUSTOMER_METADATA',
        hasGuardrail ? 'PROTECTED' : 'UNPROTECTED',
        hasGuardrail,
        findings,
        true,
        options,
        rateCard
    );
}

function analyzePromptTemplate(content, relPath, options, rateCard) {
    const findings = [];
    const monthlyVol = options.monthlyVolume;
    const noXmlComments = content.replace(/<!--[\s\S]*?-->/g, (m) => m.replace(/[^\r\n]/g, ' '));
    const hasGuardrail = hasGuardrailWrapper(content, 'PromptTemplate');
    const usesFlowOrApexGrounding = /\{\!\$(Flow|Apex):/i.test(noXmlComments) || /<templateDataProviders>/i.test(noXmlComments);
    const hasRelatedListUnbounded = /\{\!\$Input:[^}]*\.\w+s\b|\bRelatedList\b/i.test(noXmlComments);

    if (usesFlowOrApexGrounding || hasRelatedListUnbounded) {
        const loc = findLineNumber(noXmlComments, /\{\!\$(Flow|Apex):|<templateDataProviders>|RelatedList/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-02-ASYNC-RECURSION-LOOP',
                severity: hasGuardrail ? 'WARN' : 'BLOCK',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'PromptTemplate Grounding Invokes Unbounded Flow/Apex or Related List',
                detail:
                    `Prompt Template invokes dynamic Flow/Apex data providers or unbounded related lists on every prompt render, ` +
                    `risking elevated Flex Credit / Data 360 consumption.`,
                per1kInvocationsCredits: Math.round(500 * rateCard.PROMPT_ACTION_CREDITS),
                remediation: `Cap grounding records (LIMIT 10) inside an Apex provider guarded by FinOpsGuardrailService.checkBudget().`
            })
        );
    }

    if (!hasGuardrail && usesFlowOrApexGrounding) {
        const loc = findLineNumber(noXmlComments, /<masterLabel>|<templateVersions>/i);
        findings.push(
            buildFinding(rateCard, monthlyVol, {
                ruleId: 'RULE-04-MISSING-FINOPS-GUARDRAIL',
                severity: 'WARN',
                line: loc.line,
                excerpt: loc.excerpt,
                title: 'PromptTemplate Missing FinOpsGuardrail Wrapper',
                detail: `Dynamic Prompt Template does not reference FinOpsGuardrail protection.`,
                per1kInvocationsCredits: Math.round(250 * rateCard.PROMPT_ACTION_CREDITS),
                remediation: `Route PromptTemplate execution through a guarded Apex/Flow wrapper calling FinOpsGuardrailService.checkBudget().`
            })
        );
    }

    return summarizeSingleAnalysis(
        relPath,
        'PromptTemplate',
        'CUSTOMER_METADATA',
        hasGuardrail ? 'PROTECTED' : usesFlowOrApexGrounding ? 'UNPROTECTED' : 'NOT_APPLICABLE',
        hasGuardrail,
        findings,
        true,
        options,
        rateCard
    );
}

function classifyDataStreamRefreshMode(rawMode) {
    const normalized = String(rawMode || '').trim().toUpperCase().replace(/[\s-]+/g, '_');
    if (!normalized || normalized === 'UNKNOWN' || normalized === 'UNSPECIFIED' || normalized === 'DEFAULT') {
        return 'UNKNOWN';
    }
    if (/^(FULL_REFRESH|FULL|REPLACE)$/.test(normalized)) {
        return 'FULL_REFRESH';
    }
    if (/^(INCREMENTAL|UPSERT|PARTIAL_UPDATE|DELTA|MERGE)$/.test(normalized)) {
        return 'INCREMENTAL';
    }
    return 'UNKNOWN';
}

const AGGRESSIVE_DATASTREAM_FREQUENCIES = new Set([
    'REAL_TIME',
    'EVERY_5_MINUTES',
    'EVERY_15_MINUTES',
    'EVERY_30_MINUTES',
    'HOURLY'
]);

function normalizeDataStreamFrequency(rawFreq) {
    const f = String(rawFreq || '').trim().toUpperCase().replace(/[\s-]+/g, '_');
    if (!f || f === 'UNKNOWN' || f === 'UNSPECIFIED' || f === 'DEFAULT') {
        return 'UNKNOWN';
    }
    if (f === 'REALTIME' || f === 'REAL_TIME') return 'REAL_TIME';
    if (f === '5_MIN' || f === 'EVERY_5_MINUTES' || f === 'FIVE_MINUTES') return 'EVERY_5_MINUTES';
    if (f === '15_MIN' || f === 'EVERY_15_MINUTES' || f === 'FIFTEEN_MINUTES' || f === 'SUB_HOURLY') return 'EVERY_15_MINUTES';
    if (f === '30_MIN' || f === 'EVERY_30_MINUTES' || f === 'THIRTY_MINUTES') return 'EVERY_30_MINUTES';
    if (f === 'HOURLY' || f === 'EVERY_HOUR' || f === 'ONE_HOUR' || f === '1_HOUR' || f === '60_MIN' || f === 'EVERY_60_MINUTES') return 'HOURLY';
    if (f === 'DAILY' || f === 'EVERY_DAY') return 'DAILY';
    if (f === 'WEEKLY' || f === 'EVERY_WEEK') return 'WEEKLY';
    if (f === 'MONTHLY' || f === 'EVERY_MONTH') return 'MONTHLY';
    if (f === 'NONE' || f === 'MANUAL' || f === 'ON_DEMAND') return 'NONE';
    return 'UNKNOWN';
}

const DATASTREAM_RUNS_PER_MONTH = Object.freeze({
    REAL_TIME: 43200,
    EVERY_5_MINUTES: 8640,
    EVERY_15_MINUTES: 2880,
    EVERY_30_MINUTES: 1440,
    HOURLY: 720,
    DAILY: 30,
    WEEKLY: 4,
    MONTHLY: 1,
    NONE: 0
});

function analyzeDataStream(content, relPath, options, rateCard) {
    const findings = [];
    const executable = stripCommentsAndDescriptions(content, 'DataStream');
    const freqMatch = /<(?:refreshFrequency|scheduleFrequency|frequency)>([^<]+)<\/(?:refreshFrequency|scheduleFrequency|frequency)>/i.exec(executable);
    const modeMatch = /<(?:refreshMode|ingestMode)>([^<]+)<\/(?:refreshMode|ingestMode)>/i.exec(executable);
    const rawFreqText = freqMatch ? freqMatch[1].trim() : '';
    const freq = normalizeDataStreamFrequency(rawFreqText);
    const mode = (modeMatch ? modeMatch[1] : '').trim().toUpperCase();
    const modeClassification = classifyDataStreamRefreshMode(mode);

    const runsPerMonth = Object.prototype.hasOwnProperty.call(DATASTREAM_RUNS_PER_MONTH, freq)
        ? DATASTREAM_RUNS_PER_MONTH[freq]
        : null;
    const isUnknownFreq = freq === 'UNKNOWN';
    const isManualNone = freq === 'NONE';
    const isAggressiveFreq = AGGRESSIVE_DATASTREAM_FREQUENCIES.has(freq);
    const isFullRefresh = modeClassification === 'FULL_REFRESH';
    const isUnknownMode = modeClassification === 'UNKNOWN';
    const invalidQty = Boolean(rateCard.HAS_INVALID_QUANTITIES);
    const d360Rate = rateCard.DATA_360_USD_PER_CREDIT ?? rateCard.USD_PER_CREDIT;
    const creditsPerRun = isFullRefresh
        ? rateCard.DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN
        : modeClassification === 'INCREMENTAL'
          ? rateCard.DATASTREAM_INCREMENTAL_CREDITS_PER_RUN
          : null;
    const loc = findLineNumber(executable, /<(?:refreshFrequency|scheduleFrequency|frequency|refreshMode|ingestMode)>/i);

    let baseEstimate = null;

    if (isUnknownFreq || isUnknownMode) {
        baseEstimate = isManualNone
            ? {
                  per1kCredits: null,
                  monthlyCredits: null,
                  scheduledMonthlyCredits: 0,
                  manualUsageUnknown: true,
                  hasUnknownScheduledSpend: false
              }
            : {
                  per1kCredits: null,
                  monthlyCredits: null,
                  scheduledMonthlyCredits: null,
                  manualUsageUnknown: false,
                  hasUnknownScheduledSpend: true
              };
        const freqLabel = isUnknownFreq ? (rawFreqText || 'MISSING_FREQUENCY') : freq;
        const modeLabel = isUnknownMode ? (mode || 'MISSING_MODE') : `${mode} -> ${modeClassification}`;
        const reasonClause =
            isUnknownFreq && isUnknownMode
                ? `missing or unrecognized <refreshFrequency> ('${rawFreqText || 'ABSENT'}') and <refreshMode> ('${mode || 'ABSENT'}')`
                : isUnknownFreq
                  ? `missing or unrecognized <refreshFrequency> ('${rawFreqText || 'ABSENT'}') alongside <refreshMode> '${mode}' (${modeClassification})`
                  : isManualNone
                    ? `0 scheduled runs/month (NONE/MANUAL — manual/on-demand volume unknown) with missing or unrecognized <refreshMode> ('${mode || 'ABSENT'}')`
                    : `~${formatNumber(runsPerMonth)} runs/month (${freq}) with missing or unrecognized <refreshMode> ('${mode || 'ABSENT'}')`;
        findings.push(
            buildFinding(rateCard, options.monthlyVolume, {
                ruleId: 'RULE-03-AGGRESSIVE-DATASTREAM',
                severity: 'WARN',
                line: loc.line,
                excerpt: loc.excerpt,
                title: `Data 360 DataStream Schedule Unquantified (${freqLabel} / ${modeLabel} — UNQUANTIFIED)`,
                detail:
                    `DataStream has ${reasonClause}. ` +
                    `Exposure is UNQUANTIFIED (NOT verified USD 0 or resolved savings) until both <refreshFrequency> and <refreshMode> are explicitly valid. ` +
                    `Data 360 tier model: ${rateCard.DATA_360_TIER_MODEL || 'UNSPECIFIED_ILLUSTRATIVE'}.`,
                per1kInvocationsCredits: null,
                fixedMonthlyCredits: null,
                unitUsdRate: d360Rate,
                remediation: `Explicitly declare valid <refreshFrequency> (e.g. DAILY) and <refreshMode>UPSERT</refreshMode> (incremental) rather than omitting or using unrecognized schedule tags.`
            })
        );
    } else if (isManualNone) {
        // MW-16 / MW-17: NONE has 0 scheduled runs/month while manual/on-demand trigger volume is unknown!
        const per1kRunCredits = !invalidQty && creditsPerRun !== null ? creditsPerRun * 1000 : null;
        baseEstimate = {
            per1kCredits: per1kRunCredits,
            monthlyCredits: null,
            scheduledMonthlyCredits: 0,
            manualUsageUnknown: true,
            hasUnknownScheduledSpend: false
        };
        findings.push(
            buildFinding(rateCard, options.monthlyVolume, {
                ruleId: 'RULE-03-AGGRESSIVE-DATASTREAM',
                severity: 'WARN',
                line: loc.line,
                excerpt: loc.excerpt,
                title: `Manual / On-Demand Data 360 DataStream (${freq} / ${mode} -> ${modeClassification} — 0 Scheduled Runs; Manual Volume Unknown)`,
                detail:
                    `DataStream declares <refreshFrequency>${rawFreqText || 'NONE'}</refreshFrequency> (0 scheduled runs/month; scheduled monthly credits = 0), ` +
                    `but manual/on-demand invocation volume is unmeasured and therefore UNQUANTIFIED (per-1k-runs reference: ${per1kRunCredits !== null ? formatNumber(per1kRunCredits) : 'N/A'} cr / 1,000 runs). ` +
                    `Data 360 tier model: ${rateCard.DATA_360_TIER_MODEL || 'UNSPECIFIED_ILLUSTRATIVE'}.`,
                per1kInvocationsCredits: per1kRunCredits,
                fixedMonthlyCredits: null,
                unitUsdRate: d360Rate,
                remediation: `Document expected manual run cadence or verify actual manual executions in TenantEnrichedUsageEvent__dll before assuming zero consumption.`
            })
        );
    } else {
        // MW-16 REV-0013: ALWAYS compute scheduled monthly consumption for EVERY valid DataStream schedule
        // (including DAILY/WEEKLY/MONTHLY) so before/after transitions compute true scheduled deltas even when alerts clear!
        const scheduledMonthlyCredits =
            !invalidQty && creditsPerRun !== null && runsPerMonth !== null ? runsPerMonth * creditsPerRun : null;
        const per1kRunCredits = !invalidQty && creditsPerRun !== null ? creditsPerRun * 1000 : null;
        baseEstimate = {
            per1kCredits: per1kRunCredits,
            monthlyCredits: options.monthlyVolume === null ? null : scheduledMonthlyCredits,
            scheduledMonthlyCredits,
            manualUsageUnknown: false,
            hasUnknownScheduledSpend: false
        };

        if (isAggressiveFreq && (isFullRefresh || runsPerMonth >= 1440)) {
            const mf =
                !invalidQty &&
                typeof rateCard.MARGINAL_CASH_FACTOR === 'number' &&
                Number.isFinite(rateCard.MARGINAL_CASH_FACTOR)
                    ? rateCard.MARGINAL_CASH_FACTOR
                    : null;
            const modeledUsd =
                scheduledMonthlyCredits !== null
                    ? mf !== null
                        ? scheduledMonthlyCredits * d360Rate * mf
                        : scheduledMonthlyCredits * d360Rate
                    : null;

            findings.push(
                buildFinding(rateCard, options.monthlyVolume, {
                    ruleId: 'RULE-03-AGGRESSIVE-DATASTREAM',
                    severity: isFullRefresh || (modeledUsd !== null && modeledUsd >= 1500) ? 'BLOCK' : 'WARN',
                    line: loc.line,
                    excerpt: loc.excerpt,
                    title: `Aggressive Data 360 DataStream Schedule (${freq || 'HIGH_FREQ'} / ${mode} -> ${modeClassification})`,
                    detail:
                        `DataStream executes ~${formatNumber(runsPerMonth)} scheduled runs/month` +
                        `${isFullRefresh ? ` using ${mode} (FULL_REFRESH — re-ingesting full dataset every cycle)` : ` using ${mode} (INCREMENTAL)`}. ` +
                        `Per-1k-runs reference: ${per1kRunCredits !== null ? formatNumber(per1kRunCredits) : 'N/A'} cr / 1,000 runs. ` +
                        `Data 360 uses tiered consumption pricing (tier model: ${rateCard.DATA_360_TIER_MODEL || 'UNSPECIFIED_ILLUSTRATIVE'}); verify row volume and contract tier before finalizing spend estimates.`,
                    per1kInvocationsCredits: per1kRunCredits,
                    fixedMonthlyCredits: options.monthlyVolume === null ? null : scheduledMonthlyCredits,
                    unitUsdRate: d360Rate,
                    remediation: `Switch <refreshMode> to UPSERT (incremental watermark) and throttle <refreshFrequency> to DAILY or business-hours scheduling.`
                })
            );
        }
    }

    return summarizeSingleAnalysis(
        relPath,
        'DataStream',
        'DATASTREAM_METADATA',
        'NOT_APPLICABLE',
        false,
        findings,
        false,
        options,
        rateCard,
        baseEstimate
    );
}

function summarizeSingleAnalysis(
    file,
    kind,
    status,
    guardrailStatus,
    guardrailProtected,
    findings,
    isActionBearing,
    options,
    rateCard,
    baseEstimate = null
) {
    const invalidQty = Boolean(rateCard.HAS_INVALID_QUANTITIES);
    const hasUnquantifiedFindings =
        findings.some((f) => f.per1kInvocationsCredits === null) ||
        Boolean(baseEstimate && baseEstimate.manualUsageUnknown);
    const hasQuantifiedFindings =
        findings.some((f) => typeof f.per1kInvocationsCredits === 'number' && !baseEstimate?.manualUsageUnknown) ||
        Boolean(baseEstimate && !baseEstimate.manualUsageUnknown && typeof baseEstimate.monthlyCredits === 'number');
    const onlyUnquantified = hasUnquantifiedFindings && !hasQuantifiedFindings;
    let per1kCredits = invalidQty || (onlyUnquantified && !(baseEstimate && typeof baseEstimate.per1kCredits === 'number'))
        ? null
        : baseEstimate && typeof baseEstimate.per1kCredits === 'number'
          ? baseEstimate.per1kCredits
          : 0;
    let monthlyCredits =
        invalidQty || onlyUnquantified || options.monthlyVolume === null || Boolean(baseEstimate && baseEstimate.manualUsageUnknown)
            ? null
            : baseEstimate && typeof baseEstimate.monthlyCredits === 'number'
              ? baseEstimate.monthlyCredits
              : 0;
    let severity = 'PASS';

    for (const f of findings) {
        if (per1kCredits !== null && f.per1kInvocationsCredits !== null && f.per1kInvocationsCredits > per1kCredits) {
            per1kCredits = f.per1kInvocationsCredits;
        }
        if (monthlyCredits !== null && f.monthlyDeltaCredits !== null && f.monthlyDeltaCredits > monthlyCredits) {
            monthlyCredits = f.monthlyDeltaCredits;
        }
        if (SEVERITY_RANK[f.severity] > SEVERITY_RANK[severity]) {
            severity = f.severity;
        }
    }

    const unitRate =
        kind === 'DataStream'
            ? (rateCard.DATA_360_USD_PER_CREDIT ?? rateCard.USD_PER_CREDIT)
            : rateCard.USD_PER_CREDIT;
    const marginalFactor =
        !invalidQty &&
        typeof rateCard.MARGINAL_CASH_FACTOR === 'number' &&
        Number.isFinite(rateCard.MARGINAL_CASH_FACTOR)
            ? rateCard.MARGINAL_CASH_FACTOR
            : null;
    const per1kConsumptionUsd = per1kCredits !== null ? per1kCredits * unitRate : null;
    const per1kUsd =
        per1kConsumptionUsd !== null && marginalFactor !== null ? per1kConsumptionUsd * marginalFactor : null;
    const monthlyConsumptionValueUsd = monthlyCredits !== null ? monthlyCredits * unitRate : null;
    const monthlyUsd =
        monthlyConsumptionValueUsd !== null && marginalFactor !== null
            ? monthlyConsumptionValueUsd * marginalFactor
            : null;
    const sandboxTestRunCredits = invalidQty
        ? null
        : severity !== 'PASS' && isActionBearing
          ? 1000 * rateCard.SANDBOX_ACTION_CREDITS
          : 0;

    return {
        file,
        kind,
        status,
        guardrailStatus,
        guardrailProtected,
        findings,
        unitUsdRate: unitRate,
        scheduledMonthlyCredits: baseEstimate ? baseEstimate.scheduledMonthlyCredits : monthlyCredits,
        manualUsageUnknown: Boolean(baseEstimate && baseEstimate.manualUsageUnknown),
        hasUnknownScheduledSpend: Boolean(
            (baseEstimate && baseEstimate.hasUnknownScheduledSpend) ||
                (hasUnquantifiedFindings && !(baseEstimate && baseEstimate.manualUsageUnknown))
        ),
        per1kInvocationsCredits: per1kCredits,
        per1kInvocationsConsumptionValueUsd: per1kConsumptionUsd,
        per1kInvocationsUsd: per1kUsd,
        monthlyDeltaCredits: monthlyCredits,
        monthlyConsumptionValueUsd,
        monthlyMarginalCashUsd: monthlyUsd,
        monthlyDeltaUsd: monthlyUsd,
        sandboxTestRunCredits,
        sandboxTestRunUsd:
            sandboxTestRunCredits !== null && marginalFactor !== null
                ? sandboxTestRunCredits * rateCard.USD_PER_CREDIT * marginalFactor
                : null,
        hasQuantifiedWorkload: hasQuantifiedFindings,
        hasUnquantifiedFindings,
        severity
    };
}

function analyzeContent(content, relPath, options, rateCard) {
    const kind = getMetadataKind(relPath);
    switch (kind) {
        case 'ApexClass':
            return analyzeApexClass(content, relPath, options, rateCard);
        case 'ApexTrigger':
            return analyzeApexTrigger(content, relPath, options, rateCard);
        case 'Flow':
            return analyzeFlow(content, relPath, options, rateCard);
        case 'GenAiFunction':
            return analyzeGenAiFunction(content, relPath, options, rateCard);
        case 'PromptTemplate':
            return analyzePromptTemplate(content, relPath, options, rateCard);
        case 'DataStream':
            return analyzeDataStream(content, relPath, options, rateCard);
        default:
            return summarizeSingleAnalysis(relPath, kind, 'UNKNOWN', 'NOT_APPLICABLE', false, [], false, options, rateCard);
    }
}

function buildZeroAnalysis(relPath, options) {
    return {
        file: relPath,
        kind: getMetadataKind(relPath),
        status: 'ABSENT',
        guardrailStatus: 'NOT_APPLICABLE',
        guardrailProtected: false,
        findings: [],
        per1kInvocationsCredits: 0,
        per1kInvocationsUsd: 0,
        monthlyDeltaCredits: options.monthlyVolume === null ? null : 0,
        monthlyDeltaUsd: options.monthlyVolume === null ? null : 0,
        sandboxTestRunCredits: 0,
        sandboxTestRunUsd: 0,
        severity: 'PASS'
    };
}

function evaluateDiffEntry(entry, isTrueDiff, options, rateCard) {
    const beforeAnalysis =
        entry.beforeContent !== null
            ? analyzeContent(entry.beforeContent, entry.previousFile || entry.file, options, rateCard)
            : buildZeroAnalysis(entry.previousFile || entry.file, options);
    const afterAnalysis =
        entry.afterContent !== null
            ? analyzeContent(entry.afterContent, entry.file, options, rateCard)
            : buildZeroAnalysis(entry.file, options);

    const invalidQty = Boolean(rateCard.HAS_INVALID_QUANTITIES);
    const beforeCredits = invalidQty ? null : beforeAnalysis.monthlyDeltaCredits;
    const afterCredits = invalidQty ? null : afterAnalysis.monthlyDeltaCredits;
    const netMonthlyDeltaCredits =
        !invalidQty && beforeCredits !== null && afterCredits !== null ? afterCredits - beforeCredits : null;
    const effectiveUnitRate =
        (entry.changeType === 'DELETED' ? beforeAnalysis.unitUsdRate : afterAnalysis.unitUsdRate) ??
        rateCard.USD_PER_CREDIT;
    const marginalFactor =
        !invalidQty &&
        typeof rateCard.MARGINAL_CASH_FACTOR === 'number' &&
        Number.isFinite(rateCard.MARGINAL_CASH_FACTOR)
            ? rateCard.MARGINAL_CASH_FACTOR
            : null;
    const roundClean = (n) => (n === null ? null : Math.round(n * 1e10) / 1e10);
    const netMonthlyConsumptionValueDeltaUsd =
        netMonthlyDeltaCredits !== null ? roundClean(netMonthlyDeltaCredits * effectiveUnitRate) : null;
    const netMonthlyMarginalCashDeltaUsd =
        netMonthlyConsumptionValueDeltaUsd !== null && marginalFactor !== null
            ? roundClean(netMonthlyDeltaCredits * effectiveUnitRate * marginalFactor)
            : null;
    const netMonthlyDeltaUsd = netMonthlyMarginalCashDeltaUsd;

    const per1kBefore = invalidQty ? null : beforeAnalysis.per1kInvocationsCredits;
    const per1kAfter = invalidQty ? null : afterAnalysis.per1kInvocationsCredits;
    const per1kNet =
        !invalidQty && per1kBefore !== null && per1kAfter !== null ? per1kAfter - per1kBefore : null;
    const per1kNetConsumptionUsd = per1kNet !== null ? roundClean(per1kNet * effectiveUnitRate) : null;
    const per1kNetUsd =
        per1kNetConsumptionUsd !== null && marginalFactor !== null ? roundClean(per1kNetConsumptionUsd * marginalFactor) : null;

    const beforeRuleIds = new Set(beforeAnalysis.findings.map((f) => f.ruleId));
    const afterRuleIds = new Set(afterAnalysis.findings.map((f) => f.ruleId));
    const beforeSeverityByRule = new Map();
    for (const f of beforeAnalysis.findings) {
        const cur = beforeSeverityByRule.get(f.ruleId);
        if (!cur || SEVERITY_RANK[f.severity] > SEVERITY_RANK[cur]) {
            beforeSeverityByRule.set(f.ruleId, f.severity);
        }
    }
    const newlyIntroducedFindings = afterAnalysis.findings.filter((f) => {
        if (!beforeRuleIds.has(f.ruleId)) return true;
        const prevSev = beforeSeverityByRule.get(f.ruleId);
        return prevSev && SEVERITY_RANK[f.severity] > SEVERITY_RANK[prevSev];
    });
    // Missing/unknown mode on `after` NEVER proves a previously quantified risk was resolved (MW-16)
    const resolvedFindings = afterAnalysis.hasUnquantifiedFindings
        ? []
        : beforeAnalysis.findings.filter((f) => !afterRuleIds.has(f.ruleId));
    const hasUnquantifiedFindings = Boolean(
        beforeAnalysis.hasUnquantifiedFindings || afterAnalysis.hasUnquantifiedFindings
    );

    let activeFindings;
    let severity = 'PASS';
    const costDecreased =
        (per1kNet !== null && per1kNet < 0) ||
        (netMonthlyDeltaCredits !== null && netMonthlyDeltaCredits < 0);
    const costIncreased =
        (per1kNet !== null && per1kNet > 0) ||
        (netMonthlyDeltaCredits !== null && netMonthlyDeltaCredits > 0);

    if (!isTrueDiff) {
        activeFindings = afterAnalysis.findings;
        severity = afterAnalysis.severity;
    } else if (entry.changeType === 'DELETED' || entry.changeType === 'UNCHANGED') {
        activeFindings = [];
        severity = 'PASS';
    } else if (
        entry.changeType === 'RENAMED' &&
        !hasUnquantifiedFindings &&
        !costIncreased &&
        newlyIntroducedFindings.length === 0
    ) {
        activeFindings = [];
        severity = 'PASS';
    } else if (!hasUnquantifiedFindings && costDecreased && newlyIntroducedFindings.length === 0) {
        activeFindings = [];
        severity = 'PASS';
    } else if (entry.changeType === 'ADDED') {
        activeFindings = afterAnalysis.findings;
        severity = afterAnalysis.severity;
    } else if (hasUnquantifiedFindings) {
        // Non-comparable transition (either before or after lacks schedule/mode evidence or uses manual NONE): keep delta null AND preserve final risk!
        activeFindings = afterAnalysis.findings;
        severity = afterAnalysis.severity;
    } else {
        activeFindings = costIncreased ? afterAnalysis.findings : newlyIntroducedFindings;
        for (const f of activeFindings) {
            if (SEVERITY_RANK[f.severity] > SEVERITY_RANK[severity]) {
                severity = f.severity;
            }
        }
    }

    const sandboxCredits = invalidQty ? null : severity !== 'PASS' ? afterAnalysis.sandboxTestRunCredits : 0;

    return {
        file: entry.file,
        previousFile: entry.previousFile,
        changeType: entry.changeType,
        kind: entry.changeType === 'DELETED' ? beforeAnalysis.kind : afterAnalysis.kind,
        status: entry.changeType === 'DELETED' ? 'DELETED' : afterAnalysis.status,
        guardrailStatus: entry.changeType === 'DELETED' ? 'NOT_APPLICABLE' : afterAnalysis.guardrailStatus,
        guardrailProtected: entry.changeType === 'DELETED' ? false : afterAnalysis.guardrailProtected,
        hasQuantifiedWorkload:
            entry.changeType === 'DELETED'
                ? Boolean(beforeAnalysis.hasQuantifiedWorkload)
                : Boolean(afterAnalysis.hasQuantifiedWorkload || (isTrueDiff && beforeAnalysis.hasQuantifiedWorkload)),
        hasUnquantifiedFindings,
        manualUsageUnknown: Boolean(afterAnalysis.manualUsageUnknown),
        hasUnknownScheduledSpend: Boolean(
            afterAnalysis.hasUnknownScheduledSpend ||
                (isTrueDiff && beforeAnalysis.hasUnknownScheduledSpend && entry.changeType !== 'DELETED')
        ),
        scheduledMonthlyCredits:
            entry.changeType === 'DELETED' ? 0 : afterAnalysis.scheduledMonthlyCredits ?? afterCredits,
        beforeMonthlyCredits: beforeCredits,
        afterMonthlyCredits: afterCredits,
        netMonthlyDeltaCredits,
        netMonthlyConsumptionValueDeltaUsd,
        netMonthlyMarginalCashDeltaUsd,
        netMonthlyDeltaUsd,
        monthlyDeltaCredits: netMonthlyDeltaCredits,
        monthlyConsumptionValueUsd: netMonthlyConsumptionValueDeltaUsd,
        monthlyMarginalCashUsd: netMonthlyMarginalCashDeltaUsd,
        monthlyDeltaUsd: netMonthlyDeltaUsd,
        per1kInvocationsBeforeCredits: per1kBefore,
        per1kInvocationsAfterCredits: per1kAfter,
        per1kInvocationsNetDeltaCredits: per1kNet,
        per1kInvocationsNetConsumptionValueDeltaUsd: per1kNetConsumptionUsd,
        per1kInvocationsNetDeltaUsd: per1kNetUsd,
        findings: activeFindings,
        beforeFindings: beforeAnalysis.findings,
        afterFindings: afterAnalysis.findings,
        resolvedFindings,
        sandboxTestRunCredits: sandboxCredits,
        sandboxTestRunUsd:
            sandboxCredits !== null && marginalFactor !== null
                ? sandboxCredits * rateCard.USD_PER_CREDIT * marginalFactor
                : null,
        severity
    };
}

function computeOverallVerdict(results, options, rateCard, diffMode) {
    const invalidQty = Boolean(rateCard.HAS_INVALID_QUANTITIES);
    const unquantifiedResultsCount = results.filter((r) => r.hasUnquantifiedFindings).length;
    const manualOnDemandResultsCount = results.filter((r) => r.manualUsageUnknown).length;
    const unknownScheduledResultsCount = results.filter((r) => r.hasUnknownScheduledSpend).length;
    const quantifiedResultsCount = results.filter(
        (r) =>
            !r.hasUnquantifiedFindings &&
            (r.hasQuantifiedWorkload ||
                (r.netMonthlyDeltaCredits !== null && r.netMonthlyDeltaCredits !== 0) ||
                (r.findings || []).some((f) => typeof f.monthlyDeltaCredits === 'number'))
    ).length;
    const onlyUnquantified = unquantifiedResultsCount > 0 && quantifiedResultsCount === 0;
    const totalsPartial = unquantifiedResultsCount > 0 && quantifiedResultsCount > 0;
    const unknownVol = options.monthlyVolume === null || invalidQty || onlyUnquantified;
    const quantificationStatus = invalidQty
        ? 'INVALID_RATE_CARD_QUANTITIES'
        : options.monthlyVolume === null
          ? 'UNKNOWN_VOLUME'
          : onlyUnquantified && manualOnDemandResultsCount > 0 && unknownScheduledResultsCount === 0
            ? 'SCHEDULED_ZERO_MANUAL_UNKNOWN'
            : onlyUnquantified
              ? 'UNQUANTIFIED'
              : totalsPartial
                ? 'PARTIAL_SUBTOTAL'
                : 'QUANTIFIED';
    const roundCleanSum = (n) => (n === null ? null : Math.round(n * 1e6) / 1e6);
    const scheduledMonthlyCredits =
        invalidQty || options.monthlyVolume === null || unknownScheduledResultsCount > 0
            ? null
            : onlyUnquantified && manualOnDemandResultsCount > 0
              ? 0
              : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.scheduledMonthlyCredits) || 0), 0));
    const totalBeforeMonthlyCredits = unknownVol
        ? null
        : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.beforeMonthlyCredits) || 0), 0));
    const totalAfterMonthlyCredits = unknownVol
        ? null
        : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.afterMonthlyCredits) || 0), 0));
    const netMonthlyDeltaCredits = unknownVol
        ? null
        : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.netMonthlyDeltaCredits) || 0), 0));
    const hasMarginalFactor =
        !invalidQty &&
        typeof rateCard.MARGINAL_CASH_FACTOR === 'number' &&
        Number.isFinite(rateCard.MARGINAL_CASH_FACTOR);
    const netMonthlyConsumptionValueDeltaUsd = unknownVol
        ? null
        : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.netMonthlyConsumptionValueDeltaUsd) || 0), 0));
    const netMonthlyMarginalCashDeltaUsd =
        unknownVol || !hasMarginalFactor
            ? null
            : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.netMonthlyMarginalCashDeltaUsd) || 0), 0));
    const netMonthlyDeltaUsd = netMonthlyMarginalCashDeltaUsd;

    const totalPer1kInvocationsNetDeltaCredits =
        invalidQty || onlyUnquantified
            ? null
            : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.per1kInvocationsNetDeltaCredits) || 0), 0));
    const totalPer1kInvocationsNetConsumptionValueDeltaUsd =
        invalidQty || onlyUnquantified
            ? null
            : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.per1kInvocationsNetConsumptionValueDeltaUsd) || 0), 0));
    const totalPer1kInvocationsNetDeltaUsd =
        invalidQty || onlyUnquantified || !hasMarginalFactor
            ? null
            : roundCleanSum(results.reduce((sum, r) => sum + (Number(r.per1kInvocationsNetDeltaUsd) || 0), 0));

    const totalSandboxCredits = invalidQty
        ? null
        : results.reduce((sum, r) => sum + (Number(r.sandboxTestRunCredits) || 0), 0);
    const totalSandboxUsd =
        invalidQty || !hasMarginalFactor
            ? null
            : results.reduce((sum, r) => sum + (Number(r.sandboxTestRunUsd) || 0), 0);

    let maxSeverity = 'PASS';
    let blockCount = 0;
    let warnCount = 0;
    let resolvedFindingsCount = 0;

    for (const r of results) {
        resolvedFindingsCount += (r.resolvedFindings || []).length;
        for (const f of r.findings) {
            if (f.severity === 'BLOCK') blockCount += 1;
            if (f.severity === 'WARN') warnCount += 1;
            if (SEVERITY_RANK[f.severity] > SEVERITY_RANK[maxSeverity]) {
                maxSeverity = f.severity;
            }
        }
    }

    if (netMonthlyDeltaUsd !== null && netMonthlyDeltaUsd > 0) {
        if (netMonthlyDeltaUsd >= options.blockUsd) {
            maxSeverity = 'BLOCK';
        } else if (netMonthlyDeltaUsd >= options.warnUsd && maxSeverity === 'PASS') {
            maxSeverity = 'WARN';
        }
    }

    const rawExitCode = maxSeverity === 'BLOCK' || (options.strict && maxSeverity === 'WARN') ? 1 : 0;
    const exitCode = options.mode === 'advisory' ? 0 : rawExitCode;

    return {
        version: VERSION,
        diffMode,
        mode: options.mode,
        advisoryMode: options.mode === 'advisory',
        volumeBasis: options.volumeBasis,
        monthlyVolume: options.monthlyVolume,
        rateCardStatus: rateCard.RATE_CARD_STATUS,
        rateCardMissingFields: rateCard.MISSING_FIELDS || [],
        rateCardEffectiveDate: rateCard.EFFECTIVE_DATE,
        rateCardExpiresAt: rateCard.EXPIRES_AT ?? null,
        rateCardValidityStatus: rateCard.VALIDITY_STATUS ?? 'UNVERIFIED_DEFAULT',
        commitmentBasis: rateCard.COMMITMENT_BASIS ?? 'UNSPECIFIED_ILLUSTRATIVE',
        marginalCashFactor: hasMarginalFactor ? rateCard.MARGINAL_CASH_FACTOR : null,
        data360TierModel: rateCard.DATA_360_TIER_MODEL ?? 'UNSPECIFIED_ILLUSTRATIVE',
        rateCardSource: rateCard.SOURCE,
        usdPerCredit: rateCard.USD_PER_CREDIT,
        verdict: maxSeverity,
        exitCode,
        filesScanned: results.length,
        hasUnquantifiedFindings: unquantifiedResultsCount > 0,
        unquantifiedResultsCount,
        manualOnDemandResultsCount,
        unknownScheduledResultsCount,
        totalsPartial,
        quantificationStatus,
        scheduledMonthlyCredits,
        quantifiedSubtotalMonthlyDeltaCredits: totalsPartial ? netMonthlyDeltaCredits : null,
        quantifiedSubtotalMonthlyDeltaUsd: totalsPartial ? netMonthlyDeltaUsd : null,
        blockCount,
        warnCount,
        resolvedFindingsCount,
        totalBeforeMonthlyCredits,
        totalAfterMonthlyCredits,
        netMonthlyDeltaCredits,
        netMonthlyConsumptionValueDeltaUsd,
        netMonthlyMarginalCashDeltaUsd,
        netMonthlyDeltaUsd,
        totalMonthlyCredits: netMonthlyDeltaCredits,
        totalMonthlyConsumptionValueUsd: netMonthlyConsumptionValueDeltaUsd,
        totalMonthlyMarginalCashUsd: netMonthlyMarginalCashDeltaUsd,
        totalMonthlyUsd: netMonthlyDeltaUsd,
        annualizedConsumptionValueUsd:
            netMonthlyConsumptionValueDeltaUsd !== null ? roundCleanSum(netMonthlyConsumptionValueDeltaUsd * 12) : null,
        annualizedMarginalCashUsd:
            netMonthlyMarginalCashDeltaUsd !== null ? roundCleanSum(netMonthlyMarginalCashDeltaUsd * 12) : null,
        annualizedRiskUsd: netMonthlyDeltaUsd !== null ? roundCleanSum(netMonthlyDeltaUsd * 12) : null,
        totalPer1kInvocationsNetDeltaCredits,
        totalPer1kInvocationsNetConsumptionValueDeltaUsd,
        totalPer1kInvocationsNetDeltaUsd,
        totalSandboxCredits,
        totalSandboxUsd
    };
}

function renderMarkdownReport(summary, results, options, rateCard) {
    const badgeMap = {
        PASS: '[PASS] Safe to Deploy',
        WARN: '[WARN] Review Required Before Merge',
        BLOCK: summary.advisoryMode
            ? '[BLOCK — ADVISORY MODE] High Flex Credit Risk Flagged (Exit 0)'
            : '[BLOCK] Deployment Halted - High Flex Credit Burn Risk'
    };

    const volDisplay =
        summary.monthlyVolume === null
            ? 'UNKNOWN (`--monthly-volume unknown` — monthly USD omitted; see Per-1k-Invocation risk)'
            : `${formatNumber(summary.monthlyVolume)} invocations/month (\`${summary.volumeBasis}\`)`;

    const lines = [];
    lines.push('<!-- meterward-finops-credit-diff -->');
    lines.push(`# Pre-Deploy CI/CD FinOps Credit-Diff Report v${VERSION} — ${badgeMap[summary.verdict]}`);
    lines.push('');
    lines.push(
        `> **Verdict:** \`${summary.verdict}\` | **Mode:** \`${summary.mode}\` | **CI Exit Code:** \`${summary.exitCode}\` | ` +
            `**Diff Basis:** \`${summary.diffMode}\``
    );
    const factorText =
        summary.marginalCashFactor === null ? 'UNSPECIFIED/INVALID (null)' : String(summary.marginalCashFactor);
    lines.push(
        `> **Volume Basis:** ${volDisplay} | **Rate Card:** \`${summary.rateCardStatus}\` (USD ${rateCard.USD_PER_CREDIT.toFixed(4)}/credit, effective \`${summary.rateCardEffectiveDate}\`, commitment \`${summary.commitmentBasis}\`, marginal cash factor \`${factorText}\`, Data 360 tier \`${summary.data360TierModel}\`)`
    );
    if (summary.hasUnquantifiedFindings) {
        lines.push(
            `> **Unquantified Findings Disclosure:** ${summary.unquantifiedResultsCount} evaluated file(s) contain missing/unrecognized Data Stream \`<refreshFrequency>\` or \`<refreshMode>\`, or manual/on-demand (\`NONE\`) schedules whose monthly trigger volume is unknown, and are NOT priced as verified USD 0.`
        );
    }
    lines.push('');
    lines.push('## Executive Financial Impact Summary');
    lines.push('');
    lines.push('| Metric | Projected Net Delta | Notes |');
    lines.push('| :--- | ---: | :--- |');
    lines.push(
        `| **Net Monthly Delta (Flex Credits)** | **${formatSignedNumber(summary.netMonthlyDeltaCredits)} credits/mo** | \`after - before\` (negative = credit savings / leak removed) |`
    );
    lines.push(
        `| **Net Monthly Consumption Valuation (USD)** | **${formatSignedUsd(summary.netMonthlyConsumptionValueDeltaUsd)}/mo** | Notional value of Flex/Data 360 credit consumption (${summary.rateCardStatus}) |`
    );
    lines.push(
        `| **Net Monthly Marginal Cash Impact (USD)** | **${formatSignedUsd(summary.netMonthlyMarginalCashDeltaUsd)}/mo** | Commitment basis: \`${summary.commitmentBasis}\` (factor \`${summary.marginalCashFactor}\`; USD 0 under \`PREPAID_UNUSED\`) |`
    );
    lines.push(
        `| **Annualized Marginal Cash Exposure (USD)** | **${formatSignedUsd(summary.annualizedRiskUsd)}/yr** | Consumption valuation: ${formatSignedUsd(summary.annualizedConsumptionValueUsd)}/yr — reconcile against contracted Order Form |`
    );
    lines.push(
        `| **Per-1,000-Invocation Net Risk** | **${formatSignedNumber(summary.totalPer1kInvocationsNetDeltaCredits)} cr (${formatSignedUsd(summary.totalPer1kInvocationsNetDeltaUsd)})** | Volume-independent unit risk per 1,000 invocations |`
    );
    lines.push(
        `| **Sandbox QA Run Projection (1,000 tests)** | **${formatNumber(summary.totalSandboxCredits)} credits (${formatUsd(summary.totalSandboxUsd)})** | ${rateCard.SANDBOX_ACTION_CREDITS ?? 'N/A'} credits/action list against shared tenant pool |`
    );
    lines.push(
        `| **Findings Breakdown** | **${summary.blockCount} BLOCK / ${summary.warnCount} WARN / ${summary.resolvedFindingsCount} RESOLVED** | ${summary.filesScanned} Salesforce metadata files evaluated |`
    );
    lines.push('');
    lines.push('## File-by-File Credit-Diff Matrix');
    lines.push('');
    lines.push(
        '| Metadata File | Change | Type | Guardrail Status | Net Delta Credits/mo | Net Delta USD/mo | Per-1k Risk | Status |'
    );
    lines.push('| :--- | :---: | :--- | :---: | ---: | ---: | ---: | :---: |');

    for (const r of results) {
        const fileLabel = r.changeType === 'RENAMED' && r.previousFile ? `${r.previousFile} -> ${r.file}` : r.file;
        const creditStr = formatSignedNumber(r.netMonthlyDeltaCredits);
        const usdStr = formatSignedUsd(r.netMonthlyDeltaUsd);
        const per1kStr = `${formatSignedNumber(r.per1kInvocationsNetDeltaCredits)} cr`;
        lines.push(
            `| \`${escapeMdCell(fileLabel)}\` | \`${r.changeType}\` | ${escapeMdCell(r.kind)} | \`${r.guardrailStatus}\` | ${creditStr} | ${usdStr} | ${per1kStr} | **${r.severity}** |`
        );
    }

    lines.push('');
    const allFindings = results.flatMap((r) => r.findings.map((f) => ({ ...f, file: r.file, kind: r.kind })));

    if (allFindings.length === 0) {
        lines.push('## Detailed Findings');
        lines.push('');
        lines.push('Zero new unmitigated Flex Credit explosion risks introduced in evaluated metadata.');
    } else {
        lines.push('## Detailed Findings & Remediation');
        lines.push('');
        allFindings.forEach((f, idx) => {
            lines.push(`### ${idx + 1}. [${f.severity}] \`${f.ruleId}\` — ${f.title}`);
            lines.push(`- **File:** \`${escapeMdCell(f.file)}\` (Line ${f.line}, ${escapeMdCell(f.kind)})`);
            if (f.excerpt) {
                lines.push(`- **Matched Code/XML:** \`${escapeMdCell(f.excerpt)}\``);
            }
            const p1kCrLabel =
                f.per1kInvocationsCredits === null ? 'N/A' : `+${formatNumber(f.per1kInvocationsCredits)}`;
            const p1kUsdLabel =
                f.per1kInvocationsUsd === null ? 'N/A' : `+${formatUsd(f.per1kInvocationsUsd)}`;
            lines.push(
                `- **Estimated Exposure:** ${formatSignedNumber(f.monthlyDeltaCredits)} Flex Credits/month (**${formatSignedUsd(f.monthlyDeltaUsd)}/month**) | Per-1k invocations: ${p1kCrLabel} cr (${p1kUsdLabel})`
            );
            lines.push(`- **Root Cause:** ${f.detail}`);
            lines.push(`- **Recommended Fix:** ${f.remediation}`);
            lines.push('');
        });
    }

    lines.push('---');
    lines.push(
        `_Generated locally by **MeterWard Pre-Deploy CI/CD Credit-Diff Estimator v${VERSION}** (MIT CLI License — see \`LICENSE-MIT-CLI.txt\`; Zero-Egress Static Analysis, 0 outbound HTTP calls). Rate card status: \`${summary.rateCardStatus}\`._`
    );
    return lines.join('\n');
}

function parseCliArgs(argv) {
    const options = {
        files: [],
        dirs: [],
        beforeDir: null,
        afterDir: null,
        gitDiff: null,
        rateCardPath: null,
        output: null,
        jsonOutput: null,
        monthlyVolume: 25000,
        volumeBasis: 'ILLUSTRATIVE_DEFAULT_25000',
        blockUsd: 1500,
        warnUsd: 250,
        mode: 'advisory',
        strict: false,
        version: false,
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
        } else if (arg === '--version' || arg === '-v') {
            options.version = true;
        } else if (arg === '--dir') {
            options.dirs.push(requireValue(argv, i, '--dir'));
            i += 1;
        } else if (arg === '--before-dir') {
            options.beforeDir = requireValue(argv, i, '--before-dir');
            i += 1;
        } else if (arg === '--after-dir') {
            options.afterDir = requireValue(argv, i, '--after-dir');
            i += 1;
        } else if (arg === '--files') {
            options.files.push(
                ...requireValue(argv, i, '--files')
                    .split(',')
                    .map((s) => s.trim())
                    .filter(Boolean)
            );
            i += 1;
        } else if (arg === '--git-diff') {
            options.gitDiff = requireValue(argv, i, '--git-diff');
            i += 1;
        } else if (arg === '--rate-card') {
            options.rateCardPath = requireValue(argv, i, '--rate-card');
            i += 1;
        } else if (arg === '--mode') {
            const val = requireValue(argv, i, '--mode').toLowerCase();
            if (val !== 'advisory' && val !== 'enforce') {
                throw new Error(`Invalid --mode "${val}". Allowed values: advisory, enforce.`);
            }
            options.mode = val;
            i += 1;
        } else if (arg === '--output') {
            options.output = requireValue(argv, i, '--output');
            i += 1;
        } else if (arg === '--json') {
            options.jsonOutput = requireValue(argv, i, '--json');
            i += 1;
        } else if (arg === '--monthly-volume') {
            const rawVol = requireValue(argv, i, '--monthly-volume').trim();
            if (rawVol.toLowerCase() === 'unknown') {
                options.monthlyVolume = null;
                options.volumeBasis = 'UNKNOWN_VOLUME';
            } else {
                const parsed = Number(rawVol);
                if (!Number.isFinite(parsed) || parsed <= 0) {
                    throw new Error(`Invalid --monthly-volume "${rawVol}". Provide a positive number or "unknown".`);
                }
                options.monthlyVolume = Math.round(parsed);
                options.volumeBasis = `USER_SUPPLIED_${options.monthlyVolume}`;
            }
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
    console.log(
        `
MeterWard Pre-Deploy CI/CD Credit-Diff Estimator v${VERSION} (Zero-Egress Pure Node.js CLI | MIT License)
Usage:
  node scripts/cicd-credit-diff.mjs --dir samples --output SAMPLE_PR_CREDIT_DIFF_REPORT.md
  node scripts/cicd-credit-diff.mjs --before-dir ./snap-before --after-dir ./snap-after --json diff.json
  node scripts/cicd-credit-diff.mjs --git-diff origin/main --mode advisory --output pr-comment.md
  node scripts/cicd-credit-diff.mjs --dir samples --monthly-volume unknown --rate-card ./contract-rates.json

Options:
  --git-diff <baseRef>     True before-vs-after diff comparing <baseRef> vs working tree (ACMRD incl. deletions & renames)
  --before-dir <path>      Baseline snapshot directory for before-vs-after diff (pair with --after-dir or --dir)
  --after-dir <path>       Target snapshot directory for before-vs-after diff
  --dir <path>             Recursively scan Salesforce metadata files in directory
  --files <csv>            Comma-separated list of metadata files to analyze
  --rate-card <json>       Contracted rate-card JSON (usdPerCredit, effectiveDate, action credits)
  --monthly-volume <n|unknown>  Monthly invocations per action (default: 25000 ILLUSTRATIVE_DEFAULT_25000, or 'unknown')
  --mode <advisory|enforce>     Enforcement mode (default: advisory — exits 0 with diagnostics until calibrated; pass --mode enforce to exit 1 on BLOCK)
  --block-usd <num>        Net monthly USD delta threshold to BLOCK PR (default: 1500)
  --warn-usd <num>         Net monthly USD delta threshold to WARN PR (default: 250)
  --strict                 Also exit with code 1 on WARN (when in enforce mode)
  --output <path>          Write Markdown PR comment report to file
  --json <path>            Write machine-readable JSON report to file
  -v, --version            Show CLI version
  -h, --help               Show this help text
`.trim()
    );
}

function main() {
    const cwd = process.cwd();
    const options = parseCliArgs(process.argv.slice(2));

    if (options.version) {
        console.log(`cicd-credit-diff v${VERSION}`);
        process.exit(0);
    }

    if (options.help) {
        printUsage();
        process.exit(0);
    }

    const rateCard = loadRateCard(options.rateCardPath);

    let entries = [];
    let isTrueDiff = false;
    let diffMode = 'SINGLE_SNAPSHOT';

    if (options.beforeDir) {
        const afterTarget = options.afterDir || options.dirs[0];
        if (!afterTarget) {
            throw new Error('--before-dir requires --after-dir <path> (or --dir <path>).');
        }
        isTrueDiff = true;
        diffMode = 'SNAPSHOT_DIR_DIFF';
        entries = collectSnapshotDirDiffEntries(path.resolve(cwd, options.beforeDir), path.resolve(cwd, afterTarget));
    } else if (options.gitDiff) {
        isTrueDiff = true;
        diffMode = 'GIT_DIFF';
        entries = collectGitDiffEntries(options.gitDiff, cwd);
    } else {
        const fileSet = new Set();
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

        if (fileSet.size === 0 && options.dirs.length === 0 && options.files.length === 0) {
            const defaultDir = path.resolve(cwd, 'force-app');
            if (fs.existsSync(defaultDir)) {
                for (const f of collectFilesRecursively(defaultDir)) {
                    fileSet.add(f);
                }
            }
        }

        entries = Array.from(fileSet)
            .sort()
            .map((absPath) => ({
                file: path.relative(cwd, absPath).replace(/\\/g, '/'),
                previousFile: null,
                changeType: 'SNAPSHOT',
                beforeContent: null,
                afterContent: fs.readFileSync(absPath, 'utf8')
            }));
    }

    const results = entries.map((entry) => evaluateDiffEntry(entry, isTrueDiff, options, rateCard));
    const summary = computeOverallVerdict(results, options, rateCard, diffMode);
    const markdown = renderMarkdownReport(summary, results, options, rateCard);

    console.log(markdown);

    if (options.output) {
        const outAbs = path.resolve(cwd, options.output);
        fs.mkdirSync(path.dirname(outAbs), { recursive: true });
        fs.writeFileSync(outAbs, markdown + '\n', 'utf8');
    }

    if (options.jsonOutput) {
        const jsonAbs = path.resolve(cwd, options.jsonOutput);
        fs.mkdirSync(path.dirname(jsonAbs), { recursive: true });
        fs.writeFileSync(jsonAbs, JSON.stringify({ version: VERSION, rateCard, summary, results }, null, 2) + '\n', 'utf8');
    }

    process.exit(summary.exitCode);
}

main();
