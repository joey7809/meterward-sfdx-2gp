#!/usr/bin/env node
/**
 * sf-credit-leak-scanner.mjs
 * ============================================================================
 * Salesforce Agentforce & Data 360 Credit Leak Scanner (v2.5.1)
 * License: MIT — see LICENSE-MIT-CLI.txt (covers standalone CLI diagnostic
 *          utilities ONLY; force-app/ 2GP managed package is proprietary under
 *          separate license).
 * Dependencies: ZERO (Node.js >= 20 built-ins only)
 * Security Architecture: 100% Local Zero-Egress, Strictly Read-Only
 *
 * ZERO-EGRESS GUARANTEE:
 *   This file does NOT import http, https, net, tls, dns, dgram, or use the Fetch API.
 *   All analysis runs locally on your workstation or via read-only local `sf` CLI
 *   queries against your own authenticated Salesforce org. Zero bytes ever leave
 *   your environment to MeterWard/Clock & Comet servers.
 *
 * Usage:
 *   node sf-credit-leak-scanner.mjs --demo
 *   node sf-credit-leak-scanner.mjs --project-dir ./force-app
 *   node sf-credit-leak-scanner.mjs --project-dir ./my-org --rate-card ./rates.json
 *   node sf-credit-leak-scanner.mjs --target-org my-sandbox
 *   node sf-credit-leak-scanner.mjs --target-org prod-ro --project-dir ./force-app --out audit.html
 * ============================================================================
 */

import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const VERSION = '2.5.1';
const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const SHARED_DEMO_SNAPSHOT_PATH = path.resolve(__dirname, '..', 'samples', 'shared-demo-snapshot.json');

// Default Illustrative Salesforce List-Price Benchmarks (unverified until customer supplies --rate-card)
const DEFAULT_RATE_CARD = Object.freeze({
  packSizeCredits: 100_000,
  packPriceUsd: 500,
  usdPerCredit: 0.005, // USD 500 / 100,000 Flex Credits (list reference)
  standardActionCredits: 20, // Standard Agentforce action (prod list)
  voiceActionCredits: 30, // Applicable voice Agentforce action (prod list; voice may also meter per-minute)
  sandboxActionCredits: 16, // Sandbox Agentforce action (shared tenant entitlement)
  registeredExternalSimpleActionCredits: 2, // Registered external/third-party simple action metering where applicable
  promptActionCredits: 20, // Prompt Builder / EinsteinLLM action (defaults to standardActionCredits when omitted)
  datastreamFullRefreshCreditsPerRun: 180, // Illustrative Data 360 FULL_REFRESH credits per modeled run
  datastreamIncrementalCreditsPerRun: 10, // Illustrative Data 360 incremental/upsert credits per modeled run
  data360TierModel: 'UNSPECIFIED_ILLUSTRATIVE',
  data360TierMultiplier: 1.0,
  data360UsdPerCredit: 0.005,
  commitmentBasis: 'UNSPECIFIED_ILLUSTRATIVE',
  marginalCashFactor: 1.0,
  effectiveDate: '2026-01-15',
  expiresAt: null,
  validityStatus: 'UNVERIFIED_DEFAULT',
  rateCardStatus: 'ILLUSTRATIVE_LIST_PRICING_UNVERIFIED',
  source: 'Default Public Salesforce List Reference (Not Contracted Net Pricing)'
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
  if (
    dt.getUTCFullYear() !== year ||
    dt.getUTCMonth() + 1 !== month ||
    dt.getUTCDate() !== day
  ) {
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

// Core MeterWard 2GP framework files classified as EXEMPT_FRAMEWORK (not customer workloads)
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

const SF_METADATA_FILE_REGEX =
  /(\.flow-meta\.xml|\.cls|\.trigger|\.botversion-meta\.xml|\.bot-meta\.xml|\.genaifunction-meta\.xml|\.genaiplugin-meta\.xml|\.genaiplannerbundle-meta\.xml|\.prompttemplate-meta\.xml|\.datastream-meta\.xml|-meta\.xml|datastream[^/\\]*\.xml|calcinsight[^/\\]*\.xml|calculatedinsight[^/\\]*\.xml|dataspace[^/\\]*\.xml|tenantconsumptionalert[^/\\]*\.xml)$/i;

const GUARDRAIL_INVOCATION_REGEX =
  /\b(FinOpsGuardrailService\s*\.\s*(?:checkBudget|checkBudgetBulk|evaluateGuardrail)|FinOpsGuardrailFacade\s*\.\s*(?:checkBudget|evaluateGuardrail)|MeterWard_Budget_Check_Subflow|FinOps_Guardrail_Check|evaluateGuardrail|enforceCreditCap)\b/i;

const FLOW_GUARDRAIL_XML_REGEX =
  /<actionName>[^<]*(FinOpsGuardrail|FinOpsGuardrailFacade|evaluateGuardrail|FinOps_Guardrail)[^<]*<\/actionName>|<flowName>[^<]*(FinOps_Guardrail|MeterWard_Budget_Check)[^<]*<\/flowName>/i;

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
  if (n === null || n === undefined || Number.isNaN(Number(n))) return 'N/A';
  return new Intl.NumberFormat('en-US').format(Math.round(Number(n)));
}

function formatUsd(amount) {
  if (amount === null || amount === undefined || Number.isNaN(Number(amount))) return 'N/A';
  const val = Math.round(Number(amount));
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

function loadRateCard(rateCardPath) {
  if (!rateCardPath) {
    return { ...DEFAULT_RATE_CARD, missingFields: [] };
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
  const parsedUsdPerCredit = toStrictJsonNumber(usdField.value);
  const parsedPackSize = toStrictJsonNumber(packSizeField.value);
  const parsedPackPrice = toStrictJsonNumber(packPriceField.value);
  const hasUsdPerCredit = usdField.present && Number.isFinite(parsedUsdPerCredit) && parsedUsdPerCredit > 0;
  const hasPackPricing =
    packSizeField.present &&
    packPriceField.present &&
    Number.isFinite(parsedPackSize) &&
    parsedPackSize > 0 &&
    Number.isFinite(parsedPackPrice) &&
    parsedPackPrice > 0;
  if (usdField.present && !hasUsdPerCredit) {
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
  if (!hasUsdPerCredit && !hasPackPricing) {
    missingFields.push('usdPerCredit (or packSizeCredits + packPriceUsd)');
  }
  if (hasUsdPerCredit && hasPackPricing) {
    const derived = parsedPackPrice / parsedPackSize;
    const tol = Math.max(1e-7, derived * 1e-4);
    if (Math.abs(parsedUsdPerCredit - derived) > tol) {
      missingFields.push(
        `pricing coherence mismatch (usdPerCredit=${parsedUsdPerCredit} != packPriceUsd/packSizeCredits=${derived.toFixed(6)})`
      );
    }
  }

  const todayUtc = new Date().toISOString().slice(0, 10);
  const effDateField = resolveRateCardField(raw, 'effectiveDate', 'EFFECTIVE_DATE');
  const rawEffDate = !effDateField.conflict && typeof effDateField.value === 'string' ? effDateField.value.trim() : '';
  const validEffDate = parseStrictIsoDate(rawEffDate);
  if (effDateField.conflict) {
    missingFields.push(`effectiveDate (conflicting alias values: ${effDateField.keys.join(', ')})`);
  } else if (!validEffDate) {
    missingFields.push(
      rawEffDate
        ? `effectiveDate (invalid calendar date "${rawEffDate}")`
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

  const numericChecks = [
    ['standardActionCredits', 'STANDARD_ACTION_CREDITS', 1],
    ['voiceActionCredits', 'VOICE_ACTION_CREDITS', 1],
    ['sandboxActionCredits', 'SANDBOX_ACTION_CREDITS', 1],
    ['registeredExternalSimpleActionCredits', 'REGISTERED_EXTERNAL_SIMPLE_ACTION_CREDITS', 0]
  ];
  const validatedRequired = {};
  for (const [key, alias, minVal] of numericChecks) {
    const field = resolveRateCardField(raw, key, alias);
    if (!field.present) {
      missingFields.push(key);
      validatedRequired[key] = DEFAULT_RATE_CARD[key];
      continue;
    }
    const parsedVal = toStrictJsonNumber(field.value);
    if (!Number.isFinite(parsedVal) || parsedVal < minVal) {
      missingFields.push(`${key} (invalid type or out of range; must be JSON number >= ${minVal})`);
      invalidQuantityFields.push(key);
      validatedRequired[key] = null;
    } else {
      validatedRequired[key] = parsedVal;
    }
  }
  const optionalQuantityChecks = [
    ['promptActionCredits', 'PROMPT_ACTION_CREDITS', 1, validatedRequired.standardActionCredits ?? DEFAULT_RATE_CARD.promptActionCredits],
    ['datastreamFullRefreshCreditsPerRun', 'DATASTREAM_FULL_REFRESH_CREDITS_PER_RUN', 1, DEFAULT_RATE_CARD.datastreamFullRefreshCreditsPerRun],
    ['datastreamIncrementalCreditsPerRun', 'DATASTREAM_INCREMENTAL_CREDITS_PER_RUN', 0, DEFAULT_RATE_CARD.datastreamIncrementalCreditsPerRun]
  ];
  const validatedOptional = {};
  for (const [optKey, optAlias, minVal, fallbackVal] of optionalQuantityChecks) {
    const field = resolveRateCardField(raw, optKey, optAlias);
    if (!field.present) {
      validatedOptional[optKey] = fallbackVal;
      continue;
    }
    const parsedOpt = toStrictJsonNumber(field.value);
    if (!Number.isFinite(parsedOpt) || parsedOpt < minVal) {
      missingFields.push(`${optKey} (invalid type or out of range; must be JSON number >= ${minVal})`);
      invalidQuantityFields.push(optKey);
      validatedOptional[optKey] = null;
    } else {
      validatedOptional[optKey] = parsedOpt;
    }
  }
  const data360ModelField = resolveRateCardField(raw, 'data360TierModel', 'DATA_360_TIER_MODEL');
  const data360ModelVal = !data360ModelField.conflict ? data360ModelField.value : undefined;
  if (data360ModelField.conflict) {
    missingFields.push(`data360TierModel (conflicting alias values: ${data360ModelField.keys.join(', ')})`);
  } else if (typeof data360ModelVal !== 'string' || !data360ModelVal.trim()) {
    missingFields.push('data360TierModel');
  }
  const commitmentField = resolveRateCardField(raw, 'commitmentBasis', 'COMMITMENT_BASIS');
  const commitmentVal = !commitmentField.conflict ? commitmentField.value : undefined;
  const commitmentBasis =
    typeof commitmentVal === 'string' && commitmentVal.trim()
      ? commitmentVal.trim().toUpperCase()
      : '';
  if (commitmentField.conflict) {
    missingFields.push(`commitmentBasis (conflicting alias values: ${commitmentField.keys.join(', ')})`);
  } else if (!commitmentBasis) {
    missingFields.push('commitmentBasis');
  }
  const marginalField = resolveRateCardField(raw, 'marginalCashFactor', 'MARGINAL_CASH_FACTOR');
  const marginalCashFactor = resolveMarginalCashFactor(
    commitmentBasis,
    marginalField,
    missingFields,
    commitmentField.conflict
  );

  const packSizeCredits = hasPackPricing ? parsedPackSize : DEFAULT_RATE_CARD.packSizeCredits;
  const packPriceUsd = hasPackPricing ? parsedPackPrice : DEFAULT_RATE_CARD.packPriceUsd;
  const usdPerCredit = hasUsdPerCredit
    ? parsedUsdPerCredit
    : hasPackPricing
      ? packPriceUsd / packSizeCredits
      : DEFAULT_RATE_CARD.usdPerCredit;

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
    packSizeCredits: Number.isFinite(packSizeCredits) && packSizeCredits > 0 ? packSizeCredits : DEFAULT_RATE_CARD.packSizeCredits,
    packPriceUsd: Number.isFinite(packPriceUsd) && packPriceUsd > 0 ? packPriceUsd : usdPerCredit * 100_000,
    usdPerCredit,
    standardActionCredits: validatedRequired.standardActionCredits,
    voiceActionCredits: validatedRequired.voiceActionCredits,
    sandboxActionCredits: validatedRequired.sandboxActionCredits,
    registeredExternalSimpleActionCredits: validatedRequired.registeredExternalSimpleActionCredits,
    promptActionCredits: validatedOptional.promptActionCredits,
    datastreamFullRefreshCreditsPerRun: validatedOptional.datastreamFullRefreshCreditsPerRun,
    datastreamIncrementalCreditsPerRun: validatedOptional.datastreamIncrementalCreditsPerRun,
    data360TierModel:
      typeof data360ModelVal === 'string' && data360ModelVal.trim()
        ? data360ModelVal.trim()
        : 'UNSPECIFIED_ILLUSTRATIVE',
    data360TierMultiplier,
    data360UsdPerCredit,
    commitmentBasis: commitmentBasis || 'UNSPECIFIED_ILLUSTRATIVE',
    marginalCashFactor,
    hasInvalidQuantities,
    invalidQuantityFields,
    effectiveDate: validEffDate || rawEffDate || 'UNSPECIFIED',
    expiresAt: validExpiresAt,
    validityStatus,
    rateCardStatus,
    missingFields,
    source: path.basename(absPath)
  };
}

function printHelp() {
  console.log(`
${c.bold}${c.cyan}Salesforce Credit Leak Scanner v${VERSION}${c.reset}
100% Local Zero-Egress FinOps Audit for Salesforce Agentforce & Data 360
License: MIT (CLI utilities only — see LICENSE-MIT-CLI.txt) | Zero npm dependencies | Strictly Read-Only

${c.bold}USAGE:${c.reset}
  node sf-credit-leak-scanner.mjs --demo [options]
  node sf-credit-leak-scanner.mjs --project-dir <path> [options]
  node sf-credit-leak-scanner.mjs --target-org <alias> [options]
  node sf-credit-leak-scanner.mjs --target-org <alias> --project-dir <path> [options]

${c.bold}MODES:${c.reset}
  --demo                 Load deterministic synthetic sample (samples/shared-demo-snapshot.json,
                         clearly labeled SYNTHETIC_DEMO_ILLUSTRATIVE; no org connection required).
  --project-dir <path>   Statically scan a local SFDX repository (Flows, Apex Triggers,
                         Apex Classes, BotVersions, GenAiPlannerBundles, Data Streams,
                         Calculated Insights, and Data Space mappings).
  --target-org <alias>   Execute strictly read-only 'sf' CLI SOQL / Tooling queries
                         against an authenticated Salesforce org alias or username.

${c.bold}OPTIONS:${c.reset}
  --rate-card <json>     Optional contracted rate-card JSON (usdPerCredit, effectiveDate, action credits).
                         When omitted, estimates are marked ILLUSTRATIVE_LIST_PRICING_UNVERIFIED.
  --out <file>           Output path for the self-contained HTML report
                         (default: ./credit-leak-audit-report.html).
  --json <file>          Optional path to write structured JSON findings.
  --no-delay             Skip visual step pacing in --demo mode.
  --version              Print scanner version and exit.
  --help, -h             Show this help message.

${c.bold}EXAMPLES:${c.reset}
  node sf-credit-leak-scanner.mjs --demo --out SAMPLE_CREDIT_LEAK_REPORT.html
  node sf-credit-leak-scanner.mjs --project-dir ./force-app --out sfdx-audit.html
  node sf-credit-leak-scanner.mjs --project-dir ./my-org --rate-card ./contract-rates.json --json audit.json
  node sf-credit-leak-scanner.mjs --target-org prod-readonly --json audit.json
`);
}

function parseArgs(argv) {
  const opts = {
    demo: false,
    projectDir: null,
    targetOrg: null,
    rateCardPath: null,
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
    } else if (arg === '--rate-card') {
      opts.rateCardPath = requireOptionValue(argv, i, '--rate-card');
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
// XML STRUCTURAL WELL-FORMEDNESS VALIDATOR & SAFE LOCAL FILE SCANNER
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

// Strict XML 1.0 Section 2.2 well-formedness validator (MW-01) — purely syntactic, decoupled from Salesforce schema!
// Rejects disallowed XML 1.0 characters (including raw controls and numeric char refs &#0;, &#x1;, surrogates, 0xFFFE/FFFF),
// unescaped '&' (e.g. "Case & Summarizer"), unquoted attributes, duplicate attributes, mismatched/unclosed tags,
// and multiple roots; accepts valid self-closing tags such as <dummy attr="a"/> and valid char refs such as &#x26;.
const XML_ENTITY_RE = /^&(?:amp|lt|gt|quot|apos|#([0-9]+)|#x([0-9a-fA-F]+));/;
const XML_NAME_START_RE = /^[A-Za-z_]/;
const XML_NAME_CHAR_RE = /^[A-Za-z0-9:._-]/;

function isValidXml10CodePoint(cp) {
  if (!Number.isInteger(cp) || cp < 0) return false;
  return (
    cp === 0x09 ||
    cp === 0x0a ||
    cp === 0x0d ||
    (cp >= 0x20 && cp <= 0xd7ff) ||
    (cp >= 0xe000 && cp <= 0xfffd) ||
    (cp >= 0x10000 && cp <= 0x10ffff)
  );
}

function hasOnlyValidXml10RawChars(src) {
  for (let i = 0; i < src.length; ) {
    const cp = src.codePointAt(i);
    if (!isValidXml10CodePoint(cp)) return false;
    i += cp > 0xffff ? 2 : 1;
  }
  return true;
}

function hasOnlyValidXmlEntities(segment) {
  for (let i = 0; i < segment.length; i += 1) {
    if (segment[i] === '&') {
      const m = XML_ENTITY_RE.exec(segment.slice(i));
      if (!m) return false;
      if (m[1] !== undefined || m[2] !== undefined) {
        const digits = (m[1] !== undefined ? m[1] : m[2]).replace(/^0+/, '') || '0';
        if (digits.length > 8) return false;
        const cp = m[1] !== undefined ? Number.parseInt(digits, 10) : Number.parseInt(digits, 16);
        if (!isValidXml10CodePoint(cp)) return false;
      }
      i += m[0].length - 1;
    }
  }
  return true;
}

// Strict W3C XML 1.0 Section 2.8 [23] XMLDecl grammar (rejects unquoted version=1.0, wrong casing, wrong order, unknown pseudo-attrs)
const XML_DECL_STRICT_RE =
  /^<\?xml[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*(?:"1\.[0-9]+"|'1\.[0-9]+')(?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*(?:"[A-Za-z][A-Za-z0-9._-]*"|'[A-Za-z][A-Za-z0-9._-]*'))?(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*(?:"(?:yes|no)"|'(?:yes|no)'))?[ \t\r\n]*\?>$/;
const PI_TARGET_STRICT_RE = /^[A-Za-z_][A-Za-z0-9:._-]*$/;

function validateXmlProcessingInstruction(piRaw, atStartOfDocument) {
  const inner = piRaw.slice(2, -2);
  if (!inner) return false;
  let targetEnd = 0;
  while (targetEnd < inner.length && !/[ \t\r\n]/.test(inner[targetEnd])) {
    targetEnd += 1;
  }
  const target = inner.slice(0, targetEnd);
  if (!PI_TARGET_STRICT_RE.test(target)) return false;
  if (target.toLowerCase() === 'xml') {
    // XMLDecl MUST appear at byte 0 with exact lowercase 'xml' and valid VersionInfo/EncodingDecl/SDDecl
    if (!atStartOfDocument || target !== 'xml') return false;
    return XML_DECL_STRICT_RE.test(piRaw);
  }
  return true;
}

function validateXmlStructure(content) {
  const src = String(content || '').replace(/^\uFEFF/, '');
  if (!hasOnlyValidXml10RawChars(src)) return false;
  const len = src.length;
  let pos = 0;
  const stack = [];
  let rootSeen = false;
  let rootClosed = false;

  const isWs = (ch) => ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r';
  const skipWs = () => {
    while (pos < len && isWs(src[pos])) pos += 1;
  };
  const readName = () => {
    if (pos >= len || !XML_NAME_START_RE.test(src[pos])) return null;
    const start = pos;
    pos += 1;
    while (pos < len && XML_NAME_CHAR_RE.test(src[pos])) pos += 1;
    return src.slice(start, pos);
  };

  while (pos < len) {
    const lt = src.indexOf('<', pos);
    if (lt === -1) {
      const tail = src.slice(pos);
      if (tail.trim().length > 0) return false;
      break;
    }
    const textChunk = src.slice(pos, lt);
    if (stack.length === 0) {
      if (textChunk.trim().length > 0) return false;
    } else {
      if (textChunk.includes(']]>') || !hasOnlyValidXmlEntities(textChunk)) return false;
    }
    pos = lt;

    // Comment <!-- ... -->
    if (src.startsWith('<!--', pos)) {
      const end = src.indexOf('-->', pos + 4);
      if (end === -1) return false;
      const body = src.slice(pos + 4, end);
      if (body.includes('--') || body.endsWith('-')) return false;
      pos = end + 3;
      continue;
    }
    // CDATA <![CDATA[ ... ]]>
    if (src.startsWith('<![CDATA[', pos)) {
      if (stack.length === 0) return false;
      const end = src.indexOf(']]>', pos + 9);
      if (end === -1) return false;
      pos = end + 3;
      continue;
    }
    // Processing Instruction or XML Declaration <? ... ?>
    if (src.startsWith('<?', pos)) {
      const end = src.indexOf('?>', pos + 2);
      if (end === -1) return false;
      const piRaw = src.slice(pos, end + 2);
      if (!validateXmlProcessingInstruction(piRaw, pos === 0)) return false;
      pos = end + 2;
      continue;
    }
    // DOCTYPE <!DOCTYPE ... >
    if (src.startsWith('<!DOCTYPE', pos)) {
      if (rootSeen) return false;
      const end = src.indexOf('>', pos + 9);
      if (end === -1) return false;
      pos = end + 1;
      continue;
    }
    // Closing tag </name>
    if (src.startsWith('</', pos)) {
      pos += 2;
      const closeName = readName();
      if (!closeName) return false;
      skipWs();
      if (pos >= len || src[pos] !== '>') return false;
      pos += 1;
      if (stack.length === 0 || stack[stack.length - 1] !== closeName) return false;
      stack.pop();
      if (stack.length === 0) rootClosed = true;
      continue;
    }

    // Opening or self-closing tag <name attr="val" ... />
    if (rootClosed) return false;
    pos += 1;
    const openName = readName();
    if (!openName) return false;
    rootSeen = true;

    const seenAttrs = new Set();
    let selfClosing = false;
    while (pos < len) {
      const beforeWs = pos;
      skipWs();
      if (pos >= len) return false;
      if (src[pos] === '>') {
        pos += 1;
        break;
      }
      if (src[pos] === '/' && src[pos + 1] === '>') {
        selfClosing = true;
        pos += 2;
        break;
      }
      // Attributes MUST be preceded by whitespace
      if (pos === beforeWs) return false;
      const attrName = readName();
      if (!attrName || seenAttrs.has(attrName)) return false;
      seenAttrs.add(attrName);
      skipWs();
      if (pos >= len || src[pos] !== '=') return false;
      pos += 1;
      skipWs();
      if (pos >= len || (src[pos] !== '"' && src[pos] !== "'")) return false;
      const quote = src[pos];
      pos += 1;
      const valStart = pos;
      const closeQuote = src.indexOf(quote, pos);
      if (closeQuote === -1) return false;
      const attrVal = src.slice(valStart, closeQuote);
      if (attrVal.includes('<') || !hasOnlyValidXmlEntities(attrVal)) return false;
      pos = closeQuote + 1;
    }

    if (!selfClosing) {
      stack.push(openName);
    } else if (stack.length === 0) {
      rootClosed = true;
    }
  }

  return rootSeen && rootClosed && stack.length === 0;
}

function walkFilesSafe(dirPath, collected = [], walkState = { accessDenied: false, errors: [] }) {
  let entries;
  try {
    entries = fs.readdirSync(dirPath, { withFileTypes: true });
  } catch (err) {
    if (err && (err.code === 'EACCES' || err.code === 'EPERM')) {
      walkState.accessDenied = true;
    }
    walkState.errors.push(`${dirPath}: ${err.message}`);
    return collected;
  }

  for (const entry of entries) {
    if (SKIP_DIRS.has(entry.name)) continue;
    const fullPath = path.join(dirPath, entry.name);
    if (entry.isDirectory()) {
      walkFilesSafe(fullPath, collected, walkState);
    } else if (entry.isFile()) {
      collected.push(fullPath);
    }
  }
  return collected;
}

function readSafeUtf8Detailed(filePath) {
  try {
    const stat = fs.statSync(filePath);
    if (stat.size > 5 * 1024 * 1024) {
      return { ok: false, accessDenied: false, error: 'File exceeds 5MB scan safety limit' };
    }
    return { ok: true, accessDenied: false, content: fs.readFileSync(filePath, 'utf8') };
  } catch (err) {
    const denied = Boolean(err && (err.code === 'EACCES' || err.code === 'EPERM'));
    return { ok: false, accessDenied: denied, error: err ? err.message : 'Read failed' };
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

function isCoreFrameworkFile(filePath) {
  return CORE_FRAMEWORK_FILES.has(path.basename(filePath).toLowerCase());
}

function isTestApexClass(content, filePath) {
  const base = path.basename(filePath).toLowerCase();
  return base.endsWith('.cls') && (/@isTest\b/i.test(content) || base.endsWith('test.cls'));
}

function hasExecutableGuardrailCall(executable, filePath) {
  const lower = String(filePath || '').toLowerCase();
  if (lower.endsWith('.flow-meta.xml')) {
    return FLOW_GUARDRAIL_XML_REGEX.test(executable);
  }
  if (lower.endsWith('.cls') || lower.endsWith('.trigger')) {
    return GUARDRAIL_INVOCATION_REGEX.test(executable);
  }
  return GUARDRAIL_INVOCATION_REGEX.test(executable) || FLOW_GUARDRAIL_XML_REGEX.test(executable);
}

function detectApexPromptAction(executableBody) {
  return /(ConnectApi\.EinsteinLLM|generatePromptResponse|generateMessagesForPromptTemplate|EinsteinPrompt|EinsteinLLM|promptTemplate)/i.test(
    String(executableBody || '')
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

function scanLocalProject(projectDir) {
  const resolved = path.resolve(projectDir);
  if (!fs.existsSync(resolved)) {
    throw new Error(`Project directory does not exist: ${resolved}`);
  }
  let stat;
  try {
    stat = fs.statSync(resolved);
  } catch (err) {
    if (err && (err.code === 'EACCES' || err.code === 'EPERM')) {
      return buildAccessDeniedInventory(resolved, err.message);
    }
    throw err;
  }
  if (!stat.isDirectory()) {
    throw new Error(`Project path is not a folder: ${resolved}`);
  }

  const walkState = { accessDenied: false, errors: [] };
  const allFiles = walkFilesSafe(resolved, [], walkState);
  const rel = (f) => path.relative(resolved, f).replace(/\\/g, '/');

  const inventory = {
    sourceType: 'SFDX Local Metadata Scan',
    scanMode: 'LOCAL_REPO',
    targetLabel: resolved,
    isSandbox: false,
    filesScanned: allFiles.length,
    sfMetadataFilesDiscovered: 0,
    parseableSfFiles: 0,
    customerWorkloadFiles: 0,
    malformedXmlFiles: [],
    unreadableFiles: [],
    accessDenied: walkState.accessDenied,
    activeBots: [],
    protectedBots: [],
    partialBots: [],
    unwrappedBots: [],
    unverifiedBots: [],
    genAiFunctions: [],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    resources: [],
    resourceCoverage: {
      protected: 0,
      partial: 0,
      unprotected: 0,
      unverified: 0,
      exemptFramework: 0,
      testClasses: 0
    },
    trap10xFlows: [],
    trap10xTriggers: [],
    trap10xApex: [],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [],
    routineIncrementalDataStreams: [],
    aggressiveCalculatedInsights: [],
    dataSpaces: [],
    usageEventMapped: false,
    orgTelemetryAvailable: false,
    notes: []
  };

  if (walkState.errors.length > 0) {
    for (const errMsg of walkState.errors) {
      inventory.notes.push(`Directory read warning: ${errMsg}`);
    }
  }

  // Filter Salesforce metadata & Apex files and validate readability / XML structure
  const parsedFiles = [];
  const protectedTargetsByName = new Set();

  for (const file of allFiles) {
    const lower = file.toLowerCase();
    if (!SF_METADATA_FILE_REGEX.test(lower)) continue;
    inventory.sfMetadataFilesDiscovered += 1;
    const relPath = rel(file);
    const readRes = readSafeUtf8Detailed(file);
    if (!readRes.ok) {
      if (readRes.accessDenied) inventory.accessDenied = true;
      inventory.unreadableFiles.push(relPath);
      inventory.notes.push(`Unreadable file skipped (${relPath}): ${readRes.error}`);
      continue;
    }

    const content = readRes.content;
    if (lower.endsWith('.xml')) {
      if (!validateXmlStructure(content)) {
        inventory.malformedXmlFiles.push(relPath);
        inventory.notes.push(`Malformed XML skipped (not counted as valid metadata): ${relPath}`);
        continue;
      }
    }

    inventory.parseableSfFiles += 1;
    const executable = stripCommentsForGuardrailCheck(content, file);
    parsedFiles.push({ file, lower, relPath, content, executable });

    // Record concrete guardrail definitions/invocations (without assuming global org protection!)
    if (/\.(cls|trigger|flow-meta\.xml)$/i.test(file) && hasExecutableGuardrailCall(executable, file)) {
      inventory.hasGuardrailWrapper = true;
      inventory.guardrailArtifacts.push(relPath);
      const baseNoExt = path
        .basename(file)
        .replace(/\.(cls|trigger|flow-meta\.xml)$/i, '')
        .toLowerCase();
      protectedTargetsByName.add(baseNoExt);
    }
    if (isCoreFrameworkFile(file) && /\.(cls|flow-meta\.xml)$/i.test(file)) {
      const baseLower = path.basename(file).toLowerCase();
      if (baseLower === 'finopsguardrailservice.cls' || baseLower === 'finopsguardrailfacade.cls' || baseLower === 'meterward_budget_check_subflow.flow-meta.xml') {
        inventory.hasGuardrailWrapper = true;
        if (!inventory.guardrailArtifacts.includes(relPath)) {
          inventory.guardrailArtifacts.push(relPath);
        }
        protectedTargetsByName.add(baseLower.replace(/\.(cls|flow-meta\.xml)$/i, ''));
      }
    }
  }

  // Pass 2: Per-resource inspection (ZERO global class-name inference!)
  for (const entry of parsedFiles) {
    const { file, lower, relPath, content, executable } = entry;

    // Classify MeterWard Core Framework & Apex Tests distinctly first
    if (isCoreFrameworkFile(file)) {
      inventory.resourceCoverage.exemptFramework += 1;
      inventory.resources.push({
        name: path.basename(file),
        kind: lower.endsWith('.flow-meta.xml') ? 'Flow (Framework)' : lower.endsWith('.trigger') ? 'ApexTrigger (Framework)' : 'ApexClass (Framework)',
        file: relPath,
        coverageStatus: 'EXEMPT_FRAMEWORK',
        highFrequencyPattern: false,
        evidence: 'Core MeterWard FinOps framework artifact (not customer workload).'
      });
      continue;
    }

    if (isTestApexClass(content, file)) {
      inventory.resourceCoverage.testClasses += 1;
      inventory.resources.push({
        name: path.basename(file, '.cls'),
        kind: 'ApexClass (Test)',
        file: relPath,
        coverageStatus: 'TEST_CLASS',
        highFrequencyPattern: false,
        evidence: '@IsTest class (not production runtime entrypoint; NOT labeled PROTECTED).'
      });
      continue;
    }

    // (a) Active BotVersion / GenAiPlannerBundle / GenAiFunction
    if (
      lower.endsWith('.botversion-meta.xml') ||
      lower.endsWith('.bot-meta.xml') ||
      (lower.includes('genaiplanner') && lower.endsWith('.xml')) ||
      lower.endsWith('.genaifunction-meta.xml') ||
      lower.endsWith('.genaiplugin-meta.xml')
    ) {
      inventory.customerWorkloadFiles += 1;
      const isInactive = /<status>\s*(Inactive|InActive|Obsolete)\s*<\/status>/i.test(content);
      const nameMatch = content.match(
        /<(?:masterLabel|developerName|fullName)>([^<]+)<\/(?:masterLabel|developerName|fullName)>/i
      );
      const label = nameMatch ? nameMatch[1].trim() : path.basename(file);

      // MW-15 Per-resource guardrail check: distinguish PROTECTED (all detected actions guarded)
      // from PARTIAL_COVERAGE (guardrail exists alongside unchecked sibling actions like DoUncheckedWork)
      // and UNPROTECTED (zero guardrail references).
      const directGuard = hasExecutableGuardrailCall(executable, file);
      const refMatches = [
        ...executable.matchAll(
          /<(?:invocationTarget|actionName|flowName|botInvocation|targetReference)>([^<]+)<\/(?:invocationTarget|actionName|flowName|botInvocation|targetReference)>/gi
        )
      ];
      const guardedTargets = new Set();
      const uncheckedTargets = new Set();
      for (const m of refMatches) {
        const rawTarget = m[1].trim();
        if (!rawTarget) continue;
        const targetLower = rawTarget.toLowerCase();
        const isGuardTarget =
          protectedTargetsByName.has(targetLower) ||
          /finopsguardrailservice|finopsguardrailfacade|meterward_budget_check_subflow/i.test(rawTarget);
        if (isGuardTarget) {
          guardedTargets.add(rawTarget);
        } else {
          uncheckedTargets.add(rawTarget);
        }
      }

      const hasAnyGuard = directGuard || guardedTargets.size > 0;
      const hasUncheckedActions = uncheckedTargets.size > 0;
      let coverageStatus = 'UNPROTECTED';
      let guardEvidence = 'No guardrail call detected in this resource or its bound targets.';
      if (hasAnyGuard && !hasUncheckedActions) {
        coverageStatus = 'PROTECTED';
        guardEvidence =
          guardedTargets.size > 0
            ? `All detected bound target(s) (${[...guardedTargets].join(', ')}) verified as guarded.`
            : 'Direct guardrail reference found with zero unchecked sibling action targets.';
      } else if (hasAnyGuard && hasUncheckedActions) {
        coverageStatus = 'PARTIAL_COVERAGE';
        guardEvidence =
          `Guardrail reference present, but ${uncheckedTargets.size} unchecked action target(s) remain unverified on static scan (${[...uncheckedTargets].join(', ')}). Cannot classify as PROTECTED until all relevant paths are verified.`;
      }
      const isFullyGuarded = coverageStatus === 'PROTECTED';

      if (lower.endsWith('.genaifunction-meta.xml')) {
        inventory.genAiFunctions.push({
          name: label,
          file: relPath,
          guarded: isFullyGuarded,
          coverageStatus,
          uncheckedActions: [...uncheckedTargets],
          evidence: guardEvidence
        });
        if (coverageStatus === 'PROTECTED') inventory.resourceCoverage.protected += 1;
        else if (coverageStatus === 'PARTIAL_COVERAGE') inventory.resourceCoverage.partial += 1;
        else inventory.resourceCoverage.unprotected += 1;
        inventory.resources.push({
          name: label,
          kind: 'GenAiFunction',
          file: relPath,
          coverageStatus,
          highFrequencyPattern: false,
          evidence: guardEvidence
        });
      } else if (!isInactive) {
        const botRec = {
          name: label,
          file: relPath,
          guarded: isFullyGuarded,
          coverageStatus,
          uncheckedActions: [...uncheckedTargets],
          evidence: guardEvidence
        };
        inventory.activeBots.push(botRec);
        if (coverageStatus === 'PROTECTED') {
          inventory.protectedBots.push(botRec);
          inventory.resourceCoverage.protected += 1;
        } else if (coverageStatus === 'PARTIAL_COVERAGE') {
          inventory.partialBots.push(botRec);
          inventory.resourceCoverage.partial += 1;
        } else {
          inventory.unwrappedBots.push(botRec);
          inventory.resourceCoverage.unprotected += 1;
        }
        inventory.resources.push({
          name: label,
          kind: lower.includes('genaiplanner') ? 'GenAiPlanner' : 'BotVersion',
          file: relPath,
          coverageStatus,
          highFrequencyPattern: false,
          evidence: guardEvidence
        });
      }
      continue;
    }

    // (b1) Flows exposed to Unfiltered DML-to-AI Fan-Out / Loops
    if (lower.endsWith('.flow-meta.xml')) {
      inventory.customerWorkloadFiles += 1;
      const isActive = !/<status>\s*(Draft|Obsolete|InvalidDraft)\s*<\/status>/i.test(content);
      const isRecordTriggered = /<triggerType>\s*(RecordAfterSave|RecordBeforeSave|RecordBeforeDelete)\s*<\/triggerType>/i.test(content);
      const hasEntryFilters = /<filters>[\s\S]*?<\/filters>|ISCHANGED\s*\(|<filterFormula>/i.test(executable);
      const hasLoops = /<loops>/i.test(content);
      const hasActionCalls = /<actionCalls>/i.test(content);
      const hasDml = /<(recordCreates|recordUpdates|recordDeletes)>/i.test(content);
      const callsGenAi = /(generatePromptResponse|EinsteinPrompt|EinsteinLLM|GenAi|Agentforce|invokeAgent|DataCloud)/i.test(executable);
      const hasGuard = hasExecutableGuardrailCall(executable, file);
      const flowName = path.basename(file, '.flow-meta.xml');

      if (/(TenantConsumptionAlert|DigitalWallet|ConsumptionThreshold|TenantBillingUsageEvent|computeConsumption)/i.test(content + ' ' + relPath)) {
        inventory.digitalWalletFlows.push({ name: flowName, file: relPath, active: isActive });
      }

      const reasons = [];
      if (isActive && !hasGuard) {
        if (isRecordTriggered && (callsGenAi || hasActionCalls)) {
          reasons.push(
            hasEntryFilters
              ? 'Record-triggered Flow invokes Action/GenAI without per-resource budget guardrail'
              : 'Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard): Record-triggered Flow invokes Action/GenAI on edits without entry criteria or budget guardrail'
          );
        }
        if (hasLoops && (hasActionCalls || hasDml || callsGenAi)) {
          reasons.push('Flow <loops> contains Action Call or DML (unbounded fan-out multiplication risk)');
        }
        if (callsGenAi && !isRecordTriggered && !hasLoops) {
          reasons.push('Invokes Prompt Builder / GenAI action without FinOps guardrail subflow');
        }
      }

      const isCreditBearingFlow = callsGenAi || (isRecordTriggered && hasActionCalls) || (hasLoops && hasActionCalls);
      const coverageStatus = hasGuard ? 'PROTECTED' : isCreditBearingFlow ? 'UNPROTECTED' : 'UNVERIFIED';
      if (coverageStatus === 'PROTECTED') inventory.resourceCoverage.protected += 1;
      else if (coverageStatus === 'UNPROTECTED') inventory.resourceCoverage.unprotected += 1;
      else inventory.resourceCoverage.unverified += 1;

      inventory.resources.push({
        name: flowName,
        kind: 'Flow',
        file: relPath,
        coverageStatus,
        highFrequencyPattern: reasons.length > 0,
        evidence: hasGuard ? 'Guardrail action/subflow detected in Flow.' : reasons[0] || 'Flow scanned; no AI fan-out pattern detected.'
      });

      const callsPrompt = /(generatePromptResponse|EinsteinPrompt|EinsteinLLM|promptTemplate)/i.test(executable);
      if (reasons.length > 0) {
        inventory.trap10xFlows.push({
          name: flowName,
          file: relPath,
          coverageStatus: 'UNPROTECTED',
          usesPromptAction: callsPrompt,
          reasons
        });
      }
      continue;
    }

    // (b2) Apex Triggers exposed to DML-to-AI fan-out / recursive cascades
    if (lower.endsWith('.trigger')) {
      inventory.customerWorkloadFiles += 1;
      const hasRecursionGuard = /(Set<Id>|alreadyProcessed|isExecuting|TriggerHandler|hasRun|bypassTrigger|recursionGuard)/i.test(executable);
      const callsAsyncOrAi = /(System\.enqueueJob|@future|Database\.executeBatch|EventBus\.publish|EinsteinLLM|generatePromptResponse|Invocable\.Action)/i.test(executable);
      const hasAfterWrite = /after\s+(insert|update)/i.test(executable);
      const hasGuard = hasExecutableGuardrailCall(executable, file);
      const trigName = path.basename(file, '.trigger');

      const reasons = [];
      if (!hasGuard && (callsAsyncOrAi || (hasAfterWrite && !hasRecursionGuard))) {
        if (callsAsyncOrAi) {
          reasons.push('Unfiltered DML-to-AI Fan-Out Risk: Dispatches async/GenAI workload directly from Apex Trigger without credit guardrail');
        }
        if (hasAfterWrite && !hasRecursionGuard) {
          reasons.push('After-insert/update trigger lacks static recursion guard (DML fan-out cascade risk)');
        }
      }

      const coverageStatus = hasGuard ? 'PROTECTED' : reasons.length > 0 ? 'UNPROTECTED' : 'UNVERIFIED';
      if (coverageStatus === 'PROTECTED') inventory.resourceCoverage.protected += 1;
      else if (coverageStatus === 'UNPROTECTED') inventory.resourceCoverage.unprotected += 1;
      else inventory.resourceCoverage.unverified += 1;

      inventory.resources.push({
        name: trigName,
        kind: 'ApexTrigger',
        file: relPath,
        coverageStatus,
        highFrequencyPattern: reasons.length > 0,
        evidence: hasGuard ? 'Guardrail check invoked in Trigger.' : reasons[0] || 'Trigger scanned.'
      });

      const callsPrompt = detectApexPromptAction(executable);
      if (reasons.length > 0) {
        inventory.trap10xTriggers.push({
          name: trigName,
          file: relPath,
          coverageStatus: 'UNPROTECTED',
          usesPromptAction: callsPrompt,
          reasons
        });
      }
      continue;
    }

    // (b3) Customer Apex Classes calling GenAI / Prompt / Invocable Actions
    if (lower.endsWith('.cls')) {
      const strippedZeroCredit = executable.replace(
        /createStandardAction\s*\(\s*['"]computeConsumption['"]\s*\)/gi,
        ''
      );
      const callsGenAi =
        /(ConnectApi\.EinsteinLLM|generatePromptResponse|generateMessagesForPromptTemplate|ConnectApi\.Bots|AiAgentRuntime|Invocable\.Action\.createStandardAction|Invocable\.Action\.createCustomAction)/i.test(
          strippedZeroCredit
        );
      const isInvocable = /@InvocableMethod/i.test(executable);
      const isQueueableOrBatch = /implements\s+[^{]*\b(Queueable|Database\.Batchable)\b/i.test(executable);
      const hasGuard = hasExecutableGuardrailCall(executable, file);
      const clsName = path.basename(file, '.cls');

      const isAiRelevant = callsGenAi || isInvocable || (isQueueableOrBatch && callsGenAi);
      if (isAiRelevant) {
        inventory.customerWorkloadFiles += 1;
      }

      const reasons = [];
      if (!hasGuard && (callsGenAi || (isInvocable && /\b(insert|update|upsert|delete)\s+[a-zA-Z_]|Database\./i.test(executable)))) {
        if (callsGenAi) reasons.push('Calls EinsteinLLM / GenAI APIs without per-resource pre-flight budget guardrail');
        if (isInvocable) reasons.push('Unfiltered DML-to-AI Fan-Out Risk: @InvocableMethod performs DML/callout reachable by Agentforce');
        if (isQueueableOrBatch && callsGenAi) reasons.push('Async Queueable/Batch executes GenAI without circuit-breaker check (runaway loop risk)');
      }

      if (isAiRelevant) {
        const coverageStatus = hasGuard ? 'PROTECTED' : 'UNPROTECTED';
        if (hasGuard) inventory.resourceCoverage.protected += 1;
        else inventory.resourceCoverage.unprotected += 1;

        inventory.resources.push({
          name: clsName,
          kind: 'ApexClass',
          file: relPath,
          coverageStatus,
          highFrequencyPattern: reasons.length > 0,
          evidence: hasGuard ? 'Guardrail check invoked inside Apex class.' : reasons[0] || 'No guardrail check detected.'
        });
      }

      const callsPrompt = detectApexPromptAction(strippedZeroCredit);
      if (reasons.length > 0) {
        inventory.trap10xApex.push({
          name: clsName,
          file: relPath,
          coverageStatus: 'UNPROTECTED',
          usesPromptAction: callsPrompt,
          reasons
        });
      }
      continue;
    }

    // (b4) Prompt Templates
    if (lower.endsWith('.prompttemplate-meta.xml')) {
      inventory.customerWorkloadFiles += 1;
      const hasGuard = hasExecutableGuardrailCall(executable, file);
      const name = path.basename(file, '.promptTemplate-meta.xml');
      const coverageStatus = hasGuard ? 'PROTECTED' : 'UNPROTECTED';
      if (hasGuard) inventory.resourceCoverage.protected += 1;
      else inventory.resourceCoverage.unprotected += 1;
      inventory.resources.push({
        name,
        kind: 'PromptTemplate',
        file: relPath,
        coverageStatus,
        highFrequencyPattern: /\{\!\$(Flow|Apex):/i.test(executable),
        evidence: hasGuard ? 'Guardrail reference detected in PromptTemplate.' : 'PromptTemplate lacks direct guardrail wrapper.'
      });
      continue;
    }

    // (c) TenantConsumptionAlert metadata
    if (lower.includes('tenantconsumptionalert') || /<TenantConsumptionAlert/i.test(content)) {
      inventory.consumptionAlerts.push({ name: path.basename(file), file: relPath });
      continue;
    }

    // (d) Data 360 Data Streams & Calculated Insights (MW-16 / MW-17 unified schedule & mode normalizers)
    if (lower.includes('datastream') && lower.endsWith('.xml')) {
      inventory.customerWorkloadFiles += 1;
      const freqMatch = executable.match(/<(?:refreshFrequency|scheduleFrequency|frequency)>([^<]+)<\/(?:refreshFrequency|scheduleFrequency|frequency)>/i);
      const modeMatch = executable.match(/<(?:refreshMode|ingestMode)>([^<]+)<\/(?:refreshMode|ingestMode)>/i);
      const freq = freqMatch ? freqMatch[1].trim() : 'UNKNOWN';
      const mode = modeMatch ? modeMatch[1].trim() : 'UNKNOWN';
      const normalizedSchedule = normalizeDataStreamFrequency(freq);
      const modeClassification = classifyDataStreamRefreshMode(mode);
      const isAggressiveFreq = AGGRESSIVE_DATASTREAM_FREQUENCIES.has(normalizedSchedule);
      const isUnknownFreq = normalizedSchedule === 'UNKNOWN';
      const isUnknownMode = modeClassification === 'UNKNOWN';
      const isManualNone = normalizedSchedule === 'NONE';
      const needsFin004Inspection =
        isAggressiveFreq || isUnknownFreq || isUnknownMode || isManualNone || modeClassification === 'FULL_REFRESH';
      const streamEntry = {
        name: path.basename(file).replace(/\.[^.]+-meta\.xml$/i, ''),
        file: relPath,
        schedule: freq,
        normalizedSchedule,
        mode,
        modeClassification
      };
      if (needsFin004Inspection) {
        inventory.aggressiveDataStreams.push(streamEntry);
      } else {
        inventory.routineIncrementalDataStreams.push(streamEntry);
      }
      continue;
    }

    if ((lower.includes('calcinsight') || lower.includes('calculatedinsight')) && lower.endsWith('.xml')) {
      inventory.customerWorkloadFiles += 1;
      const freqMatch = content.match(/<(?:schedule|refreshFrequency|interval)>([^<]+)<\/(?:schedule|refreshFrequency|interval)>/i);
      const freq = freqMatch ? freqMatch[1].trim() : 'HOURLY (default)';
      if (/(15|30|MINUTE|HOUR|ONE_HOUR|SIX_HOURS|REALTIME)/i.test(freq)) {
        inventory.aggressiveCalculatedInsights.push({
          name: path.basename(file).replace(/\.[^.]+-meta\.xml$/i, ''),
          file: relPath,
          schedule: freq
        });
      }
      continue;
    }

    // (e) Data Space XML mapping of TenantEnrichedUsageEvent__dll (XML ONLY — never Apex strings!)
    if (lower.includes('dataspace') && lower.endsWith('.xml')) {
      inventory.dataSpaces.push(relPath);
      if (/TenantEnrichedUsageEvent__dll/i.test(content)) {
        inventory.usageEventMapped = true;
      }
    }
  }

  return inventory;
}

function buildAccessDeniedInventory(targetLabel, errorMsg) {
  return {
    sourceType: 'SFDX Local Metadata Scan',
    scanMode: 'LOCAL_REPO',
    targetLabel,
    isSandbox: false,
    filesScanned: 0,
    sfMetadataFilesDiscovered: 0,
    parseableSfFiles: 0,
    customerWorkloadFiles: 0,
    malformedXmlFiles: [],
    unreadableFiles: [targetLabel],
    accessDenied: true,
    activeBots: [],
    protectedBots: [],
    partialBots: [],
    unwrappedBots: [],
    unverifiedBots: [],
    genAiFunctions: [],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    resources: [],
    resourceCoverage: { protected: 0, partial: 0, unprotected: 0, unverified: 0, exemptFramework: 0, testClasses: 0 },
    trap10xFlows: [],
    trap10xTriggers: [],
    trap10xApex: [],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [],
    routineIncrementalDataStreams: [],
    aggressiveCalculatedInsights: [],
    dataSpaces: [],
    usageEventMapped: false,
    orgTelemetryAvailable: false,
    notes: [`Access denied reading target directory: ${errorMsg}`]
  };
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
    scanMode: 'LIVE_ORG',
    targetLabel: targetOrg,
    isSandbox: false,
    orgName: targetOrg,
    filesScanned: 0,
    sfMetadataFilesDiscovered: 0,
    parseableSfFiles: 0,
    customerWorkloadFiles: 0,
    malformedXmlFiles: [],
    unreadableFiles: [],
    accessDenied: false,
    successfulQueries: 0,
    failedQueries: 0,
    queryStatus: {
      alertsChecked: false,
      dataSpaceChecked: false
    },
    activeBots: [],
    protectedBots: [],
    partialBots: [],
    unwrappedBots: [],
    unverifiedBots: [],
    genAiFunctions: [],
    hasGuardrailWrapper: false,
    guardrailArtifacts: [],
    resources: [],
    resourceCoverage: { protected: 0, partial: 0, unprotected: 0, unverified: 0, exemptFramework: 0, testClasses: 0 },
    trap10xFlows: [],
    trap10xTriggers: [],
    trap10xApex: [],
    consumptionAlerts: [],
    digitalWalletFlows: [],
    aggressiveDataStreams: [],
    routineIncrementalDataStreams: [],
    aggressiveCalculatedInsights: [],
    dataSpaces: [],
    usageEventMapped: false,
    orgTelemetryAvailable: false,
    notes: []
  };

  function trackQuery(res) {
    if (res.ok) inventory.successfulQueries += 1;
    else inventory.failedQueries += 1;
    return res;
  }

  // 0. Org context (IsSandbox check)
  const orgRes = trackQuery(
    runSfReadOnlyQuery(targetOrg, 'SELECT Id, Name, OrganizationType, IsSandbox FROM Organization LIMIT 1')
  );
  if (orgRes.ok && orgRes.records.length > 0) {
    inventory.orgName = orgRes.records[0].Name || targetOrg;
    inventory.isSandbox = Boolean(orgRes.records[0].IsSandbox);
    inventory.orgTelemetryAvailable = true;
  } else {
    inventory.notes.push(`Organization query note: ${orgRes.error}`);
  }

  // 1. Detect candidate guardrail classes (informational ONLY — NEVER used to mark bots/flows protected!)
  const guardRes = trackQuery(
    runSfReadOnlyQuery(
      targetOrg,
      "SELECT Name FROM ApexClass WHERE Name IN ('FinOpsGuardrailService','FinOpsGuardrailFacade') LIMIT 10"
    )
  );
  if (guardRes.ok && guardRes.records.length > 0) {
    inventory.hasGuardrailWrapper = true;
    inventory.guardrailArtifacts = guardRes.records.map((r) => `${r.Name}.cls`);
    inventory.notes.push(
      `Candidate guardrail class(es) detected (${inventory.guardrailArtifacts.join(', ')}), but per-resource invocation MUST be verified per Bot/Flow/Trigger (class presence does NOT imply org-wide protection).`
    );
  }

  // (a) Active BotVersions & GenAiPlanner — SOQL list query cannot prove bound action guardrail invocation -> UNVERIFIED
  const botRes = trackQuery(
    runSfReadOnlyQuery(
      targetOrg,
      "SELECT Id, BotDefinition.DeveloperName, BotDefinition.MasterLabel, Status, VersionNumber FROM BotVersion WHERE Status = 'Active' LIMIT 200"
    )
  );
  if (botRes.ok) {
    for (const r of botRes.records) {
      const label = r.BotDefinition?.MasterLabel || r.BotDefinition?.DeveloperName || r.Id;
      const rec = {
        name: `${label} (v${r.VersionNumber ?? 1})`,
        file: `BotVersion:${r.Id}`,
        guarded: false,
        coverageStatus: 'UNVERIFIED',
        evidence: 'Live org SOQL lists active BotVersion; inspect bound actions via --project-dir or Tooling metadata to verify per-agent guardrail coverage.'
      };
      inventory.activeBots.push(rec);
      inventory.unverifiedBots.push(rec);
      inventory.resourceCoverage.unverified += 1;
      inventory.customerWorkloadFiles += 1;
      inventory.resources.push({
        name: rec.name,
        kind: 'BotVersion',
        file: rec.file,
        coverageStatus: 'UNVERIFIED',
        highFrequencyPattern: false,
        evidence: rec.evidence
      });
    }
  } else {
    inventory.notes.push(`BotVersion query skipped/unavailable: ${botRes.error}`);
  }

  const plannerRes = trackQuery(
    runSfReadOnlyQuery(targetOrg, 'SELECT Id, DeveloperName, MasterLabel FROM GenAiPlannerDefinition LIMIT 100', true)
  );
  if (plannerRes.ok) {
    for (const r of plannerRes.records) {
      const rec = {
        name: `${r.MasterLabel || r.DeveloperName} (GenAiPlanner)`,
        file: `GenAiPlanner:${r.DeveloperName || r.Id}`,
        guarded: false,
        coverageStatus: 'UNVERIFIED',
        evidence: 'Live org Tooling listing only; combine with --project-dir to verify per-planner action guardrail coverage.'
      };
      inventory.activeBots.push(rec);
      inventory.unverifiedBots.push(rec);
      inventory.resourceCoverage.unverified += 1;
      inventory.customerWorkloadFiles += 1;
      inventory.resources.push({
        name: rec.name,
        kind: 'GenAiPlanner',
        file: rec.file,
        coverageStatus: 'UNVERIFIED',
        highFrequencyPattern: false,
        evidence: rec.evidence
      });
    }
  }

  // (b) Flows & Apex Triggers — inspect ApexTrigger Body per resource; mark Flows UNVERIFIED when Flow XML body isn't queried
  const flowRes = trackQuery(
    runSfReadOnlyQuery(
      targetOrg,
      "SELECT ApiName, Label, ProcessType, TriggerType, IsActive FROM FlowDefinitionView WHERE IsActive = true AND ProcessType IN ('AutoLaunchedFlow','Flow','InvocableProcess','Workflow') LIMIT 200"
    )
  );
  if (flowRes.ok) {
    inventory.queryStatus.alertsChecked = true;
    for (const r of flowRes.records) {
      const api = r.ApiName || r.Label || 'UnnamedFlow';
      if (api.toLowerCase() === 'meterward_budget_check_subflow') continue;
      inventory.customerWorkloadFiles += 1;
      if (/(Consumption|DigitalWallet|BillingUsage|CreditAlert)/i.test(api + ' ' + (r.Label || ''))) {
        inventory.digitalWalletFlows.push({ name: api, file: `Flow:${api}`, active: true });
      }
      if (r.TriggerType === 'RecordAfterSave' || /(Agent|Prompt|GenAi|Einstein|Bot|Copilot)/i.test(api)) {
        inventory.resourceCoverage.unverified += 1;
        inventory.resources.push({
          name: api,
          kind: 'Flow',
          file: `Flow:${api}`,
          coverageStatus: 'UNVERIFIED',
          highFrequencyPattern: true,
          evidence: 'Active Flow metadata body not fetched by FlowDefinitionView; verify entry filters & guardrail invocation in local source (--project-dir).'
        });
        inventory.trap10xFlows.push({
          name: api,
          file: `Flow:${api}`,
          coverageStatus: 'UNVERIFIED',
          reasons: [
            r.TriggerType === 'RecordAfterSave'
              ? 'Unverified RecordAfterSave Flow surface (high-frequency fan-out candidate; inspect XML entry filters & guardrail coverage)'
              : 'Unverified Autolaunched/Agentic Flow (inspect XML for per-flow FinOps guardrail invocation)'
          ]
        });
      }
    }
  }

  // Per-resource ApexTrigger inspection via Body (no org-wide class-name inference!)
  const trigRes = trackQuery(
    runSfReadOnlyQuery(
      targetOrg,
      "SELECT Name, TableEnumOrId, Status, Body FROM ApexTrigger WHERE Status = 'Active' LIMIT 200"
    )
  );
  if (trigRes.ok) {
    for (const r of trigRes.records) {
      const trigName = r.Name || 'UnnamedTrigger';
      if (CORE_FRAMEWORK_FILES.has(`${trigName.toLowerCase()}.trigger`)) {
        inventory.resourceCoverage.exemptFramework += 1;
        continue;
      }
      if (!/(Case|Lead|Contact|Account|Opportunity|Order|MessagingSession|Task)/i.test(r.TableEnumOrId || '')) {
        continue;
      }
      inventory.customerWorkloadFiles += 1;
      const body = String(r.Body || '');
      const isHidden = !body || body.trim() === '(hidden)';
      if (isHidden) {
        inventory.resourceCoverage.unverified += 1;
        inventory.resources.push({
          name: trigName,
          kind: 'ApexTrigger',
          file: `ApexTrigger:${trigName} (${r.TableEnumOrId})`,
          coverageStatus: 'UNVERIFIED',
          highFrequencyPattern: true,
          evidence: 'Trigger body is hidden (managed package); cannot verify guardrail coverage statically.'
        });
        continue;
      }
      const executable = stripCommentsForGuardrailCheck(body, `${trigName}.trigger`);
      const hasGuard = hasExecutableGuardrailCall(executable, `${trigName}.trigger`);
      const callsAsyncOrAi = /(System\.enqueueJob|@future|Database\.executeBatch|EventBus\.publish|EinsteinLLM|generatePromptResponse|Invocable\.Action)/i.test(executable);
      const coverageStatus = hasGuard ? 'PROTECTED' : callsAsyncOrAi ? 'UNPROTECTED' : 'UNVERIFIED';
      if (coverageStatus === 'PROTECTED') inventory.resourceCoverage.protected += 1;
      else if (coverageStatus === 'UNPROTECTED') inventory.resourceCoverage.unprotected += 1;
      else inventory.resourceCoverage.unverified += 1;

      inventory.resources.push({
        name: trigName,
        kind: 'ApexTrigger',
        file: `ApexTrigger:${trigName} (${r.TableEnumOrId})`,
        coverageStatus,
        highFrequencyPattern: callsAsyncOrAi,
        evidence: hasGuard
          ? 'Per-trigger body invokes FinOps guardrail.'
          : callsAsyncOrAi
            ? `Active trigger on ${r.TableEnumOrId} dispatches async/AI workload without guardrail check.`
            : `Active trigger on ${r.TableEnumOrId}; verify downstream handlers.`
      });

      if (!hasGuard && callsAsyncOrAi) {
        inventory.trap10xTriggers.push({
          name: trigName,
          file: `ApexTrigger:${trigName} (${r.TableEnumOrId})`,
          coverageStatus: 'UNPROTECTED',
          usesPromptAction: detectApexPromptAction(executable),
          reasons: [`Unfiltered DML-to-AI Fan-Out Risk: Active trigger on ${r.TableEnumOrId} dispatches async/AI workload without per-trigger guardrail`]
        });
      }
    }
  }

  // (c) TenantConsumptionAlert / Digital Wallet alerts
  const alertRes = trackQuery(runSfReadOnlyQuery(targetOrg, 'SELECT Id, Name FROM TenantConsumptionAlert LIMIT 50'));
  if (alertRes.ok) {
    inventory.queryStatus.alertsChecked = true;
    for (const r of alertRes.records) {
      inventory.consumptionAlerts.push({ name: r.Name || r.Id, file: `TenantConsumptionAlert:${r.Id}` });
    }
  } else {
    inventory.notes.push(`TenantConsumptionAlert check note: ${alertRes.error}`);
  }

  // (d) Data Streams & Calculated Insights (Data 360)
  const dsRes = trackQuery(
    runSfReadOnlyQuery(targetOrg, 'SELECT Id, Name, RefreshFrequency, RefreshMode, Status FROM DataStream LIMIT 100')
  );
  if (dsRes.ok) {
    for (const r of dsRes.records) {
      inventory.customerWorkloadFiles += 1;
      const freq = String(r.RefreshFrequency || 'UNKNOWN').trim() || 'UNKNOWN';
      const mode = String(r.RefreshMode || 'UNKNOWN').trim() || 'UNKNOWN';
      const normalizedSchedule = normalizeDataStreamFrequency(freq);
      const modeClassification = classifyDataStreamRefreshMode(mode);
      const isAggressiveFreq = AGGRESSIVE_DATASTREAM_FREQUENCIES.has(normalizedSchedule);
      const isUnknownFreq = normalizedSchedule === 'UNKNOWN';
      const isUnknownMode = modeClassification === 'UNKNOWN';
      const isManualNone = normalizedSchedule === 'NONE';
      const streamEntry = {
        name: r.Name || r.Id,
        file: `DataStream:${r.Id}`,
        schedule: freq,
        normalizedSchedule,
        mode,
        modeClassification
      };
      if (isAggressiveFreq || isUnknownFreq || isUnknownMode || isManualNone || modeClassification === 'FULL_REFRESH') {
        inventory.aggressiveDataStreams.push(streamEntry);
      } else {
        inventory.routineIncrementalDataStreams.push(streamEntry);
      }
    }
  } else {
    inventory.notes.push(`DataStream query note (Data 360 may be unprovisioned or requires Data Cloud Admin perm): ${dsRes.error}`);
  }

  const cxiRes = trackQuery(
    runSfReadOnlyQuery(targetOrg, 'SELECT Id, DeveloperName, MasterLabel FROM MktCalculatedInsight LIMIT 100')
  );
  if (cxiRes.ok) {
    for (const r of cxiRes.records) {
      inventory.customerWorkloadFiles += 1;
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
  const dsmRes = trackQuery(
    runSfReadOnlyQuery(targetOrg, "SELECT Id, Name, DataSpaceId FROM DataSpaceMember WHERE Name LIKE '%TenantEnrichedUsageEvent%' LIMIT 20")
  );
  if (dsmRes.ok) {
    inventory.queryStatus.dataSpaceChecked = true;
    if (dsmRes.records.length > 0) {
      inventory.usageEventMapped = true;
      inventory.dataSpaces = dsmRes.records.map((r) => r.DataSpaceId || r.Name);
    }
  } else {
    inventory.notes.push(`DataSpaceMember query note (cannot confirm mapping without permission): ${dsmRes.error}`);
  }

  if (inventory.successfulQueries === 0) {
    inventory.accessDenied = true;
  } else {
    inventory.parseableSfFiles = inventory.successfulQueries;
  }

  return inventory;
}

function mergeInventories(liveInv, localInv) {
  if (!liveInv) return localInv;
  if (!localInv) return liveInv;
  return {
    ...liveInv,
    sourceType: 'Hybrid Scan (Live Org Read-Only + Local SFDX Metadata)',
    scanMode: 'HYBRID',
    targetLabel: `${liveInv.orgName} + ${localInv.targetLabel}`,
    filesScanned: localInv.filesScanned,
    sfMetadataFilesDiscovered: localInv.sfMetadataFilesDiscovered,
    parseableSfFiles: localInv.parseableSfFiles + (liveInv.successfulQueries || 0),
    customerWorkloadFiles: liveInv.customerWorkloadFiles + localInv.customerWorkloadFiles,
    malformedXmlFiles: localInv.malformedXmlFiles,
    unreadableFiles: localInv.unreadableFiles,
    accessDenied: liveInv.accessDenied && localInv.accessDenied,
    activeBots: [...liveInv.activeBots, ...localInv.activeBots],
    protectedBots: [...liveInv.protectedBots, ...localInv.protectedBots],
    unwrappedBots: [...liveInv.unwrappedBots, ...localInv.unwrappedBots],
    unverifiedBots: [...liveInv.unverifiedBots, ...localInv.unverifiedBots],
    genAiFunctions: [...liveInv.genAiFunctions, ...localInv.genAiFunctions],
    hasGuardrailWrapper: liveInv.hasGuardrailWrapper || localInv.hasGuardrailWrapper,
    guardrailArtifacts: [...new Set([...liveInv.guardrailArtifacts, ...localInv.guardrailArtifacts])],
    resources: [...liveInv.resources, ...localInv.resources],
    resourceCoverage: {
      protected: liveInv.resourceCoverage.protected + localInv.resourceCoverage.protected,
      unprotected: liveInv.resourceCoverage.unprotected + localInv.resourceCoverage.unprotected,
      unverified: liveInv.resourceCoverage.unverified + localInv.resourceCoverage.unverified,
      exemptFramework: liveInv.resourceCoverage.exemptFramework + localInv.resourceCoverage.exemptFramework,
      testClasses: liveInv.resourceCoverage.testClasses + localInv.resourceCoverage.testClasses
    },
    trap10xFlows: [...liveInv.trap10xFlows, ...localInv.trap10xFlows],
    trap10xTriggers: [...liveInv.trap10xTriggers, ...localInv.trap10xTriggers],
    trap10xApex: [...liveInv.trap10xApex, ...localInv.trap10xApex],
    consumptionAlerts: [...liveInv.consumptionAlerts, ...localInv.consumptionAlerts],
    digitalWalletFlows: [...liveInv.digitalWalletFlows, ...localInv.digitalWalletFlows],
    aggressiveDataStreams: [...liveInv.aggressiveDataStreams, ...localInv.aggressiveDataStreams],
    routineIncrementalDataStreams: [
      ...(liveInv.routineIncrementalDataStreams || []),
      ...(localInv.routineIncrementalDataStreams || [])
    ],
    aggressiveCalculatedInsights: [...liveInv.aggressiveCalculatedInsights, ...localInv.aggressiveCalculatedInsights],
    dataSpaces: [...new Set([...liveInv.dataSpaces, ...localInv.dataSpaces])],
    usageEventMapped: liveInv.usageEventMapped || localInv.usageEventMapped,
    orgTelemetryAvailable: liveInv.orgTelemetryAvailable,
    notes: [...liveInv.notes, ...localInv.notes]
  };
}

// ============================================================================
// CANONICAL SYNTHETIC DEMO LOADER (--demo)
// ============================================================================

function loadSharedDemoSnapshot() {
  if (!fs.existsSync(SHARED_DEMO_SNAPSHOT_PATH)) {
    throw new Error(`Shared demo snapshot missing: ${SHARED_DEMO_SNAPSHOT_PATH}`);
  }
  const snapshot = JSON.parse(fs.readFileSync(SHARED_DEMO_SNAPSHOT_PATH, 'utf8'));
  const inv = {
    ...snapshot.inventory,
    trap10xFlows: snapshot.inventory.trapFlows || [],
    trap10xTriggers: snapshot.inventory.trapTriggers || [],
    trap10xApex: snapshot.inventory.trapApex || [],
    sfMetadataFilesDiscovered: snapshot.inventory.filesScanned || 1284,
    customerWorkloadFiles: 12
  };
  return {
    snapshot,
    inventory: inv,
    analysis: snapshot.analysis,
    rateCard: snapshot.rateCard
  };
}

// ============================================================================
// RISK SCORING & FINANCIAL EXPOSURE ENGINE (ZERO-EVIDENCE HONESTY GUARANTEED)
// ============================================================================

function buildInsufficientEvidenceAnalysis(inv, rateCard, statusCode, reasonDetail) {
  const notEval = (id, category, title) => ({
    id,
    severity: 'NOT_EVALUATED',
    status: 'NOT_EVALUATED',
    category,
    title,
    components: ['0 parseable Salesforce metadata files in scanned scope'],
    evidence: reasonDetail,
    estimateBasis: 'INSUFFICIENT_EVIDENCE',
    consumptionProven: false,
    estimatedMonthlyCredits: 0,
    estimatedMonthlyConsumptionValueUsd: null,
    estimatedMonthlyMarginalCashUsd: null,
    estimatedMonthlyLeakUsd: null,
    p95SpikeUsd: null,
    monthlyCredits: 0,
    monthlyConsumptionValueUsd: null,
    monthlyMarginalCashUsd: null,
    monthlyUsd: null,
    p95Usd: null,
    remediation:
      'Point --project-dir to a valid SFDX metadata directory containing parseable Flows/Apex/Bots/DataStreams, or run --target-org with read-only org access.'
  });

  const findings = [
    notEval('FIN-001', 'Active Agents Without Per-Resource Guardrail', 'NOT_EVALUATED — No parseable agent metadata found'),
    notEval('FIN-002', 'Unfiltered DML-to-AI Fan-Out Risk', 'NOT_EVALUATED — No parseable Flow/Trigger/Apex metadata found'),
    notEval('FIN-003', 'Digital Wallet Alert Coverage', 'NOT_EVALUATED — Insufficient evidence (0 parseable metadata files)'),
    notEval('FIN-004', 'Data 360 Idle & High-Frequency Schedules', 'NOT_EVALUATED — No parseable Data 360 metadata found'),
    notEval('FIN-005', 'Forensic Billing & Telemetry Gap', 'NOT_EVALUATED — Insufficient evidence (0 parseable metadata files)')
  ];

  return {
    status: statusCode,
    evidenceBasis: 'INSUFFICIENT_EVIDENCE',
    rateCardStatus: rateCard.rateCardStatus,
    estimateDisclaimer: 'NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found',
    bannerMessage: `NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found (${reasonDetail})`,
    riskScore: null,
    riskTier: 'INSUFFICIENT_EVIDENCE',
    riskColor: '#64748b',
    commitmentBasis: rateCard.commitmentBasis || 'UNSPECIFIED_ILLUSTRATIVE',
    marginalCashFactor: rateCard.marginalCashFactor ?? 1.0,
    estimatedMonthlyCredits: null,
    estimatedMonthlyConsumptionValueUsd: null,
    estimatedMonthlyMarginalCashUsd: null,
    estimatedMonthlyLeakUsd: null,
    estimatedAnnualizedConsumptionValueUsd: null,
    estimatedAnnualizedMarginalCashUsd: null,
    estimatedAnnualizedWasteUsd: null,
    runawayIncidentP95Usd: null,
    benchmarkPercentile: null,
    totalMonthlyCredits: null,
    totalMonthlyConsumptionValueUsd: null,
    totalMonthlyMarginalCashUsd: null,
    totalMonthlyUsd: null,
    totalAnnualConsumptionValueUsd: null,
    totalAnnualMarginalCashUsd: null,
    totalAnnualUsd: null,
    totalP95Usd: null,
    scoreBreakdown: [
      { label: 'Unwrapped Active Agents (Per-Resource)', points: null, max: 25 },
      { label: 'Unfiltered DML-to-AI Fan-Out Risk', points: null, max: 25 },
      { label: 'Digital Wallet Alert Coverage', points: null, max: 20 },
      { label: 'Data 360 Stream/CXI Efficiency', points: null, max: 15 },
      { label: 'Usage DLO Data Space Mapping', points: null, max: 10 },
      { label: 'Sandbox Shared-Pool Exposure', points: null, max: 5 }
    ],
    counts: {
      critical: 0,
      high: 0,
      medium: 0,
      info: 0,
      pass: 0,
      notEvaluated: findings.length
    },
    findings
  };
}

function analyzeInventory(inv, rateCard) {
  // MW-01 HARD GATE: Zero-evidence / Unreadable / Access-Denied states NEVER fabricate findings or USD!
  if (inv.parseableSfFiles === 0) {
    if (inv.accessDenied) {
      return buildInsufficientEvidenceAnalysis(
        inv,
        rateCard,
        'ACCESS_DENIED',
        'Access denied when attempting to read target metadata or execute read-only org queries.'
      );
    }
    if (inv.malformedXmlFiles && inv.malformedXmlFiles.length > 0) {
      return buildInsufficientEvidenceAnalysis(
        inv,
        rateCard,
        'UNREADABLE_METADATA',
        `All ${inv.malformedXmlFiles.length} discovered XML metadata file(s) failed structural XML parsing and could not be evaluated.`
      );
    }
    if (inv.unreadableFiles && inv.unreadableFiles.length > 0) {
      return buildInsufficientEvidenceAnalysis(
        inv,
        rateCard,
        'UNREADABLE_METADATA',
        `All ${inv.unreadableFiles.length} discovered metadata file(s) were unreadable.`
      );
    }
    return buildInsufficientEvidenceAnalysis(
      inv,
      rateCard,
      'NO_DATA',
      '0 parseable Salesforce metadata files found in target directory.'
    );
  }

  const estimateLabel =
    rateCard.rateCardStatus === 'CONTRACT_RATE_CARD_VERIFIED'
      ? 'CONTRACT_RATE_CARD_MODELED_ESTIMATE — Not Actual Org Spend'
      : 'ILLUSTRATIVE_LIST_PRICE_ESTIMATE — Not Actual Org Spend';

  const findings = [];
  const scoreBreakdown = [];
  const isLocalOnly = inv.scanMode === 'LOCAL_REPO' && !inv.orgTelemetryAvailable;
  const hasCustomerWorkloads = (inv.customerWorkloadFiles || 0) > 0;

  const hasInvalidQuantities = Boolean(rateCard.hasInvalidQuantities);
  const roundClean = (n) => (n === null || n === undefined ? null : Math.round(n * 1e6) / 1e6);
  const hasValidMarginalFactor =
    !hasInvalidQuantities &&
    typeof rateCard.marginalCashFactor === 'number' &&
    Number.isFinite(rateCard.marginalCashFactor);
  const marginalFactor = hasValidMarginalFactor ? rateCard.marginalCashFactor : null;
  const d360UnitRate =
    typeof rateCard.data360UsdPerCredit === 'number' && Number.isFinite(rateCard.data360UsdPerCredit)
      ? rateCard.data360UsdPerCredit
      : rateCard.usdPerCredit;

  // Track exact rate-card parameters applied vs not triggered in this scan (MW-17 sensitivity transparency)
  const appliedRateCardParams = new Set();
  const promptRate =
    typeof rateCard.promptActionCredits === 'number' && Number.isFinite(rateCard.promptActionCredits)
      ? rateCard.promptActionCredits
      : rateCard.standardActionCredits;
  const dsFullRate =
    typeof rateCard.datastreamFullRefreshCreditsPerRun === 'number' && Number.isFinite(rateCard.datastreamFullRefreshCreditsPerRun)
      ? rateCard.datastreamFullRefreshCreditsPerRun
      : DEFAULT_RATE_CARD.datastreamFullRefreshCreditsPerRun;
  const dsIncRate =
    typeof rateCard.datastreamIncrementalCreditsPerRun === 'number' && Number.isFinite(rateCard.datastreamIncrementalCreditsPerRun)
      ? rateCard.datastreamIncrementalCreditsPerRun
      : DEFAULT_RATE_CARD.datastreamIncrementalCreditsPerRun;

  // 1. Per-Resource Active Agents Coverage (MW-15) — max 25 pts
  const unwrappedCount = inv.unwrappedBots.length;
  const partialBots = inv.partialBots || [];
  const partialCount = partialBots.length;
  const protectedBotCount = inv.protectedBots.length;
  const unverifiedBotCount = inv.unverifiedBots.length;
  let botPts = 0;

  if (unwrappedCount > 0 || partialCount > 0) {
    appliedRateCardParams.add('standardActionCredits');
    appliedRateCardParams.add('usdPerCredit');
    appliedRateCardParams.add('marginalCashFactor');
    botPts = Math.min(25, (unwrappedCount > 0 ? 11 + unwrappedCount * 4 : 8) + partialCount * 4);
    const estMonthlyCredits = hasInvalidQuantities
      ? null
      : roundClean((unwrappedCount * 2_400 + partialCount * 1_200) * rateCard.standardActionCredits);
    const estConsumptionUsd = estMonthlyCredits !== null ? roundClean(estMonthlyCredits * rateCard.usdPerCredit) : null;
    const estMarginalCashUsd =
      estConsumptionUsd !== null && marginalFactor !== null ? roundClean(estConsumptionUsd * marginalFactor) : null;
    const p95RunawayUsd = estMarginalCashUsd !== null ? roundClean(estMarginalCashUsd * 3.8) : null;
    findings.push({
      id: 'FIN-001',
      severity: unwrappedCount > 0 ? 'P0 CRITICAL' : 'P1 HIGH',
      status: unwrappedCount > 0 ? 'DETECTED' : 'PARTIAL_COVERAGE',
      category: 'Active Agents Without Per-Resource Guardrail',
      title:
        unwrappedCount > 0
          ? `${unwrappedCount} active agent(s) UNPROTECTED${partialCount > 0 ? ` + ${partialCount} PARTIAL_COVERAGE` : ''} (${protectedBotCount} protected / ${partialCount} partial / ${unwrappedCount} unprotected${unverifiedBotCount > 0 ? ` / ${unverifiedBotCount} unverified` : ''})`
          : `${partialCount} active agent(s) have PARTIAL_COVERAGE — unchecked sibling action(s) remain (${protectedBotCount} protected / ${partialCount} partial / 0 unprotected)`,
      components: [
        ...inv.unwrappedBots.map((b) => `${b.name} [UNPROTECTED]`),
        ...partialBots.map(
          (b) => `${b.name} [PARTIAL_COVERAGE: unchecked ${(b.uncheckedActions || []).join(', ')}]`
        ),
        ...inv.protectedBots.map((b) => `${b.name} [PROTECTED]`),
        ...inv.unverifiedBots.map((b) => `${b.name} [UNVERIFIED]`)
      ],
      evidence:
        `Per-resource static inspection classified ${protectedBotCount} fully protected, ${partialCount} partial-coverage, and ${unwrappedCount} unprotected active agent(s). ` +
        'A single guardrail reference does NOT mark an agent PROTECTED when unchecked sibling actions remain.',
      estimateBasis: estimateLabel,
      consumptionProven: false,
      estimatedMonthlyCredits: estMonthlyCredits,
      estimatedMonthlyConsumptionValueUsd: estConsumptionUsd,
      estimatedMonthlyMarginalCashUsd: estMarginalCashUsd,
      estimatedMonthlyLeakUsd: estMarginalCashUsd,
      p95SpikeUsd: p95RunawayUsd,
      monthlyCredits: estMonthlyCredits,
      monthlyConsumptionValueUsd: estConsumptionUsd,
      monthlyMarginalCashUsd: estMarginalCashUsd,
      monthlyUsd: estMarginalCashUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Instrument each unprotected Agentforce Action/Subflow individually with a pre-flight budget check in Observe-Only mode first, then validate hard-cap behavior in Sandbox.'
    });
  } else if (unverifiedBotCount > 0) {
    findings.push({
      id: 'FIN-001',
      severity: 'INFO',
      status: 'UNVERIFIED',
      category: 'Active Agents Without Per-Resource Guardrail',
      title: `${unverifiedBotCount} active agent(s) UNVERIFIED in live SOQL listing (${protectedBotCount} protected / 0 confirmed unprotected / ${unverifiedBotCount} unverified)`,
      components: inv.unverifiedBots.map((b) => `${b.name} [UNVERIFIED]`),
      evidence:
        'Live org SOQL queries list active BotVersion/GenAiPlanner records but cannot inspect bound Flow/Apex call graphs. Re-run with --project-dir to verify per-agent guardrail coverage.',
      estimateBasis: 'NOT_MODELED_UNVERIFIED',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'Export org metadata and run sf-credit-leak-scanner.mjs --project-dir to verify per-agent coverage.'
    });
  } else if (inv.activeBots.length > 0) {
    findings.push({
      id: 'FIN-001',
      severity: 'PASS',
      status: 'PROTECTED',
      category: 'Active Agents Without Per-Resource Guardrail',
      title: `${protectedBotCount} active agent(s) verified with per-resource guardrail invocation (${protectedBotCount} protected / 0 unprotected)`,
      components: inv.protectedBots.map((b) => `${b.name} [PROTECTED]`),
      evidence: 'Every discovered active agent/planner directly references or binds to a verified guardrail artifact.',
      estimateBasis: 'ZERO_MODELED_EXPOSURE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: 0,
      p95SpikeUsd: 0,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Maintain pre-deploy CI/CD credit-diff checks so new GenAiFunctions cannot bypass per-resource guardrails.'
    });
  } else {
    findings.push({
      id: 'FIN-001',
      severity: 'INFO',
      status: 'CONTROL_ABSENT_IN_REPO_SCOPE',
      category: 'Active Agents Without Per-Resource Guardrail',
      title: '0 active BotVersion / GenAiPlanner metadata files found in scanned scope',
      components: ['No customer BotVersion or GenAiPlanner metadata present in target directory'],
      evidence: 'No active customer agent definitions exist in the scanned metadata scope.',
      estimateBasis: 'NOT_APPLICABLE_NO_AGENTS',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'If agents are configured directly in a Salesforce org, scan with --target-org or retrieve Bot/GenAiPlanner metadata.'
    });
  }
  scoreBreakdown.push({ label: 'Unwrapped Active Agents (Per-Resource)', points: botPts, max: 25 });

  // 2. Unfiltered DML-to-AI Fan-Out Risk (MW-17 — normalized contract rates & dynamic prose, no hardcoded 20) — max 25 pts
  const trapRecords = [
    ...inv.trap10xFlows.map((x) => ({
      label: `${x.name} [Flow | ${x.coverageStatus || 'UNPROTECTED'}] — ${x.reasons[0]}`,
      usesPromptAction: Boolean(x.usesPromptAction)
    })),
    ...inv.trap10xTriggers.map((x) => ({
      label: `${x.name} [Trigger | ${x.coverageStatus || 'UNPROTECTED'}] — ${x.reasons[0]}`,
      usesPromptAction: Boolean(x.usesPromptAction)
    })),
    ...inv.trap10xApex.map((x) => ({
      label: `${x.name} [Apex | ${x.coverageStatus || 'UNPROTECTED'}] — ${x.reasons[0]}`,
      usesPromptAction: Boolean(x.usesPromptAction)
    }))
  ];
  const trapItems = trapRecords.map((r) => r.label);
  let trapPts = 0;
  if (trapRecords.length > 0) {
    trapPts = Math.min(25, 10 + trapRecords.length * 3);
    const promptTrapCount = trapRecords.filter((r) => r.usesPromptAction).length;
    const stdTrapCount = trapRecords.length - promptTrapCount;
    if (promptTrapCount > 0) appliedRateCardParams.add('promptActionCredits');
    if (stdTrapCount > 0) appliedRateCardParams.add('standardActionCredits');
    appliedRateCardParams.add('usdPerCredit');
    appliedRateCardParams.add('marginalCashFactor');
    const estMonthlyCredits = hasInvalidQuantities
      ? null
      : roundClean(promptTrapCount * 7_250 * promptRate + stdTrapCount * 7_250 * rateCard.standardActionCredits);
    const estConsumptionUsd = estMonthlyCredits !== null ? roundClean(estMonthlyCredits * rateCard.usdPerCredit) : null;
    const estMarginalCashUsd =
      estConsumptionUsd !== null && marginalFactor !== null ? roundClean(estConsumptionUsd * marginalFactor) : null;
    const p95RunawayUsd = estMarginalCashUsd !== null ? roundClean(estMarginalCashUsd * 4.5) : null;
    const stdRateLabel = rateCard.standardActionCredits === null ? 'N/A' : String(rateCard.standardActionCredits);
    const promptRateLabel = promptRate === null ? 'N/A' : String(promptRate);
    const extRateLabel =
      rateCard.registeredExternalSimpleActionCredits === null
        ? 'N/A'
        : String(rateCard.registeredExternalSimpleActionCredits);
    findings.push({
      id: 'FIN-002',
      severity: 'P0 CRITICAL',
      status: 'DETECTED',
      category: 'Unfiltered DML-to-AI Fan-Out Risk',
      title: `${trapItems.length} Flow / Apex Trigger / Async automation(s) flagged for Unfiltered DML-to-AI Fan-Out Risk (Missing Entry Filter / ISCHANGED Guard)`,
      components: trapItems,
      evidence:
        'Static metadata detected unfiltered Record-Triggered Flows, Flow loops invoking AI/actions, unguarded after-update Apex Triggers, or unguarded GenAI/Invocable Apex. ' +
        `High invocation frequency indicates fan-out exposure (modeled at active rate card: ${stdRateLabel} cr/standard action, ${promptRateLabel} cr/prompt action, distinct from ${extRateLabel} cr/registered external simple agent metering); verify actual wasted consumption against TenantEnrichedUsageEvent__dll.`,
      findingType: 'HIGH_FREQUENCY_FANOUT_RISK',
      estimateBasis: estimateLabel,
      consumptionProven: false,
      estimatedMonthlyCredits: estMonthlyCredits,
      estimatedMonthlyConsumptionValueUsd: estConsumptionUsd,
      estimatedMonthlyMarginalCashUsd: estMarginalCashUsd,
      estimatedMonthlyLeakUsd: estMarginalCashUsd,
      p95SpikeUsd: p95RunawayUsd,
      monthlyCredits: estMonthlyCredits,
      monthlyConsumptionValueUsd: estConsumptionUsd,
      monthlyMarginalCashUsd: estMarginalCashUsd,
      monthlyUsd: estMarginalCashUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Remove Action Calls from Flow <loops>, add strict Entry Criteria / ISCHANGED guards and static Apex recursion guards (Set<Id>), bulkify prompt payloads, and enforce pre-deploy CI/CD credit-diff checks.'
    });
  } else {
    findings.push({
      id: 'FIN-002',
      severity: 'PASS',
      status: 'PASS',
      category: 'Unfiltered DML-to-AI Fan-Out Risk',
      title: 'No unguarded DML-to-AI fan-out or loop patterns detected in customer metadata',
      components: [
        `Customer workloads scanned: ${inv.customerWorkloadFiles || 0} | Exempt framework: ${inv.resourceCoverage.exemptFramework} | Test classes: ${inv.resourceCoverage.testClasses}`
      ],
      evidence: 'No unguarded customer Flow loops calling GenAI actions, unfiltered DML triggers, or unguarded GenAI Apex classes were detected.',
      findingType: 'HIGH_FREQUENCY_FANOUT_RISK',
      estimateBasis: 'ZERO_MODELED_EXPOSURE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: 0,
      p95SpikeUsd: 0,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Keep automated pre-deploy static credit-diff checks enabled in CI/CD.'
    });
  }
  scoreBreakdown.push({ label: 'Unfiltered DML-to-AI Fan-Out Risk', points: trapPts, max: 25 });

  // 3. Digital Wallet / TenantConsumptionAlert — NEVER fabricate USD from missing org-level config in a local repo!
  const alertCount = inv.consumptionAlerts.length + inv.digitalWalletFlows.filter((f) => f.active).length;
  let alertPts = 0;
  if (alertCount > 0) {
    findings.push({
      id: 'FIN-003',
      severity: 'PASS',
      status: 'DETECTED',
      category: 'Digital Wallet Alert Coverage',
      title: `${alertCount} native Digital Wallet alert configuration(s) detected`,
      components: [
        ...inv.consumptionAlerts.map((a) => a.name),
        ...inv.digitalWalletFlows.map((f) => f.name)
      ],
      evidence: 'Native Digital Wallet notifications are present. Remember native alerts are notification-only and do not automatically halt execution at 100% consumption.',
      estimateBasis: 'ZERO_MODELED_EXPOSURE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: 0,
      p95SpikeUsd: 0,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Confirm quarterly that the Default Workflow User remains active and pair alerts with per-agent guardrails.'
    });
  } else if (isLocalOnly) {
    // MW-01: Org-level alert config is absent from local repo scope -> Informational ONLY, USD null, 0 pts!
    findings.push({
      id: 'FIN-003',
      severity: 'INFO',
      status: 'CONTROL_ABSENT_IN_REPO_SCOPE',
      category: 'Digital Wallet Alert Coverage',
      title: 'Org-level Digital Wallet alerts (TenantConsumptionAlert) not present in local repository scope',
      components: ['Local SFDX repo scope only — org-level Digital Wallet alert configuration requires --target-org inspection'],
      evidence:
        'TenantConsumptionAlert and Digital Wallet threshold Flows are typically configured directly in the Salesforce org rather than committed inside an Apex/package source tree. Zero USD waste is attributed without live org telemetry.',
      estimateBasis: 'NOT_MODELED_OUT_OF_REPO_SCOPE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation:
        'Verify native 50%/75%/90% Digital Wallet threshold alerts and an active Default Workflow User in your Salesforce org (or run with --target-org).'
    });
  } else if (!inv.queryStatus?.alertsChecked) {
    findings.push({
      id: 'FIN-003',
      severity: 'NOT_EVALUATED',
      status: 'NOT_EVALUATED',
      category: 'Digital Wallet Alert Coverage',
      title: 'NOT_EVALUATED — TenantConsumptionAlert / Flow queries lacked permission or API availability',
      components: ['TenantConsumptionAlert query inaccessible'],
      evidence: 'Org query for Digital Wallet alerts did not succeed; no credit risk is fabricated without verification.',
      estimateBasis: 'INSUFFICIENT_EVIDENCE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'Verify read access to TenantConsumptionAlert and Digital Wallet Setup in the target org.'
    });
  } else if (hasCustomerWorkloads) {
    alertPts = 20;
    findings.push({
      id: 'FIN-003',
      severity: 'P0 CRITICAL',
      status: 'DETECTED',
      category: 'Digital Wallet Alert Coverage',
      title: 'Zero TenantConsumptionAlert or Digital Wallet threshold Flows active in live org',
      components: ['TenantConsumptionAlert (0 configured)', 'Digital Wallet Consumption Threshold Flows (0 active)'],
      evidence:
        'Live org queries confirmed 0 active Digital Wallet threshold alerts while active AI/Data workloads exist. No dollar waste is fabricated without metered consumption telemetry.',
      estimateBasis: 'CONTROL_GAP_UNPRICED_WITHOUT_TELEMETRY',
      consumptionProven: false,
      estimatedMonthlyCredits: null,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: null,
      monthlyUsd: null,
      p95Usd: null,
      remediation:
        'Enable native 50%/75%/90% Digital Wallet threshold alerts and verify an active Default Workflow User today (USD 0 native configuration).'
    });
  } else {
    findings.push({
      id: 'FIN-003',
      severity: 'INFO',
      status: 'CONTROL_ABSENT_IN_REPO_SCOPE',
      category: 'Digital Wallet Alert Coverage',
      title: '0 Digital Wallet alerts configured (0 active AI/Data workloads detected)',
      components: ['TenantConsumptionAlert (0 configured)'],
      evidence: 'No active AI/Data workloads detected in org; configure alerts before enabling Agentforce/Data 360 workloads.',
      estimateBasis: 'NOT_APPLICABLE_NO_WORKLOADS',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'Configure Digital Wallet threshold alerts before deploying production agents.'
    });
  }
  scoreBreakdown.push({ label: 'Digital Wallet Alert Coverage', points: alertPts, max: 20 });

  // 4. Data 360 Aggressive / Idle Data Streams & Calculated Insights + Routine Incremental Baseline (MW-16 / MW-17) — max 15 pts
  const routineIncrementalStreams = (inv.routineIncrementalDataStreams || []).map((d) => {
    const normalizedSchedule = d.normalizedSchedule || normalizeDataStreamFrequency(d.schedule);
    const modeClassification = d.modeClassification || classifyDataStreamRefreshMode(d.mode);
    const runsPerMonth = Object.prototype.hasOwnProperty.call(DATASTREAM_RUNS_PER_MONTH, normalizedSchedule)
      ? DATASTREAM_RUNS_PER_MONTH[normalizedSchedule]
      : 0;
    const rawScheduledMonthlyCredits =
      !hasInvalidQuantities && dsIncRate !== null ? runsPerMonth * dsIncRate : null;
    return {
      ...d,
      normalizedSchedule,
      modeClassification,
      runsPerMonth,
      rawScheduledMonthlyCredits,
      scheduledMonthlyCredits: roundClean(rawScheduledMonthlyCredits)
    };
  });
  const routineIncrementalDataStreamCount = routineIncrementalStreams.length;
  const rawRoutineIncrementalDataStreamCredits = hasInvalidQuantities
    ? null
    : routineIncrementalStreams.reduce((sum, s) => sum + (Number(s.rawScheduledMonthlyCredits) || 0), 0);
  const routineIncrementalDataStreamCredits = roundClean(rawRoutineIncrementalDataStreamCredits);
  const routineIncrementalDataStreamConsumptionUsd =
    rawRoutineIncrementalDataStreamCredits !== null
      ? roundClean(rawRoutineIncrementalDataStreamCredits * d360UnitRate)
      : null;
  const routineIncrementalDataStreamMarginalCashUsd =
    rawRoutineIncrementalDataStreamCredits !== null && marginalFactor !== null
      ? roundClean(rawRoutineIncrementalDataStreamCredits * d360UnitRate * marginalFactor)
      : null;
  if (routineIncrementalDataStreamCount > 0 && !hasInvalidQuantities) {
    appliedRateCardParams.add('datastreamIncrementalCreditsPerRun');
    appliedRateCardParams.add('data360TierModel');
    appliedRateCardParams.add('data360UsdPerCredit');
    appliedRateCardParams.add('marginalCashFactor');
  }

  const d360Count = inv.aggressiveDataStreams.length + inv.aggressiveCalculatedInsights.length;
  let d360Pts = 0;
  let unquantifiedDataStreamCount = 0;
  let manualOnDemandDataStreamCount = 0;
  let hasUnknownScheduledDataStream = false;
  if (d360Count > 0) {
    d360Pts = Math.min(15, 6 + d360Count * 3);
    const classifiedStreams = inv.aggressiveDataStreams.map((d) => {
      const normalizedSchedule = d.normalizedSchedule || normalizeDataStreamFrequency(d.schedule);
      const modeClassification = d.modeClassification || classifyDataStreamRefreshMode(d.mode);
      const isManualNone = normalizedSchedule === 'NONE';
      const isUnknownFreq = normalizedSchedule === 'UNKNOWN';
      const isUnknownMode = modeClassification === 'UNKNOWN';
      const isUnknown = isUnknownFreq || isUnknownMode;
      const runsPerMonth =
        !isUnknownFreq && Object.prototype.hasOwnProperty.call(DATASTREAM_RUNS_PER_MONTH, normalizedSchedule)
          ? DATASTREAM_RUNS_PER_MONTH[normalizedSchedule]
          : null;
      const creditsPerRun = isUnknownMode
        ? null
        : modeClassification === 'FULL_REFRESH'
          ? dsFullRate
          : modeClassification === 'INCREMENTAL'
            ? dsIncRate
            : null;
      // NONE has 0 scheduled runs/month regardless of refreshMode, whereas non-NONE streams with unknown mode have uncalculable (null) scheduled credits.
      // Preserve full floating-point precision per stream until aggregation to prevent fractional rate-card truncation/drift (MW-17 REV-0016).
      const rawScheduledMonthlyCredits = isManualNone
        ? 0
        : !isUnknown && runsPerMonth !== null && creditsPerRun !== null
          ? runsPerMonth * creditsPerRun
          : null;
      const scheduledMonthlyCredits = roundClean(rawScheduledMonthlyCredits);
      const per1kRunsReferenceCredits =
        !isUnknownMode && creditsPerRun !== null ? roundClean(1_000 * creditsPerRun) : null;
      return {
        ...d,
        normalizedSchedule,
        modeClassification,
        runsPerMonth,
        isManualNone,
        isUnknownFreq,
        isUnknownMode,
        isUnknown,
        isUnquantified: isUnknown || isManualNone,
        rawScheduledMonthlyCredits,
        scheduledMonthlyCredits,
        per1kRunsReferenceCredits
      };
    });
    const scheduledFullStreams = classifiedStreams.filter(
      (d) => !d.isUnquantified && d.modeClassification === 'FULL_REFRESH'
    );
    const scheduledIncStreams = classifiedStreams.filter(
      (d) => !d.isUnquantified && d.modeClassification === 'INCREMENTAL'
    );
    const manualStreams = classifiedStreams.filter((d) => d.isManualNone);
    const unknownNonManualStreams = classifiedStreams.filter((d) => d.isUnknown && !d.isManualNone);
    const unknownModeOnManualStreams = classifiedStreams.filter((d) => d.isManualNone && d.isUnknownMode);
    const unquantifiedStreams = classifiedStreams.filter((d) => d.isUnquantified);
    unquantifiedDataStreamCount = unquantifiedStreams.length;
    manualOnDemandDataStreamCount = manualStreams.length;
    hasUnknownScheduledDataStream = unknownNonManualStreams.length > 0;

    const quantifiedD360Units =
      scheduledFullStreams.length + scheduledIncStreams.length + inv.aggressiveCalculatedInsights.length;

    if (scheduledFullStreams.length > 0) appliedRateCardParams.add('datastreamFullRefreshCreditsPerRun');
    if (scheduledIncStreams.length > 0) appliedRateCardParams.add('datastreamIncrementalCreditsPerRun');
    if (quantifiedD360Units > 0) {
      appliedRateCardParams.add('data360TierModel');
      appliedRateCardParams.add('data360UsdPerCredit');
      appliedRateCardParams.add('marginalCashFactor');
    }

    const rawScheduledStreamMonthlyCredits = [...scheduledFullStreams, ...scheduledIncStreams].reduce(
      (sum, s) => sum + (Number(s.rawScheduledMonthlyCredits) || 0),
      0
    );
    const cxiMonthlyCredits = inv.aggressiveCalculatedInsights.length * 240_000;
    const per1kRunsRefCreditsList = classifiedStreams
      .filter((s) => typeof s.per1kRunsReferenceCredits === 'number')
      .map((s) => s.per1kRunsReferenceCredits);
    const per1kRunsReferenceCredits =
      !hasInvalidQuantities && per1kRunsRefCreditsList.length > 0
        ? roundClean(per1kRunsRefCreditsList.reduce((sum, n) => sum + n, 0))
        : null;
    const per1kRunsReferenceConsumptionUsd =
      per1kRunsReferenceCredits !== null ? roundClean(per1kRunsReferenceCredits * d360UnitRate) : null;
    const per1kRunsReferenceUsd =
      per1kRunsReferenceConsumptionUsd !== null && marginalFactor !== null
        ? roundClean(per1kRunsReferenceConsumptionUsd * marginalFactor)
        : null;

    // Distinguish scheduled-zero (0) from uncalculable scheduled spend (null when any non-NONE stream lacks valid schedule/mode)
    const rawQuantifiedSubtotalCredits = hasInvalidQuantities || quantifiedD360Units === 0
      ? null
      : rawScheduledStreamMonthlyCredits + cxiMonthlyCredits;
    const quantifiedSubtotalCredits = roundClean(rawQuantifiedSubtotalCredits);
    const quantifiedSubtotalConsumptionUsd =
      rawQuantifiedSubtotalCredits !== null ? roundClean(rawQuantifiedSubtotalCredits * d360UnitRate) : null;
    const quantifiedSubtotalMarginalCashUsd =
      rawQuantifiedSubtotalCredits !== null && marginalFactor !== null
        ? roundClean(rawQuantifiedSubtotalCredits * d360UnitRate * marginalFactor)
        : null;

    const rawScheduledMonthlyCreditsTotal =
      hasInvalidQuantities || hasUnknownScheduledDataStream
        ? null
        : rawScheduledStreamMonthlyCredits + cxiMonthlyCredits;
    const scheduledMonthlyCreditsTotal = roundClean(rawScheduledMonthlyCreditsTotal);
    const scheduledMonthlyConsumptionUsd =
      rawScheduledMonthlyCreditsTotal !== null ? roundClean(rawScheduledMonthlyCreditsTotal * d360UnitRate) : null;
    const scheduledMonthlyMarginalCashUsd =
      rawScheduledMonthlyCreditsTotal !== null && marginalFactor !== null
        ? roundClean(rawScheduledMonthlyCreditsTotal * d360UnitRate * marginalFactor)
        : null;

    const isAllManualNone =
      manualStreams.length > 0 && unknownNonManualStreams.length === 0 && quantifiedD360Units === 0;
    const isAllUnquantified = unquantifiedStreams.length > 0 && quantifiedD360Units === 0;
    const isPartialMode = unquantifiedStreams.length > 0 && quantifiedD360Units > 0;
    const rawEstMonthlyCredits = hasInvalidQuantities || isAllUnquantified ? null : rawQuantifiedSubtotalCredits;
    const estMonthlyCredits = roundClean(rawEstMonthlyCredits);
    const estConsumptionUsd = rawEstMonthlyCredits !== null ? roundClean(rawEstMonthlyCredits * d360UnitRate) : null;
    const estMarginalCashUsd =
      rawEstMonthlyCredits !== null && marginalFactor !== null
        ? roundClean(rawEstMonthlyCredits * d360UnitRate * marginalFactor)
        : null;
    const p95RunawayUsd = estMarginalCashUsd !== null ? roundClean(estMarginalCashUsd * 3.5) : null;
    const dsFullLabel = dsFullRate === null ? 'N/A' : String(dsFullRate);
    const dsIncLabel = dsIncRate === null ? 'N/A' : String(dsIncRate);
    const fin004QuantificationStatus = isAllManualNone
      ? unknownModeOnManualStreams.length > 0
        ? 'SCHEDULED_ZERO_MANUAL_AND_MODE_UNKNOWN'
        : 'SCHEDULED_ZERO_MANUAL_VOLUME_UNKNOWN'
      : isAllUnquantified
        ? 'UNQUANTIFIED_MODE_OR_SCHEDULE'
        : isPartialMode
          ? 'PARTIAL_SUBTOTAL'
          : 'QUANTIFIED';
    const unquantifiedDetail = isAllManualNone
      ? ` ${manualStreams.length} Data Stream(s) declare NONE/MANUAL (0 scheduled runs/month -> scheduled monthly credits = 0, scheduled USD = USD 0.00), while manual/on-demand trigger volume is UNKNOWN${unknownModeOnManualStreams.length > 0 ? ' (and refreshMode is missing/unrecognized)' : ''} and therefore UNQUANTIFIED (separate per-1k-runs reference: ${per1kRunsReferenceCredits !== null ? per1kRunsReferenceCredits.toLocaleString('en-US') : 'N/A'} cr / USD ${per1kRunsReferenceUsd !== null ? per1kRunsReferenceUsd.toFixed(2) : 'N/A'} per 1,000 runs).`
      : isAllUnquantified
        ? ` ${unquantifiedStreams.length} Data Stream(s) have missing/unrecognized refreshFrequency or refreshMode (or manual NONE schedule with unknown trigger count) and are UNQUANTIFIED (scheduled monthly credits = N/A, NOT verified USD 0) until schedule and refreshMode are confirmed.`
        : isPartialMode
          ? ` Partial subtotal (${quantifiedSubtotalCredits !== null ? quantifiedSubtotalCredits.toLocaleString('en-US') : 'N/A'} cr / USD ${quantifiedSubtotalMarginalCashUsd !== null ? quantifiedSubtotalMarginalCashUsd.toFixed(2) : 'N/A'}): ${unquantifiedStreams.length} additional Data Stream(s) with unquantified schedule/mode or manual NONE trigger volume were excluded from totals (NOT verified USD 0).`
          : '';
    findings.push({
      id: 'FIN-004',
      severity: 'P1 HIGH',
      status: 'DETECTED',
      category: 'Data 360 Idle & High-Frequency Schedules',
      title: `${d360Count} Data Stream(s) / Calculated Insight(s) running aggressive Full-Refresh/Replace, unverified, manual, or sub-hourly/hourly schedules`,
      components: [
        ...classifiedStreams.map((d) =>
          d.isManualNone
            ? `${d.name} [DataStream: ${d.schedule} (NONE — 0 scheduled runs/mo; manual volume unknown) / ${d.mode} -> ${d.modeClassification}]`
            : `${d.name} [DataStream: ${d.schedule} (${d.normalizedSchedule}, ${d.runsPerMonth !== null ? `${d.runsPerMonth} runs/mo` : 'unknown runs/mo'}) / ${d.mode} -> ${d.modeClassification}]`
        ),
        ...inv.aggressiveCalculatedInsights.map((x) => `${x.name} [CXI: ${x.schedule}]`)
      ],
      evidence:
        `Data 360 Data Streams are modeled using each stream's explicit schedule calendar (REAL_TIME=43,200, 5m=8,640, 15m=2,880, 30m=1,440, HOURLY=720, DAILY=30, WEEKLY=4, MONTHLY=1, NONE=0 scheduled runs/month; tier model: ${rateCard.data360TierModel || 'UNSPECIFIED_ILLUSTRATIVE'}, unit rate: USD ${Number(d360UnitRate).toFixed(4)}/cr, full-refresh/replace rate: ${dsFullLabel} cr/run, incremental rate: ${dsIncLabel} cr/run; separate per-1k-runs reference: ${per1kRunsReferenceCredits !== null ? per1kRunsReferenceCredits.toLocaleString('en-US') : 'N/A'} cr / USD ${per1kRunsReferenceUsd !== null ? per1kRunsReferenceUsd.toFixed(2) : 'N/A'} per 1,000 runs; CXIs use generic 240,000 cr/mo heuristic when present).` +
        unquantifiedDetail +
        ' Data 360 uses tiered consumption pricing; verify actual billed credits and downstream utilization before quantifying savings.',
      findingType: 'HIGH_FREQUENCY_SCHEDULE_RISK',
      pricingModel: 'TIERED_DATA360_CONSUMPTION',
      data360TierModel: rateCard.data360TierModel || 'UNSPECIFIED_ILLUSTRATIVE',
      scheduleBasis: 'EXPLICIT_SCHEDULE_CALENDAR_720_30_4_1_0',
      quantificationStatus: fin004QuantificationStatus,
      scheduledMonthlyCredits: scheduledMonthlyCreditsTotal,
      scheduledMonthlyConsumptionValueUsd: scheduledMonthlyConsumptionUsd,
      scheduledMonthlyMarginalCashUsd,
      quantifiedSubtotalMonthlyCredits: isPartialMode ? quantifiedSubtotalCredits : null,
      quantifiedSubtotalMonthlyConsumptionValueUsd: isPartialMode ? quantifiedSubtotalConsumptionUsd : null,
      quantifiedSubtotalMonthlyMarginalCashUsd: isPartialMode ? quantifiedSubtotalMarginalCashUsd : null,
      manualOnDemandStreamsCount: manualStreams.length,
      manualUsageStatus: manualStreams.length > 0 ? 'MANUAL_ON_DEMAND_VOLUME_UNKNOWN' : 'NONE',
      per1kRunsReferenceCredits,
      per1kRunsReferenceUsd,
      unquantifiedStreamsCount: unquantifiedStreams.length,
      partialQuantification: isPartialMode,
      estimateBasis: isAllManualNone
        ? 'SCHEDULED_ZERO_MANUAL_VOLUME_UNQUANTIFIED — 0 Scheduled Runs/Mo; Manual/On-Demand Volume Unknown'
        : isAllUnquantified
          ? 'UNQUANTIFIED_UNKNOWN_SCHEDULE_OR_MODE — Verify <refreshFrequency> and <refreshMode> Before Quantifying'
          : isPartialMode
            ? `${estimateLabel} (PARTIAL — ${unquantifiedStreams.length} Unquantified/Manual Stream(s) Excluded)`
            : estimateLabel,
      consumptionProven: false,
      estimatedMonthlyCredits: estMonthlyCredits,
      estimatedMonthlyConsumptionValueUsd: estConsumptionUsd,
      estimatedMonthlyMarginalCashUsd: estMarginalCashUsd,
      estimatedMonthlyLeakUsd: estMarginalCashUsd,
      p95SpikeUsd: p95RunawayUsd,
      monthlyCredits: estMonthlyCredits,
      monthlyConsumptionValueUsd: estConsumptionUsd,
      monthlyMarginalCashUsd: estMarginalCashUsd,
      monthlyUsd: estMarginalCashUsd,
      p95Usd: p95RunawayUsd,
      remediation:
        'Switch eligible Data Streams from FULL_REFRESH/REPLACE to Incremental/Upsert, explicitly declare valid <refreshMode>, adjust non-real-time CXIs to daily/business-hours schedules, and retire unconsumed CXIs.'
    });
  } else {
    findings.push({
      id: 'FIN-004',
      severity: 'PASS',
      status: 'PASS',
      category: 'Data 360 Idle & High-Frequency Schedules',
      title: 'No aggressive Data 360 Data Stream or CXI schedules detected in scanned scope',
      components:
        routineIncrementalDataStreamCount > 0
          ? routineIncrementalStreams.map(
              (d) =>
                `${d.name} [Routine Incremental DataStream: ${d.schedule} (${d.normalizedSchedule}, ${d.runsPerMonth} runs/mo) / ${d.mode} -> ${d.scheduledMonthlyCredits ?? 'N/A'} scheduled cr/mo]`
            )
          : ['Data Streams & Calculated Insights (0 aggressive schedules in scope)'],
      evidence:
        routineIncrementalDataStreamCount > 0
          ? `No FULL_REFRESH, missing-mode, manual NONE, or sub-hourly/hourly Data 360 schedules flagged. ${routineIncrementalDataStreamCount} routine incremental Data Stream(s) are tracked separately as baseline scheduled consumption (${routineIncrementalDataStreamCredits !== null ? routineIncrementalDataStreamCredits.toLocaleString('en-US') : 'N/A'} scheduled cr/mo, USD ${routineIncrementalDataStreamMarginalCashUsd !== null ? routineIncrementalDataStreamMarginalCashUsd.toFixed(2) : 'N/A'}/mo; 0 avoidable leak alerts).`
          : 'No FULL_REFRESH or sub-hourly/hourly Data 360 schedules flagged in the scanned scope.',
      estimateBasis: 'ZERO_MODELED_EXPOSURE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: 0,
      p95SpikeUsd: 0,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Review Data 360 Consumption Cards monthly to ensure new streams default to Incremental refresh.'
    });
  }
  scoreBreakdown.push({ label: 'Data 360 Stream/CXI Efficiency', points: d360Pts, max: 15 });

  // 5. TenantEnrichedUsageEvent__dll Data Space Mapping — NEVER fabricate USD from missing org config in a local repo!
  let dllPts = 0;
  if (inv.usageEventMapped) {
    findings.push({
      id: 'FIN-005',
      severity: 'PASS',
      status: 'DETECTED',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'TenantEnrichedUsageEvent__dll Data Space mapping verified',
      components: inv.dataSpaces.length > 0 ? inv.dataSpaces : ['Data Space Mapping Verified'],
      evidence: 'Data Space XML or org DataSpaceMember mapping references TenantEnrichedUsageEvent__dll.',
      estimateBasis: 'ZERO_MODELED_EXPOSURE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: 0,
      p95SpikeUsd: 0,
      monthlyCredits: 0,
      monthlyUsd: 0,
      p95Usd: 0,
      remediation: 'Reconcile monthly TenantEnrichedUsageEvent__dll totals against Salesforce invoices and contracted rate cards.'
    });
  } else if (isLocalOnly) {
    // MW-01: Org-level Data Space mapping is absent from local repo scope -> Informational ONLY, USD null, 0 pts!
    findings.push({
      id: 'FIN-005',
      severity: 'INFO',
      status: 'CONTROL_ABSENT_IN_REPO_SCOPE',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'Org-level TenantEnrichedUsageEvent__dll Data Space mapping not present in local repository scope',
      components: ['Local SFDX repo scope only — Data Space DLO mapping requires live org Data 360 verification (--target-org)'],
      evidence:
        'Data Space mappings for TenantEnrichedUsageEvent__dll are org-level Data 360 configurations and are typically absent from source repositories. Zero USD waste is attributed without live org telemetry.',
      estimateBasis: 'NOT_MODELED_OUT_OF_REPO_SCOPE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation:
        'Verify in Data 360 Setup -> Data Spaces that TenantEnrichedUsageEvent__dll is mapped to your target Data Space.'
    });
  } else if (!inv.queryStatus?.dataSpaceChecked) {
    findings.push({
      id: 'FIN-005',
      severity: 'NOT_EVALUATED',
      status: 'NOT_EVALUATED',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'NOT_EVALUATED — DataSpaceMember query unavailable or lacked Data Cloud permissions',
      components: ['DataSpaceMember query inaccessible'],
      evidence: 'Could not verify whether TenantEnrichedUsageEvent__dll is mapped in this org; no risk or USD fabricated.',
      estimateBasis: 'INSUFFICIENT_EVIDENCE',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'Grant read-only Data Cloud Admin/Viewer access and re-run to verify Data Space mapping.'
    });
  } else if (hasCustomerWorkloads) {
    dllPts = 10;
    findings.push({
      id: 'FIN-005',
      severity: 'P1 HIGH',
      status: 'DETECTED',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'TenantEnrichedUsageEvent__dll is NOT mapped to a Data Space in live org',
      components: ['Data Lake Object: TenantEnrichedUsageEvent__dll (Unmapped)'],
      evidence:
        'Live org DataSpaceMember query returned 0 mappings for TenantEnrichedUsageEvent__dll. Without mapping, granular SQL reconciliation by resource/environment is blocked. No dollar waste is fabricated without billed consumption data.',
      estimateBasis: 'CONTROL_GAP_UNPRICED_WITHOUT_TELEMETRY',
      consumptionProven: false,
      estimatedMonthlyCredits: null,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: null,
      monthlyUsd: null,
      p95Usd: null,
      remediation:
        'In Data 360 Setup -> Data Spaces -> default (or FinOps Data Space) -> Add Data -> map Data Lake Object TenantEnrichedUsageEvent__dll (USD 0 native configuration).'
    });
  } else {
    findings.push({
      id: 'FIN-005',
      severity: 'INFO',
      status: 'CONTROL_ABSENT_IN_REPO_SCOPE',
      category: 'Forensic Billing & Telemetry Gap',
      title: 'TenantEnrichedUsageEvent__dll not mapped (0 active AI/Data workloads detected)',
      components: ['Data Lake Object: TenantEnrichedUsageEvent__dll'],
      evidence: 'Map the DLO before launching production Agentforce or Data 360 workloads.',
      estimateBasis: 'NOT_APPLICABLE_NO_WORKLOADS',
      consumptionProven: false,
      estimatedMonthlyCredits: 0,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: 0,
      monthlyUsd: null,
      p95Usd: null,
      remediation: 'Map TenantEnrichedUsageEvent__dll in Data 360 Setup prior to production launch.'
    });
  }
  scoreBreakdown.push({ label: 'Usage DLO Data Space Mapping', points: dllPts, max: 10 });

  // 6. Sandbox Shared-Pool Exposure — max 5 pts (only when scanning an actual Sandbox with workloads)
  let sbxPts = 0;
  if (inv.isSandbox && hasCustomerWorkloads) {
    sbxPts = 5;
    findings.push({
      id: 'FIN-006',
      severity: 'P1 HIGH',
      status: 'DETECTED',
      category: 'Sandbox Shared-Pool Exposure',
      title: `Sandbox org executes billable Agentforce actions (${rateCard.sandboxActionCredits} Flex Credits/action list) against shared tenant entitlement`,
      components: ['Sandbox Org (Digital Wallet card/action availability differs inside Sandboxes)'],
      evidence:
        `Under Salesforce usage-based Flex Credit plans, sandbox and scratch org actions draw from shared tenant pools at ${rateCard.sandboxActionCredits} Flex Credits/action (list). ` +
        'Confirm your contract entitlements and production Digital Wallet rollup; actual sandbox USD exposure depends on measured sandbox volume.',
      estimateBasis: 'CONTROL_GAP_UNPRICED_WITHOUT_TELEMETRY',
      consumptionProven: false,
      estimatedMonthlyCredits: null,
      estimatedMonthlyLeakUsd: null,
      p95SpikeUsd: null,
      monthlyCredits: null,
      monthlyUsd: null,
      p95Usd: null,
      remediation:
        'Apply conservative sandbox budget caps, mock LLM/Prompt calls in automated QA suites, and run pre-deploy credit diffs before promotion.'
    });
  }
  scoreBreakdown.push({ label: 'Sandbox Shared-Pool Exposure', points: sbxPts, max: 5 });

  const riskScore = Math.min(
    100,
    scoreBreakdown.reduce((sum, item) => sum + (Number(item.points) || 0), 0)
  );

  let riskTier = 'LOW';
  let riskColor = '#16a34a';
  if (!hasCustomerWorkloads && isLocalOnly) {
    riskTier = 'NO_CUSTOMER_WORKLOADS_IN_SCOPE';
    riskColor = '#0284c7';
  } else if (riskScore >= 75) {
    riskTier = 'CRITICAL';
    riskColor = '#dc2626';
  } else if (riskScore >= 50) {
    riskTier = 'HIGH';
    riskColor = '#ea580c';
  } else if (riskScore >= 25) {
    riskTier = 'MODERATE';
    riskColor = '#d97706';
  }

  const unquantifiedDetectedCount = findings.filter(
    (f) => f.status === 'DETECTED' && f.monthlyCredits === null && String(f.estimateBasis || '').includes('UNQUANTIFIED')
  ).length;
  // Separate unpriced control gaps (FIN-003, FIN-005, FIN-006) from genuinely quantified spend findings (MW-17 REV-0011)
  const quantifiedDetectedCount = findings.filter(
    (f) =>
      f.status === 'DETECTED' &&
      f.estimateBasis !== 'CONTROL_GAP_UNPRICED_WITHOUT_TELEMETRY' &&
      typeof f.monthlyCredits === 'number' &&
      (typeof f.monthlyConsumptionValueUsd === 'number' || typeof f.monthlyUsd === 'number')
  ).length;
  const hasRoutineScheduled =
    routineIncrementalDataStreamCount > 0 &&
    routineIncrementalDataStreamCredits !== null;
  const hasAnyQuantifiedWorkload = quantifiedDetectedCount > 0 || hasRoutineScheduled;
  const hasAnyUnquantifiedWorkload = unquantifiedDetectedCount > 0 || unquantifiedDataStreamCount > 0;
  const onlyUnquantifiedDetected = unquantifiedDetectedCount > 0 && quantifiedDetectedCount === 0;
  const totalsPartial = hasAnyUnquantifiedWorkload && hasAnyQuantifiedWorkload;

  const totalMonthlyCredits =
    hasInvalidQuantities || onlyUnquantifiedDetected
      ? null
      : roundClean(findings.reduce((sum, f) => sum + (Number(f.monthlyCredits) || 0), 0));
  const totalMonthlyConsumptionValueUsd =
    hasInvalidQuantities || onlyUnquantifiedDetected
      ? null
      : roundClean(findings.reduce((sum, f) => sum + (Number(f.monthlyConsumptionValueUsd ?? f.monthlyUsd) || 0), 0));
  const totalMonthlyMarginalCashUsd =
    hasInvalidQuantities || onlyUnquantifiedDetected || marginalFactor === null
      ? null
      : roundClean(findings.reduce((sum, f) => sum + (Number(f.monthlyMarginalCashUsd ?? f.monthlyUsd) || 0), 0));
  const totalMonthlyUsd = totalMonthlyMarginalCashUsd;
  const totalAnnualConsumptionValueUsd =
    totalMonthlyConsumptionValueUsd !== null ? roundClean(totalMonthlyConsumptionValueUsd * 12) : null;
  const totalAnnualMarginalCashUsd =
    totalMonthlyMarginalCashUsd !== null ? roundClean(totalMonthlyMarginalCashUsd * 12) : null;
  const totalAnnualUsd = totalAnnualMarginalCashUsd;
  const totalP95Usd =
    hasInvalidQuantities || onlyUnquantifiedDetected || marginalFactor === null
      ? null
      : roundClean(findings.reduce((sum, f) => sum + (Number(f.p95Usd) || 0), 0));

  // Complete quantified baseline + finding credits (separating scheduled consumption from avoidable leak findings!)
  const combinedQuantifiedCredits = hasInvalidQuantities
    ? null
    : roundClean((totalMonthlyCredits ?? 0) + (rawRoutineIncrementalDataStreamCredits ?? 0));
  const combinedQuantifiedConsumptionUsd = hasInvalidQuantities
    ? null
    : roundClean((totalMonthlyConsumptionValueUsd ?? 0) + (routineIncrementalDataStreamConsumptionUsd ?? 0));
  const combinedQuantifiedMarginalCashUsd =
    hasInvalidQuantities || marginalFactor === null
      ? null
      : roundClean((totalMonthlyMarginalCashUsd ?? 0) + (routineIncrementalDataStreamMarginalCashUsd ?? 0));

  const severityOrder = { 'P0 CRITICAL': 0, 'P1 HIGH': 1, 'P2 MEDIUM': 2, INFO: 3, NOT_EVALUATED: 4, PASS: 5 };
  findings.sort((a, b) => (severityOrder[a.severity] ?? 9) - (severityOrder[b.severity] ?? 9));

  const counts = {
    critical: findings.filter((f) => f.severity === 'P0 CRITICAL').length,
    high: findings.filter((f) => f.severity === 'P1 HIGH').length,
    medium: findings.filter((f) => f.severity === 'P2 MEDIUM').length,
    info: findings.filter((f) => f.severity === 'INFO').length,
    pass: findings.filter((f) => f.severity === 'PASS').length,
    notEvaluated: findings.filter((f) => f.severity === 'NOT_EVALUATED').length
  };

  const overallStatus = !hasCustomerWorkloads && isLocalOnly
    ? 'NO_CUSTOMER_WORKLOADS_IN_SCOPE'
    : 'COMPLETED';

  const evidenceBasis = isLocalOnly
    ? 'STATIC_METADATA_ONLY_NO_ORG_TELEMETRY'
    : 'READ_ONLY_ORG_METADATA_NO_BILLED_INVOICE';

  const allTrackedRateParams = [
    'usdPerCredit',
    'standardActionCredits',
    'promptActionCredits',
    'voiceActionCredits',
    'sandboxActionCredits',
    'registeredExternalSimpleActionCredits',
    'datastreamFullRefreshCreditsPerRun',
    'datastreamIncrementalCreditsPerRun',
    'data360TierModel',
    'data360UsdPerCredit',
    'marginalCashFactor'
  ];
  const appliedParameters = allTrackedRateParams.filter((p) => appliedRateCardParams.has(p));
  const notTriggeredInThisScan = allTrackedRateParams.filter((p) => !appliedRateCardParams.has(p));
  const rateCardUsage = {
    appliedParameters,
    notTriggeredInThisScan,
    dataStreamScheduleModel:
      'Monthly DataStream estimates use explicit schedule calendar runs/month (HOURLY=720, DAILY=30, WEEKLY=4, MONTHLY=1, NONE=0 scheduled + manual volume unknown); per-1,000-runs rate is reported separately.',
    manualOnDemandDataStreamCount,
    genericHeuristicNote:
      inv.aggressiveCalculatedInsights.length > 0
        ? 'Calculated Insights (CXIs) use a generic 240,000 cr/mo baseline independent of DataStream per-run parameters.'
        : appliedParameters.length === 0 && manualOnDemandDataStreamCount > 0
          ? 'Unscheduled NONE/MANUAL DataStream(s) have 0 scheduled runs/month and unknown manual volume; monthly totals are unquantified (per-1k-runs reference only).'
          : 'All quantified monthly vectors in this scan derive directly from appliedParameters and documented schedule frequencies.'
  };

  const topQuantificationStatus = hasInvalidQuantities
    ? 'INVALID_RATE_CARD_QUANTITIES'
    : hasAnyUnquantifiedWorkload && !hasAnyQuantifiedWorkload && manualOnDemandDataStreamCount > 0 && !hasUnknownScheduledDataStream
      ? 'SCHEDULED_ZERO_MANUAL_UNKNOWN'
      : hasAnyUnquantifiedWorkload && !hasAnyQuantifiedWorkload
        ? 'UNQUANTIFIED'
        : totalsPartial
          ? 'PARTIAL_SUBTOTAL'
          : 'QUANTIFIED';
  const topScheduledMonthlyCredits =
    hasInvalidQuantities || hasUnknownScheduledDataStream
      ? null
      : !hasAnyQuantifiedWorkload && manualOnDemandDataStreamCount > 0
        ? 0
        : combinedQuantifiedCredits;
  const topScheduledMonthlyConsumptionValueUsd =
    topScheduledMonthlyCredits === null
      ? null
      : !hasAnyQuantifiedWorkload && manualOnDemandDataStreamCount > 0
        ? 0
        : combinedQuantifiedConsumptionUsd;
  const topScheduledMonthlyMarginalCashUsd =
    topScheduledMonthlyCredits === null || marginalFactor === null
      ? null
      : !hasAnyQuantifiedWorkload && manualOnDemandDataStreamCount > 0
        ? 0
        : combinedQuantifiedMarginalCashUsd;
  const totalEstimateScope = totalsPartial
    ? 'PARTIAL_QUANTIFIED_SUBTOTAL_ONLY'
    : topQuantificationStatus === 'SCHEDULED_ZERO_MANUAL_UNKNOWN'
      ? 'SCHEDULED_ZERO_MANUAL_VOLUME_UNKNOWN'
      : topQuantificationStatus === 'UNQUANTIFIED'
        ? 'UNQUANTIFIED'
        : 'COMPLETE_MODELED_ESTIMATE';

  return {
    status: overallStatus,
    evidenceBasis,
    rateCardStatus: rateCard.rateCardStatus,
    rateCardUsage,
    quantificationStatus: topQuantificationStatus,
    totalEstimateScope,
    scheduledMonthlyCredits: topScheduledMonthlyCredits,
    scheduledMonthlyConsumptionValueUsd: topScheduledMonthlyConsumptionValueUsd,
    scheduledMonthlyMarginalCashUsd: topScheduledMonthlyMarginalCashUsd,
    routineIncrementalDataStreamCount,
    routineIncrementalDataStreamCredits,
    routineIncrementalDataStreamMarginalCashUsd,
    quantifiedSubtotalMonthlyCredits: totalsPartial ? combinedQuantifiedCredits : null,
    quantifiedSubtotalMonthlyConsumptionValueUsd: totalsPartial ? combinedQuantifiedConsumptionUsd : null,
    quantifiedSubtotalMonthlyMarginalCashUsd: totalsPartial ? combinedQuantifiedMarginalCashUsd : null,
    manualOnDemandDataStreamCount,
    unquantifiedDataStreamCount,
    totalsPartial,
    commitmentBasis: rateCard.commitmentBasis || 'UNSPECIFIED_ILLUSTRATIVE',
    marginalCashFactor: marginalFactor,
    estimateDisclaimer: estimateLabel,
    riskScore,
    riskTier,
    riskColor,
    estimatedMonthlyCredits: totalMonthlyCredits,
    estimatedMonthlyConsumptionValueUsd: totalMonthlyConsumptionValueUsd,
    estimatedMonthlyMarginalCashUsd: totalMonthlyMarginalCashUsd,
    estimatedMonthlyLeakUsd: totalMonthlyMarginalCashUsd,
    estimatedAnnualizedConsumptionValueUsd: totalAnnualConsumptionValueUsd,
    estimatedAnnualizedMarginalCashUsd: totalAnnualMarginalCashUsd,
    estimatedAnnualizedWasteUsd: totalAnnualMarginalCashUsd,
    runawayIncidentP95Usd: totalP95Usd,
    benchmarkPercentile: null,
    totalMonthlyCredits,
    totalMonthlyConsumptionValueUsd,
    totalMonthlyMarginalCashUsd,
    totalMonthlyUsd,
    totalAnnualConsumptionValueUsd,
    totalAnnualMarginalCashUsd,
    totalAnnualUsd,
    totalP95Usd,
    scoreBreakdown,
    counts,
    findings
  };
}

// ============================================================================
// SELF-CONTAINED EXECUTIVE HTML REPORT GENERATOR (ZERO EXTERNAL ASSETS)
// ============================================================================

function renderRiskGaugeSvg(score, tier, color, isNoData) {
  const radius = 66;
  const circumference = 2 * Math.PI * radius;
  const safeColor = escapeHtml(color || '#64748b');

  if (isNoData || score === null || score === undefined) {
    return `<svg viewBox="0 0 180 180" width="176" height="176" role="img" aria-label="No Data / Insufficient Evidence">
    <circle cx="90" cy="90" r="${radius}" fill="none" stroke="#e2e8f0" stroke-width="14" stroke-dasharray="6 6" />
    <text x="90" y="84" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="30" font-weight="800" fill="#64748b" style="font-variant-numeric:tabular-nums">N/A</text>
    <text x="90" y="106" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="10" font-weight="700" fill="#64748b">NO EVIDENCE</text>
    <rect x="28" y="118" width="124" height="22" rx="11" fill="#64748b" fill-opacity="0.14" />
    <text x="90" y="133" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="10" font-weight="800" fill="#475569">NO DATA</text>
  </svg>`;
  }

  const clamped = Math.max(0, Math.min(100, Number(score) || 0));
  const dashOffset = circumference * (1 - clamped / 100);
  const shortTier = String(tier || 'LOW').length > 14 ? 'NONE IN SCOPE' : String(tier || 'LOW');

  return `<svg viewBox="0 0 180 180" width="176" height="176" role="img" aria-label="FinOps Risk Score ${clamped} out of 100">
    <circle cx="90" cy="90" r="${radius}" fill="none" stroke="#e2e8f0" stroke-width="14" />
    <circle cx="90" cy="90" r="${radius}" fill="none" stroke="${safeColor}" stroke-width="14"
      stroke-linecap="round"
      stroke-dasharray="${circumference.toFixed(2)}"
      stroke-dashoffset="${dashOffset.toFixed(2)}"
      transform="rotate(-90 90 90)" />
    <text x="90" y="84" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="38" font-weight="800" fill="#0f172a" style="font-variant-numeric:tabular-nums">${clamped}</text>
    <text x="90" y="106" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="11" font-weight="700" fill="#64748b">OF 100 RISK</text>
    <rect x="34" y="118" width="112" height="22" rx="11" fill="${safeColor}" fill-opacity="0.14" />
    <text x="90" y="133" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="10" font-weight="800" fill="${safeColor}">${escapeHtml(shortTier)}</text>
  </svg>`;
}

function renderExposureBarsSvg(findings, isNoData) {
  if (isNoData) {
    return `<svg viewBox="0 0 640 90" width="100%" height="90" role="img" aria-label="No Data / Insufficient Evidence">
      <rect x="0" y="12" width="640" height="64" rx="10" fill="#f1f5f9" stroke="#cbd5e1" />
      <text x="320" y="50" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="13" font-weight="700" fill="#475569">NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found</text>
    </svg>`;
  }

  const active = findings.filter(
    (f) =>
      (typeof f.monthlyConsumptionValueUsd === 'number' && f.monthlyConsumptionValueUsd > 0) ||
      (typeof f.monthlyUsd === 'number' && f.monthlyUsd > 0)
  );
  if (active.length === 0) {
    const hasWithheld = findings.some((f) => f.status === 'DETECTED' && f.monthlyCredits === null);
    if (hasWithheld) {
      return `<svg viewBox="0 0 640 90" width="100%" height="90" role="img" aria-label="Amounts withheld due to invalid rate card quantities">
      <rect x="0" y="12" width="640" height="64" rx="10" fill="#fffbeb" stroke="#fde68a" />
      <text x="320" y="50" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="13" font-weight="700" fill="#92400e">Amounts Withheld (N/A) — Invalid Rate Card Quantities Supplied</text>
    </svg>`;
    }
    return `<svg viewBox="0 0 640 90" width="100%" height="90" role="img" aria-label="Zero modeled credit leaks in scanned scope">
      <rect x="0" y="12" width="640" height="64" rx="10" fill="#f0fdf4" stroke="#bbf7d0" />
      <text x="320" y="50" text-anchor="middle" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="14" font-weight="700" fill="#166534">Zero Modeled Customer Credit Leak Exposure Detected in Scanned Scope</text>
    </svg>`;
  }

  const metricVal = (f) => Number(f.monthlyConsumptionValueUsd ?? f.monthlyUsd ?? 0);
  const maxUsd = Math.max(...active.map(metricVal), 1);
  const rowH = 42;
  const height = active.length * rowH + 16;
  const barX = 215;
  const barMaxW = 265;
  const valueX = barX + barMaxW + 12;

  const rows = active
    .map((f, idx) => {
      const val = metricVal(f);
      const rawCashVal = f.monthlyMarginalCashUsd !== undefined ? f.monthlyMarginalCashUsd : f.monthlyUsd;
      const y = 12 + idx * rowH;
      const w = Math.max(8, Math.round((val / maxUsd) * barMaxW));
      const fill =
        f.severity === 'P0 CRITICAL' ? '#dc2626' : f.severity === 'P1 HIGH' ? '#ea580c' : '#d97706';
      const label = f.category.length > 30 ? f.category.slice(0, 29) + '...' : f.category;
      const displayLabel =
        rawCashVal === null
          ? `N/A cash / ${formatUsd(val)} val`
          : Number(rawCashVal) !== val
            ? `${formatUsd(rawCashVal)} cash / ${formatUsd(val)} val`
            : `${formatUsd(val)}/mo`;
      return `
      <g>
        <text x="0" y="${y + 18}" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="12" font-weight="600" fill="#1e293b">${escapeHtml(label)}</text>
        <rect x="${barX}" y="${y + 4}" width="${barMaxW}" height="20" rx="6" fill="#f1f5f9" />
        <rect x="${barX}" y="${y + 4}" width="${w}" height="20" rx="6" fill="${fill}" />
        <text x="${valueX}" y="${y + 18}" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Salesforce Sans', 'Segoe UI', system-ui, sans-serif" font-size="11" font-weight="700" fill="#0f172a" style="font-variant-numeric:tabular-nums">${escapeHtml(displayLabel)}</text>
      </g>`;
    })
    .join('');

  return `<svg viewBox="0 0 640 ${height}" width="100%" height="${height}" role="img" aria-label="Modeled Monthly USD Exposure by Leak Vector">${rows}</svg>`;
}

function generateHtmlReport(inventory, analysis, rateCard, meta) {
  const isNoData = analysis.evidenceBasis === 'INSUFFICIENT_EVIDENCE';
  const isSyntheticDemo = analysis.evidenceBasis === 'SYNTHETIC_DEMO_ILLUSTRATIVE';

  const sevBadgeClass = (sev) => {
    if (sev === 'P0 CRITICAL') return 'badge-critical';
    if (sev === 'P1 HIGH') return 'badge-high';
    if (sev === 'P2 MEDIUM') return 'badge-medium';
    if (sev === 'PASS') return 'badge-pass';
    return 'badge-info';
  };

  const bannerHtml = isNoData
    ? `<div class="alert-banner alert-nodata">
        <strong>NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found.</strong>
        Status: <code>${escapeHtml(analysis.status)}</code>. No risk score, credit burn, USD exposure, or benchmark percentile is computed without parseable Salesforce metadata or org telemetry.
      </div>`
    : isSyntheticDemo
      ? `<div class="alert-banner alert-demo">
          <strong>SYNTHETIC_DEMO_ILLUSTRATIVE — Deterministic Sample Dataset (Not Live Customer Org Data).</strong>
          All counts and USD figures below are illustrative modeled values at public Salesforce list rates (<code>${escapeHtml(analysis.rateCardStatus)}</code>), loaded from <code>samples/shared-demo-snapshot.json</code>.
        </div>`
      : `<div class="alert-banner alert-estimate">
          <strong>${escapeHtml(analysis.estimateDisclaimer)}</strong> &bull;
          Evidence Basis: <code>${escapeHtml(analysis.evidenceBasis)}</code> &bull;
          Rate Card: <code>${escapeHtml(analysis.rateCardStatus)}</code>
        </div>`;

  const findingRows = analysis.findings
    .map((f) => {
      const comps = Array.isArray(f.components) ? f.components : [];
      const compList = comps
        .slice(0, 6)
        .map((item) => `<li><code>${escapeHtml(item)}</code></li>`)
        .join('');
      const extraCount = comps.length > 6 ? `<li class="muted">+ ${comps.length - 6} additional component(s)</li>` : '';
      const consVal = f.monthlyConsumptionValueUsd !== undefined ? f.monthlyConsumptionValueUsd : f.monthlyUsd;
      const cashVal = f.monthlyMarginalCashUsd !== undefined ? f.monthlyMarginalCashUsd : f.monthlyUsd;
      const usdCell =
        consVal === null || consVal === undefined
          ? `<div class="usd-val muted">N/A</div>
             <div class="credits-val muted">${escapeHtml(f.status || 'NOT_EVALUATED')}</div>
             <div class="p95-val muted">Not modeled</div>`
          : cashVal === null || cashVal === undefined
            ? `<div class="usd-val muted">N/A <span class="per-mo">cash (factor missing)</span></div>
               <div class="credits-val">Consumption Value: ${escapeHtml(formatUsd(consVal))}/mo (${escapeHtml(formatNumber(f.monthlyCredits))} Flex Cr/mo)</div>
               <div class="p95-val muted">Supply contractual marginalCashFactor in [0, 1]</div>`
            : `<div class="usd-val">${escapeHtml(formatUsd(cashVal))}<span class="per-mo">/mo cash</span></div>
             <div class="credits-val">Consumption Value: ${escapeHtml(formatUsd(consVal))}/mo (${escapeHtml(formatNumber(f.monthlyCredits))} Flex Cr/mo)</div>
             ${
               f.p95Usd && f.p95Usd > 0
                 ? `<div class="p95-val">Stress P95: ${escapeHtml(formatUsd(f.p95Usd))}</div>`
                 : cashVal === 0 && consVal > 0
                   ? '<div class="p95-val muted">Prepaid pool absorbed (USD 0 marginal cash)</div>'
                   : '<div class="p95-val muted">Baseline healthy</div>'
             }`;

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
          <td class="num-col">${usdCell}</td>
          <td class="remediation-col">${escapeHtml(f.remediation)}</td>
        </tr>`;
    })
    .join('\n');

  const breakdownBars = analysis.scoreBreakdown
    .map((b) => {
      if (b.points === null || b.points === undefined) {
        return `
        <div class="bd-row">
          <div class="bd-head">
            <span>${escapeHtml(b.label)}</span>
            <strong>N/A / ${b.max} pts</strong>
          </div>
          <div class="bd-track"><div class="bd-fill" style="width:0%;background:#94a3b8"></div></div>
        </div>`;
      }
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

  const kpiScoreValue = isNoData ? 'N/A' : `${analysis.riskScore} / 100`;
  const kpiScoreClass = isNoData ? '' : analysis.riskScore >= 75 ? 'danger' : analysis.riskScore >= 50 ? 'warn' : analysis.riskScore === 0 ? 'healthy' : '';
  const monthlyConsumptionVal =
    analysis.totalMonthlyConsumptionValueUsd !== undefined
      ? analysis.totalMonthlyConsumptionValueUsd
      : analysis.totalMonthlyUsd;
  const monthlyMarginalCash =
    analysis.totalMonthlyMarginalCashUsd !== undefined
      ? analysis.totalMonthlyMarginalCashUsd
      : analysis.totalMonthlyUsd;
  const kpiMonthlyValue = isNoData
    ? 'N/A'
    : analysis.quantificationStatus === 'SCHEDULED_ZERO_MANUAL_UNKNOWN'
      ? 'N/A (0 Scheduled / Manual Unknown)'
      : analysis.totalMonthlyCredits === null
        ? 'N/A (Unquantified)'
        : monthlyMarginalCash === null
          ? 'N/A (Uncertain)'
          : formatUsd(monthlyMarginalCash);
  const kpiMonthlySub = isNoData
    ? 'No data — 0 parseable metadata files'
    : analysis.quantificationStatus === 'SCHEDULED_ZERO_MANUAL_UNKNOWN'
      ? '0 scheduled runs/month (scheduled USD 0.00); manual/on-demand trigger volume is UNKNOWN (unquantified)'
      : analysis.totalMonthlyCredits === null
        ? 'Unquantified (missing/unrecognized refreshMode or invalid rate quantities — NOT verified USD 0)'
        : monthlyMarginalCash === null
          ? `Marginal Cash requires contractual factor (${rateCard.commitmentBasis}) | Consumption Valuation: ${formatUsd(monthlyConsumptionVal)}/mo (${formatNumber(analysis.totalMonthlyCredits)} Flex Cr/mo)`
          : `${analysis.totalsPartial ? 'Partial Subtotal (excludes unquantified/manual stream(s)) | ' : ''}Marginal Cash (${rateCard.commitmentBasis || 'ILLUSTRATIVE'}) | Consumption Valuation: ${formatUsd(monthlyConsumptionVal)}/mo (${formatNumber(analysis.totalMonthlyCredits)} Flex Cr/mo)`;
  const kpiP95Value = isNoData || analysis.totalP95Usd === null ? 'N/A' : formatUsd(analysis.totalP95Usd);
  const kpiP95Sub = isNoData
    ? 'Not evaluated (insufficient evidence)'
    : 'Illustrative 30-day uncapped stress scenario (not audited spend)';
  const kpiFindingsValue = isNoData
    ? `${analysis.counts.notEvaluated} NOT EVALUATED`
    : `${analysis.counts.critical} P0 &bull; ${analysis.counts.high} P1`;
  const kpiFindingsSub = isNoData
    ? '0 P0 &bull; 0 P1 &bull; 0 Passed'
    : `${analysis.counts.medium} Medium &bull; ${analysis.counts.info} Info &bull; ${analysis.counts.pass} Passed`;

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Salesforce Agentforce &amp; Data 360 — Credit Leak Audit Report</title>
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
      --critical: #dc2626;
      --critical-bg: #fef2f2;
      --high: #ea580c;
      --high-bg: #fff7ed;
      --medium: #b45309;
      --medium-bg: #fffbeb;
      --pass: #15803d;
      --pass-bg: #f0fdf4;
      --info: #334155;
      --info-bg: #f1f5f9;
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
    .container { max-width: 1180px; margin: 0 auto; }
    .hero-top { display: flex; justify-content: space-between; align-items: flex-start; flex-wrap: wrap; gap: 16px; }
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
    .hero h1 { margin: 12px 0 6px; font-size: 28px; font-weight: 800; letter-spacing: -0.02em; }
    .hero-sub { margin: 0; color: #cbd5e1; font-size: 14px; }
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
    main { padding: 28px 24px 48px; }
    .alert-banner {
      border-radius: 12px;
      padding: 14px 18px;
      margin-bottom: 20px;
      font-size: 13px;
      border: 1px solid var(--border);
    }
    .alert-nodata { background: #f1f5f9; border-color: #94a3b8; color: #0f172a; }
    .alert-demo { background: #fffbeb; border-color: #f59e0b; color: #78350f; }
    .alert-estimate { background: #f0f9ff; border-color: #7dd3fc; color: #0c4a6e; }
    .kpi-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 16px; margin-bottom: 24px; }
    .kpi-card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 18px 20px;
      box-shadow: 0 1px 3px rgba(15, 23, 42, 0.04);
    }
    .kpi-label { font-size: 12px; font-weight: 700; text-transform: uppercase; letter-spacing: 0.04em; color: var(--slate-500); }
    .kpi-value { margin-top: 6px; font-size: 26px; font-weight: 800; letter-spacing: -0.02em; font-variant-numeric: tabular-nums; color: var(--slate-900); }
    .kpi-value.danger { color: var(--critical); }
    .kpi-value.warn { color: var(--high); }
    .kpi-value.healthy { color: var(--pass); }
    .kpi-sub { margin-top: 4px; font-size: 12px; color: var(--slate-600); }
    .two-col { display: grid; grid-template-columns: 360px 1fr; gap: 20px; margin-bottom: 24px; }
    .card {
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 22px;
      box-shadow: 0 1px 3px rgba(15, 23, 42, 0.04);
      margin-bottom: 22px;
    }
    .two-col .card { margin-bottom: 0; }
    .card h2 { margin: 0 0 14px; font-size: 17px; font-weight: 800; color: var(--slate-900); }
    .gauge-wrap { display: flex; flex-direction: column; align-items: center; margin-bottom: 14px; }
    .bd-row { margin-bottom: 10px; }
    .bd-head { display: flex; justify-content: space-between; font-size: 12px; color: var(--slate-700); margin-bottom: 4px; }
    .bd-head strong { font-variant-numeric: tabular-nums; }
    .bd-track { height: 7px; background: #e2e8f0; border-radius: 999px; overflow: hidden; }
    .bd-fill { height: 100%; border-radius: 999px; }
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
    table { width: 100%; border-collapse: collapse; font-size: 13px; }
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
    tbody td { padding: 14px 12px; border-bottom: 1px solid var(--border); vertical-align: top; }
    tbody tr:last-child td { border-bottom: none; }
    .sev-cell { display: flex; flex-direction: column; gap: 6px; min-width: 116px; }
    .badge { display: inline-block; padding: 4px 8px; border-radius: 6px; font-size: 11px; font-weight: 800; text-align: center; letter-spacing: 0.03em; }
    .badge-critical { background: var(--critical-bg); color: var(--critical); border: 1px solid #fecaca; }
    .badge-high { background: var(--high-bg); color: var(--high); border: 1px solid #fed7aa; }
    .badge-medium { background: var(--medium-bg); color: var(--medium); border: 1px solid #fde68a; }
    .badge-pass { background: var(--pass-bg); color: var(--pass); border: 1px solid #bbf7d0; }
    .badge-info { background: var(--info-bg); color: var(--info); border: 1px solid #cbd5e1; }
    .finding-id { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 11px; color: var(--slate-500); }
    .finding-title { font-weight: 700; font-size: 14px; color: var(--slate-900); margin-bottom: 3px; }
    .finding-cat { font-size: 11px; font-weight: 700; text-transform: uppercase; color: var(--accent); margin-bottom: 6px; }
    .finding-evidence { margin: 0 0 8px; color: var(--slate-600); font-size: 12.5px; }
    .comp-list { margin: 0; padding-left: 16px; font-size: 12px; color: var(--slate-700); }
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
    .num-col { min-width: 145px; white-space: nowrap; font-variant-numeric: tabular-nums; }
    .usd-val { font-size: 15px; font-weight: 800; color: var(--slate-900); }
    .per-mo { font-size: 11px; font-weight: 600; color: var(--slate-500); }
    .credits-val { font-size: 11.5px; color: var(--slate-600); margin-top: 2px; }
    .p95-val { font-size: 11.5px; font-weight: 700; color: var(--critical); margin-top: 4px; }
    .muted { color: var(--slate-500) !important; font-weight: 500 !important; }
    .remediation-col { min-width: 220px; font-size: 12.5px; color: var(--slate-700); }
    .plan-grid { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 16px; }
    .plan-col { background: #f8fafc; border: 1px solid var(--border); border-radius: 12px; padding: 16px; }
    .plan-tag { display: inline-block; font-size: 11px; font-weight: 800; text-transform: uppercase; letter-spacing: 0.04em; padding: 3px 8px; border-radius: 999px; margin-bottom: 8px; }
    .tag-now { background: #dcfce7; color: #166534; }
    .tag-sprint { background: #e0f2fe; color: #075985; }
    .tag-guard { background: #ede9fe; color: #5b21b6; }
    .plan-col h3 { margin: 0 0 10px; font-size: 14px; font-weight: 800; }
    .plan-col ol { margin: 0; padding-left: 18px; font-size: 12.5px; color: var(--slate-700); }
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
    .MeterWard-callout h3 { margin: 0 0 6px; font-size: 15px; color: #0c4a6e; }
    .MeterWard-callout p { margin: 0; font-size: 12.5px; color: var(--slate-700); max-width: 780px; }
    .MeterWard-pill { background: #0f172a; color: #f8fafc; padding: 10px 16px; border-radius: 9px; font-size: 12px; font-weight: 700; white-space: nowrap; }
    .notes-box { margin-top: 16px; padding: 12px 16px; background: #f8fafc; border-left: 3px solid var(--accent); font-size: 12px; color: var(--slate-600); }
    .notes-box ul { margin: 6px 0 0; padding-left: 18px; }
    footer { text-align: center; font-size: 11.5px; color: var(--slate-500); padding-top: 12px; border-top: 1px solid var(--border); }
    .table-wrap { width: 100%; overflow-x: auto; -webkit-overflow-scrolling: touch; }
    svg { max-width: 100%; height: auto; }
    @media (max-width: 960px) {
      .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .two-col { grid-template-columns: 1fr; }
      .plan-grid { grid-template-columns: 1fr; }
    }
    @media (max-width: 600px) {
      .kpi-grid { grid-template-columns: 1fr; }
      .MeterWard-pill { white-space: normal; }
    }
    @page { margin: 12mm; }
    @media print {
      body { background: #ffffff; }
      .hero, .badge, .bd-fill, .plan-tag, .pill-zero, .MeterWard-callout, .MeterWard-pill, thead th {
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
          <span class="pill-zero">ZERO-EGRESS LOCAL CLI &bull; 0 OUTBOUND HTTP CALLS &bull; READ-ONLY SCAN</span>
          <h1>Salesforce Agentforce &amp; Data 360 Credit Leak Audit</h1>
          <p class="hero-sub">FinOps Diagnostic &amp; Mitigation Plan — Generated by <code>sf-credit-leak-scanner.mjs</code> v${escapeHtml(VERSION)} (MIT CLI License — see <code>LICENSE-MIT-CLI.txt</code>)</p>
        </div>
      </div>
      <div class="meta-strip">
        <div><strong>Target:</strong> ${escapeHtml(inventory.targetLabel)}</div>
        <div><strong>Mode:</strong> ${escapeHtml(inventory.sourceType)}</div>
        <div><strong>Status:</strong> ${escapeHtml(analysis.status)}</div>
        <div><strong>Generated (UTC):</strong> ${escapeHtml(meta.timestampUtc)}</div>
        <div><strong>Integrity SHA-256:</strong> <code>${escapeHtml(meta.fingerprint)}</code></div>
      </div>
    </div>
  </header>

  <main class="container">
    ${bannerHtml}
    <section class="kpi-grid">
      <div class="kpi-card">
        <div class="kpi-label">FinOps Risk Score</div>
        <div class="kpi-value ${kpiScoreClass}">${escapeHtml(kpiScoreValue)}</div>
        <div class="kpi-sub">Status: <strong>${escapeHtml(analysis.riskTier)}</strong></div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Modeled Monthly Exposure</div>
        <div class="kpi-value ${!isNoData && analysis.totalMonthlyUsd > 0 ? 'danger' : !isNoData ? 'healthy' : ''}">${escapeHtml(kpiMonthlyValue)}</div>
        <div class="kpi-sub">${escapeHtml(kpiMonthlySub)}</div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Stress Incident P95</div>
        <div class="kpi-value ${!isNoData && analysis.totalP95Usd > 0 ? 'warn' : !isNoData ? 'healthy' : ''}">${escapeHtml(kpiP95Value)}</div>
        <div class="kpi-sub">${escapeHtml(kpiP95Sub)}</div>
      </div>
      <div class="kpi-card">
        <div class="kpi-label">Findings Summary</div>
        <div class="kpi-value">${kpiFindingsValue}</div>
        <div class="kpi-sub">${kpiFindingsSub}</div>
      </div>
    </section>

    <section class="two-col">
      <div class="card">
        <h2>Risk Score Breakdown</h2>
        <div class="gauge-wrap">
          ${renderRiskGaugeSvg(analysis.riskScore, analysis.riskTier, analysis.riskColor, isNoData)}
        </div>
        ${breakdownBars}
      </div>

      <div class="card">
        <h2>Modeled Monthly USD Exposure by Vector</h2>
        ${renderExposureBarsSvg(analysis.findings, isNoData)}
        <div class="rate-box">
          <strong>Rate Card Calibration (${escapeHtml(rateCard.rateCardStatus)} — Effective ${escapeHtml(rateCard.effectiveDate || 'N/A')}${rateCard.expiresAt ? `, Expires ${escapeHtml(rateCard.expiresAt)}` : ''}):</strong>
          USD ${escapeHtml(formatNumber(rateCard.packPriceUsd))} per ${escapeHtml(formatNumber(rateCard.packSizeCredits))} Flex Credits (<strong>USD ${escapeHtml(Number(rateCard.usdPerCredit).toFixed(4))} / credit</strong>) &bull;
          Commitment Basis: <strong>${escapeHtml(rateCard.commitmentBasis || 'UNSPECIFIED_ILLUSTRATIVE')}</strong> (Marginal Cash Factor: <strong>${escapeHtml(rateCard.marginalCashFactor === null ? 'UNSPECIFIED / INVALID' : String(rateCard.marginalCashFactor))}</strong>) &bull;
          Data 360 Tier: <strong>${escapeHtml(rateCard.data360TierModel || 'UNSPECIFIED_ILLUSTRATIVE')}</strong> (USD ${escapeHtml(Number(rateCard.data360UsdPerCredit ?? rateCard.usdPerCredit).toFixed(4))}/cr) &bull;
          Standard Agentforce Action = <strong>${escapeHtml(String(rateCard.standardActionCredits))} credits</strong> (prod) / <strong>${escapeHtml(String(rateCard.sandboxActionCredits))} credits</strong> (sandbox) &bull;
          Prompt Action = <strong>${escapeHtml(String(rateCard.promptActionCredits ?? rateCard.standardActionCredits))} credits</strong> &bull;
          DataStream Full Refresh / Incremental = <strong>${escapeHtml(String(rateCard.datastreamFullRefreshCreditsPerRun ?? 180))} / ${escapeHtml(String(rateCard.datastreamIncrementalCreditsPerRun ?? 10))} cr/run</strong> &bull;
          Applicable Voice Action = <strong>${escapeHtml(String(rateCard.voiceActionCredits))} credits</strong> (or per-minute depending on plan) &bull;
          Registered External Simple Agent = <strong>${escapeHtml(String(rateCard.registeredExternalSimpleActionCredits))} credits</strong> where applicable.${analysis.rateCardUsage ? `<br /><span>Applied in this scan: <code>${escapeHtml((analysis.rateCardUsage.appliedParameters || []).join(', ') || 'none')}</code> &bull; Not triggered in this scan: <code>${escapeHtml((analysis.rateCardUsage.notTriggeredInThisScan || []).join(', ') || 'none')}</code>.</span>` : ''}
          High invocation frequency is NOT proven wasted spend; reconcile all estimates against <code>TenantEnrichedUsageEvent__dll</code> and your contracted Order Form.
        </div>
        ${notesHtml}
      </div>
    </section>

    <section class="card">
      <h2>Prioritized Findings</h2>
      <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Priority</th>
            <th>Finding, Root Cause &amp; Affected Metadata</th>
            <th>Modeled Exposure</th>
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
      <h2>FinOps Mitigation Plan</h2>
      <div class="plan-grid">
        <div class="plan-col">
          <span class="plan-tag tag-now">Phase 1 &bull; Native Configuration (USD 0)</span>
          <h3>Establish Visibility First</h3>
          <ol>
            <li><strong>Enable Digital Wallet Alerts:</strong> Activate 50%, 75%, and 90% Consumption Threshold Alert Flows and verify an active <em>Default Workflow User</em>.</li>
            <li><strong>Map Usage Telemetry DLO:</strong> Add <code>TenantEnrichedUsageEvent__dll</code> to your Data Space to enable granular usage reconciliation.</li>
            <li><strong>Audit High-Frequency Data 360 Schedules:</strong> Switch eligible <code>FULL_REFRESH</code> Data Streams to Incremental and verify downstream activation of hourly CXIs.</li>
            <li><strong>Review Sandbox Consumption:</strong> Confirm how sandbox/scratch actions draw from your contracted pool and mock LLM calls in automated QA suites.</li>
          </ol>
        </div>

        <div class="plan-col">
          <span class="plan-tag tag-sprint">Phase 2 &bull; Architecture Hygiene</span>
          <h3>Reduce Unfiltered Fan-Out</h3>
          <ol>
            <li><strong>Refactor Flow Loops:</strong> Remove <code>&lt;actionCalls&gt;</code> and DML inside Flow <code>&lt;loops&gt;</code>; bulkify inputs into single Invocable Apex calls.</li>
            <li><strong>Add Entry Filters &amp; Recursion Guards:</strong> Enforce Entry Criteria / <code>ISCHANGED</code> guards on Record-Triggered Flows and static <code>Set&lt;Id&gt;</code> guards on after-update Triggers.</li>
            <li><strong>Add Pre-Deploy CI/CD Gate:</strong> Run <code>cicd-credit-diff.mjs</code> in advisory mode first on every Pull Request before promoting Flows, Triggers, or GenAiFunctions.</li>
            <li><strong>Reconcile Against Contracted Rates:</strong> Supply <code>--rate-card</code> with Order Form net pricing and reconcile against closed Salesforce invoices.</li>
          </ol>
        </div>

        <div class="plan-col">
          <span class="plan-tag tag-guard">Phase 3 &bull; Per-Resource Guardrails</span>
          <h3>Validate Before Enforcing</h3>
          <ol>
            <li><strong>Start in Observe-Only Mode:</strong> Instrument individual actions with per-resource budget checks in non-blocking Observe-Only mode first.</li>
            <li><strong>Verify Authorized Control Paths:</strong> Test emergency deactivation, rollback, and permission separation in an isolated Sandbox before enabling automated enforcement.</li>
            <li><strong>Reconcile Chargeback Exports:</strong> Match allocated plus unattributed credits against measured org usage before ERP import.</li>
          </ol>
        </div>
      </div>

      <div class="MeterWard-callout">
        <div>
          <h3>MeterWard FinOps Guard (Salesforce 2GP — Separate Proprietary License)</h3>
          <p>
            This CLI scanner is open-source under <code>LICENSE-MIT-CLI.txt</code>. For on-platform Salesforce per-agent budget tracking, Observe-Only guardrails, CI/CD credit-diff workflows, and FOCUS-aligned estimated allocation exports with 0 outbound HTTP callouts in the Apex/LWC core (AppExchange Security Review scope pending), evaluate <strong>MeterWard FinOps Guard</strong> in a Sandbox first.
          </p>
        </div>
        <div class="MeterWard-pill">MeterWard CLI v${escapeHtml(VERSION)} &bull; MIT</div>
      </div>
    </section>

    <footer>
      Generated locally on ${escapeHtml(meta.hostOs)} using <code>sf-credit-leak-scanner.mjs</code> v${escapeHtml(VERSION)} (MIT License — CLI utilities only) &bull;
      Zero outbound HTTP calls executed &bull; Zero DML executed &bull; Audit Fingerprint: <code>${escapeHtml(meta.fingerprint)}</code>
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
      console.log(`${c.yellow}Tip: Run "node sf-credit-leak-scanner.mjs --demo" to inspect the synthetic illustrative sample dataset.${c.reset}\n`);
    }
    return;
  }

  console.log(`\n${c.bold}${c.cyan}=== Salesforce Credit Leak Scanner v${VERSION} (Zero-Egress | MIT CLI) ===${c.reset}`);
  console.log(`${c.dim}Guarantee: 0 outbound HTTP calls | 0 DML operations | 100% local execution${c.reset}\n`);

  let rateCard = loadRateCard(opts.rateCardPath);
  let inventory;
  let analysis;

  if (opts.demo) {
    const steps = [
      'Loading canonical synthetic demo snapshot (samples/shared-demo-snapshot.json)...',
      'Inspecting per-resource BotVersion & GenAiPlannerBundle guardrail coverage...',
      'Evaluating Flows, Apex Triggers & Queueables for Unfiltered DML-to-AI Fan-Out Risk...',
      'Auditing Data 360 Data Streams & Calculated Insights schedules...',
      'Summarizing SYNTHETIC_DEMO_ILLUSTRATIVE diagnostic output...'
    ];
    for (let i = 0; i < steps.length; i += 1) {
      console.log(`${c.blue}[${i + 1}/5]${c.reset} ${steps[i]}`);
      if (!opts.noDelay) await sleep(340);
    }
    const demoData = loadSharedDemoSnapshot();
    inventory = demoData.inventory;
    analysis = demoData.analysis;
    rateCard = demoData.rateCard;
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
    analysis = analyzeInventory(inventory, rateCard);
  }

  const timestampUtc = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  const fingerprint = crypto
    .createHash('sha256')
    .update(
      JSON.stringify({
        target: inventory.targetLabel,
        status: analysis.status,
        score: analysis.riskScore,
        findings: analysis.findings.map((f) => `${f.id}:${f.severity}:${f.status}`)
      })
    )
    .digest('hex')
    .slice(0, 16);

  const meta = {
    timestampUtc,
    fingerprint,
    hostOs: `${os.platform()} ${os.release()} / Node ${process.version}`
  };

  const outPath = path.resolve(opts.outFile);
  const html = generateHtmlReport(inventory, analysis, rateCard, meta);
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, html, 'utf8');

  if (opts.jsonFile) {
    const jsonPath = path.resolve(opts.jsonFile);
    fs.mkdirSync(path.dirname(jsonPath), { recursive: true });
    const jsonPayload = {
      version: VERSION,
      status: analysis.status,
      evidenceBasis: analysis.evidenceBasis,
      rateCardStatus: analysis.rateCardStatus,
      data360TierModel: rateCard.data360TierModel || 'UNSPECIFIED_ILLUSTRATIVE',
      commitmentBasis: analysis.commitmentBasis ?? rateCard.commitmentBasis ?? 'UNSPECIFIED_ILLUSTRATIVE',
      marginalCashFactor:
        analysis.marginalCashFactor !== undefined
          ? analysis.marginalCashFactor
          : rateCard.marginalCashFactor !== undefined
            ? rateCard.marginalCashFactor
            : 1.0,
      riskScore: analysis.riskScore,
      quantificationStatus: analysis.quantificationStatus ?? null,
      totalEstimateScope: analysis.totalEstimateScope ?? null,
      scheduledMonthlyCredits: analysis.scheduledMonthlyCredits ?? null,
      scheduledMonthlyConsumptionValueUsd: analysis.scheduledMonthlyConsumptionValueUsd ?? null,
      scheduledMonthlyMarginalCashUsd: analysis.scheduledMonthlyMarginalCashUsd ?? null,
      routineIncrementalDataStreamCount: analysis.routineIncrementalDataStreamCount ?? 0,
      routineIncrementalDataStreamCredits: analysis.routineIncrementalDataStreamCredits ?? 0,
      quantifiedSubtotalMonthlyCredits: analysis.quantifiedSubtotalMonthlyCredits ?? null,
      quantifiedSubtotalMonthlyConsumptionValueUsd: analysis.quantifiedSubtotalMonthlyConsumptionValueUsd ?? null,
      quantifiedSubtotalMonthlyMarginalCashUsd: analysis.quantifiedSubtotalMonthlyMarginalCashUsd ?? null,
      manualOnDemandDataStreamCount: analysis.manualOnDemandDataStreamCount ?? 0,
      unquantifiedDataStreamCount: analysis.unquantifiedDataStreamCount ?? 0,
      totalsPartial: Boolean(analysis.totalsPartial),
      estimatedMonthlyCredits: analysis.estimatedMonthlyCredits,
      estimatedMonthlyConsumptionValueUsd:
        analysis.estimatedMonthlyConsumptionValueUsd !== undefined
          ? analysis.estimatedMonthlyConsumptionValueUsd
          : analysis.estimatedMonthlyLeakUsd,
      estimatedMonthlyMarginalCashUsd:
        analysis.estimatedMonthlyMarginalCashUsd !== undefined
          ? analysis.estimatedMonthlyMarginalCashUsd
          : analysis.estimatedMonthlyLeakUsd,
      estimatedMonthlyLeakUsd: analysis.estimatedMonthlyLeakUsd,
      estimatedAnnualizedConsumptionValueUsd:
        analysis.estimatedAnnualizedConsumptionValueUsd !== undefined
          ? analysis.estimatedAnnualizedConsumptionValueUsd
          : analysis.estimatedAnnualizedWasteUsd,
      estimatedAnnualizedMarginalCashUsd:
        analysis.estimatedAnnualizedMarginalCashUsd !== undefined
          ? analysis.estimatedAnnualizedMarginalCashUsd
          : analysis.estimatedAnnualizedWasteUsd,
      estimatedAnnualizedWasteUsd: analysis.estimatedAnnualizedWasteUsd,
      runawayIncidentP95Usd: analysis.runawayIncidentP95Usd,
      benchmarkPercentile: analysis.benchmarkPercentile,
      meta,
      rateCard,
      inventory,
      analysis
    };
    fs.writeFileSync(jsonPath, JSON.stringify(jsonPayload, null, 2), 'utf8');
  }

  // Executive CLI Summary
  const isNoData = analysis.evidenceBasis === 'INSUFFICIENT_EVIDENCE';
  console.log(`\n${c.bold}--- AUDIT SUMMARY ---${c.reset}`);
  console.log(`Target:                  ${inventory.targetLabel}`);
  console.log(`Status / Evidence Basis: ${analysis.status} (${analysis.evidenceBasis})`);
  console.log(`Rate Card Status:        ${analysis.rateCardStatus}`);

  if (isNoData) {
    console.log(`${c.yellow}${c.bold}NO DATA / INSUFFICIENT EVIDENCE — 0 parseable Salesforce metadata files found${c.reset}`);
    console.log(`FinOps Risk Score:       N/A (null)`);
    console.log(`Modeled Monthly Leak:    N/A (null)`);
    console.log(`Annualized Exposure:     N/A (null)`);
    console.log(`Runaway Incident P95:    N/A (null)`);
    console.log(`Findings:                ${analysis.counts.notEvaluated} NOT_EVALUATED\n`);
  } else {
    const scoreTone = analysis.riskScore >= 75 ? c.red : analysis.riskScore >= 50 ? c.yellow : c.green;
    if (analysis.evidenceBasis === 'SYNTHETIC_DEMO_ILLUSTRATIVE') {
      console.log(`${c.yellow}${c.bold}NOTICE: SYNTHETIC_DEMO_ILLUSTRATIVE — Not Live Customer Org Data${c.reset}`);
    }
    console.log(`FinOps Risk Score:       ${scoreTone}${c.bold}${analysis.riskScore} / 100 (${analysis.riskTier})${c.reset}`);
    const consoleConsumptionUsd =
      analysis.totalMonthlyConsumptionValueUsd !== undefined
        ? analysis.totalMonthlyConsumptionValueUsd
        : analysis.totalMonthlyUsd;
    const consoleMarginalUsd =
      analysis.totalMonthlyMarginalCashUsd !== undefined
        ? analysis.totalMonthlyMarginalCashUsd
        : analysis.totalMonthlyUsd;
    const factorLabel =
      rateCard.marginalCashFactor === null ? 'UNSPECIFIED/INVALID (null)' : String(rateCard.marginalCashFactor ?? 1);
    console.log(
      `Consumption Valuation:   ${formatUsd(consoleConsumptionUsd)}/mo (${formatNumber(analysis.totalMonthlyCredits)} Flex Credits/mo — ${analysis.estimateDisclaimer})`
    );
    console.log(
      `Marginal Cash Impact:    ${consoleMarginalUsd === null ? c.yellow : consoleMarginalUsd > 0 ? c.red : c.green}${c.bold}${consoleMarginalUsd === null ? 'N/A (null — supply contractual factor)' : formatUsd(consoleMarginalUsd) + '/mo'}${c.reset} (commitmentBasis: ${rateCard.commitmentBasis || 'ILLUSTRATIVE'}, factor: ${factorLabel})`
    );
    console.log(
      `Annualized Marginal USD: ${analysis.totalAnnualUsd === null ? 'N/A (null)' : formatUsd(analysis.totalAnnualUsd) + '/yr'}`
    );
    console.log(`Stress Incident P95:     ${c.yellow}${formatUsd(analysis.totalP95Usd)}${c.reset}`);
    console.log(
      `Findings:                ${analysis.counts.critical} P0 Critical | ${analysis.counts.high} P1 High | ${analysis.counts.medium} P2 Medium | ${analysis.counts.info} Info | ${analysis.counts.pass} Passed\n`
    );
  }

  for (const f of analysis.findings) {
    const badgeColor =
      f.severity === 'P0 CRITICAL'
        ? c.red
        : f.severity === 'P1 HIGH'
          ? c.yellow
          : f.severity === 'PASS'
            ? c.green
            : c.cyan;
    console.log(`  ${badgeColor}[${f.severity}]${c.reset} ${f.id} — ${f.title}`);
    if (typeof f.monthlyUsd === 'number' && f.monthlyUsd > 0) {
      console.log(
        `      ${c.dim}Modeled Exposure: ${formatUsd(f.monthlyUsd)}/mo (${formatNumber(f.monthlyCredits)} credits) | Stress P95: ${formatUsd(f.p95Usd)} [${f.estimateBasis}]${c.reset}`
      );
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
