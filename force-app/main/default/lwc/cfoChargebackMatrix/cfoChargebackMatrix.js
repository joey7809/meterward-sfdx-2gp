import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getChargebackMatrix from '@salesforce/apex/FinOpsCommandController.getChargebackMatrix';
import exportChargebackCsv from '@salesforce/apex/FinOpsCommandController.exportChargebackCsv';
import runChargebackNow from '@salesforce/apex/FinOpsCommandController.runChargebackNow';

const EXPORT_DISCLAIMER =
    'Estimated Allocation CSV (FOCUS-Aligned — Reconcile Against Invoice Before ERP Import)';

const FOCUS_CSV_COLUMNS = [
    'BillingPeriodStart',
    'BillingPeriodEnd',
    'ChargeCategory',
    'SubAccountName',
    'BusinessUnit',
    'ResourceName',
    'ConsumedQuantity',
    'ConsumedUnit',
    'BilledCost',
    'BudgetUSD',
    'VarianceUSD',
    'BillingCurrency',
    'ContractRecommendation',
    'FlexAnnualUSD',
    'ProfileAnnualUSD',
    'AELAFloorUSD'
];

function getCurrentUtcPeriod() {
    const now = new Date();
    return `${now.getUTCFullYear()}-${String(now.getUTCMonth() + 1).padStart(2, '0')}`;
}

function parsePeriodParts(period) {
    const match = /^(\d{4})-(\d{2})$/.exec(String(period || '').trim());
    if (match) {
        return { year: Number(match[1]), monthIndex: Number(match[2]) - 1 };
    }
    const now = new Date();
    return { year: now.getUTCFullYear(), monthIndex: now.getUTCMonth() };
}

function formatUtcMonthStart(year, monthIndex) {
    const dt = new Date(Date.UTC(year, monthIndex, 1));
    return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-01T00:00:00Z`;
}

function formatBillingPeriodStartUtc(period) {
    const { year, monthIndex } = parsePeriodParts(period);
    return formatUtcMonthStart(year, monthIndex);
}

function formatBillingPeriodEndUtc(period) {
    const { year, monthIndex } = parsePeriodParts(period);
    return formatUtcMonthStart(year, monthIndex + 1);
}

function buildRecentPeriodOptions(anchorPeriod) {
    const now = new Date();
    const options = [];
    const seen = new Set();
    for (let offset = 0; offset < 6; offset += 1) {
        const dt = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - offset, 1));
        const ym = `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}`;
        options.push({ label: offset === 0 ? `${ym} (Current)` : ym, value: ym });
        seen.add(ym);
    }
    if (anchorPeriod && !seen.has(anchorPeriod)) {
        options.unshift({ label: `${anchorPeriod} (Selected)`, value: anchorPeriod });
    }
    return options;
}

function formatNumber(val, decimals = 0) {
    const num = Number(val);
    if (!Number.isFinite(num)) return '0';
    return num.toLocaleString('en-US', {
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals
    });
}

function formatUsd(val) {
    const num = Number(val || 0);
    const prefix = num < 0 ? '-USD ' : 'USD ';
    return `${prefix}${formatNumber(Math.abs(num), 2)}`;
}

/**
 * OWASP CSV Formula Injection Defense for Estimated Allocation Exports.
 */
function sanitizeCsvCell(value) {
    const raw = value === null || value === undefined ? '' : String(value).replace(/[\r\n]/g, ' ');
    const neutralized = /^[=+\-@\t]/.test(raw) ? `'${raw}` : raw;
    return `"${neutralized.replace(/"/g, '""')}"`;
}

function extractError(error) {
    if (!error) return 'Unexpected error retrieving CFO Chargeback data.';
    if (error.body && typeof error.body.message === 'string') return error.body.message;
    if (typeof error.message === 'string') return error.message;
    return 'Unable to load chargeback data. Verify FinOps_Guard_Auditor permission set.';
}

export default class CfoChargebackMatrix extends LightningElement {
    @api defaultBillingPeriod = '';

    selectedBillingPeriod = getCurrentUtcPeriod();
    searchTerm = '';
    matrix;
    errorMessage = '';
    isLoading = true;
    isProcessing = false;
    wiredMatrixResult;

    connectedCallback() {
        if (this.defaultBillingPeriod && /^\d{4}-\d{2}$/.test(this.defaultBillingPeriod.trim())) {
            this.selectedBillingPeriod = this.defaultBillingPeriod.trim();
        }
    }

    @wire(getChargebackMatrix, { billingPeriod: '$selectedBillingPeriod' })
    wiredMatrix(result) {
        this.wiredMatrixResult = result;
        const { data, error } = result;
        if (data) {
            this.matrix = data;
            this.errorMessage = '';
            this.isLoading = false;
        } else if (error) {
            this.matrix = undefined;
            this.errorMessage = extractError(error);
            this.isLoading = false;
        }
    }

    get periodOptions() {
        return buildRecentPeriodOptions(this.selectedBillingPeriod);
    }

    get exportDisclaimerText() {
        return this.matrix?.exportDisclaimer || EXPORT_DISCLAIMER;
    }

    get comparisonBasisLabel() {
        return this.matrix?.comparisonBasis || 'ILLUSTRATIVE_ESTIMATE';
    }

    get modelAssumptionsSummary() {
        return (
            this.matrix?.modelAssumptionsSummary ||
            'ILLUSTRATIVE_ESTIMATE — Configurable modeling assumptions only; confirm executed Order Form pricing before contracting.'
        );
    }

    get hasUnattributedSpend() {
        return (
            Number(this.matrix?.totalUnattributedCredits || 0) > 0 ||
            Number(this.matrix?.totalUnattributedUsd || 0) > 0
        );
    }

    get formattedUnattributedSummary() {
        const cr = formatNumber(this.matrix?.totalUnattributedCredits, 0);
        const usd = formatUsd(this.matrix?.totalUnattributedUsd);
        return `${cr} Flex Credits (${usd}) lacked Department Cost Center metadata and are aggregated under UNATTRIBUTED (never coerced to zero).`;
    }

    get hasEstimatedFallbackSpend() {
        const stats = this.actionCoverageStats;
        return (
            stats.hasEstimatedFallbackRows ||
            stats.hasUnverifiedLegacyRows ||
            Number(this.matrix?.estimatedFallbackCostUsd || 0) > 0
        );
    }

    get formattedEstimatedFallbackSummary() {
        const stats = this.actionCoverageStats;
        if (stats.hasUnverifiedLegacyRows && !stats.hasEstimatedFallbackRows) {
            const unitCostScopeNote =
                stats.measuredRowCount > 0
                    ? 'unit cost for the legacy portion is N/A and excluded from the measured DLO unit cost'
                    : 'measured unit cost is N/A';
            return `${formatUsd(stats.unverifiedLegacyCostUsd)} originates from pre-upgrade snapshots with blank Allocation_Source__c (UNVERIFIED_LEGACY — recalculate chargeback to separate confirmed DLO telemetry from pre-execution estimates; ${unitCostScopeNote}).`;
        }
        const estUsd =
            stats.hasEstimatedFallbackRows
                ? stats.estimatedFallbackCostUsd
                : Number(this.matrix?.estimatedFallbackCostUsd || 0);
        const attempts =
            stats.estimatedAttemptCount > 0
                ? stats.estimatedAttemptCount
                : Number(this.matrix?.totalEstimatedAttempts || 0);
        const attemptPhrase =
            attempts > 0 ? ` across ${formatNumber(attempts, 0)} pre-execution guardrail decision attempt(s)` : '';
        const legacyAddendum = stats.hasUnverifiedLegacyRows
            ? ` An additional ${formatUsd(stats.unverifiedLegacyCostUsd)} originates from UNVERIFIED_LEGACY snapshots (recalculate required; unit cost for legacy rows is N/A).`
            : '';
        return `${formatUsd(estUsd)} estimated${attemptPhrase} without confirmed Data 360 DLO telemetry (origin: ESTIMATED_DECISION_ATTEMPT — NOT confirmed billed executions; measured unit cost excludes unconfirmed attempts).${legacyAddendum}`;
    }

    get actionCoverageStats() {
        const rows = this.normalizedRows;
        if (rows.length > 0) {
            let measuredActions = 0;
            let measuredCostUsd = 0;
            let measuredRowCount = 0;
            let unmeasuredRowCount = 0;
            let estimatedAttemptCount = 0;
            let estimatedFallbackCostUsd = 0;
            let unverifiedLegacyCostUsd = 0;
            let hasEstimatedFallbackRows = false;
            let hasUnverifiedLegacyRows = false;
            let hasAnyNonNullActions = false;
            let hasIncompleteBreakdown = false;
            for (const row of rows) {
                if (row.isEstimatedAttemptOnly || row.isUnverifiedLegacy) {
                    if (row.isEstimatedAttemptOnly) {
                        hasEstimatedFallbackRows = true;
                        estimatedFallbackCostUsd += row.costUsd;
                        if (row.estimatedAttemptCount !== null && row.estimatedAttemptCount > 0) {
                            estimatedAttemptCount += row.estimatedAttemptCount;
                        }
                    } else {
                        hasUnverifiedLegacyRows = true;
                        unverifiedLegacyCostUsd += row.costUsd;
                    }
                    unmeasuredRowCount +=
                        row.unmeasuredActionRows !== null && row.unmeasuredActionRows > 0
                            ? row.unmeasuredActionRows
                            : 1;
                    continue;
                }
                if (row.actions !== null && Number.isFinite(row.actions)) {
                    hasAnyNonNullActions = true;
                    if (row.actions > 0) {
                        measuredActions += row.actions;
                    }
                }
                if (row.hasRowCoverageBreakdown) {
                    const mRows = row.measuredActionRows || 0;
                    const uRows = row.unmeasuredActionRows || 0;
                    measuredRowCount += mRows;
                    unmeasuredRowCount += uRows;
                    if (row.measuredActionsCostUsd !== null) {
                        measuredCostUsd += row.measuredActionsCostUsd;
                    } else if (mRows > 0 && uRows === 0) {
                        measuredCostUsd += row.costUsd;
                    } else if (mRows > 0 && uRows > 0) {
                        hasIncompleteBreakdown = true;
                    }
                } else if (row.actions !== null && Number.isFinite(row.actions) && row.actions > 0) {
                    measuredCostUsd += row.costUsd;
                    measuredRowCount += 1;
                } else {
                    unmeasuredRowCount += 1;
                }
            }
            const totalRows = measuredRowCount + unmeasuredRowCount;
            return {
                totalRows,
                measuredRowCount,
                unmeasuredRowCount,
                hasAnyNonNullActions,
                hasIncompleteBreakdown,
                measuredActions,
                measuredCostUsd,
                estimatedAttemptCount,
                estimatedFallbackCostUsd,
                unverifiedLegacyCostUsd,
                hasEstimatedFallbackRows,
                hasUnverifiedLegacyRows
            };
        }
        const matrixSource = String(this.matrix?.allocationSource || '').toUpperCase();
        const isMatrixEstimatedOnly = matrixSource === 'ESTIMATED_DECISION_ATTEMPT';
        const isMatrixLegacyOnly = matrixSource === 'UNVERIFIED_LEGACY';
        const isMatrixUnconfirmed = isMatrixEstimatedOnly || isMatrixLegacyOnly;
        const rawActions = isMatrixUnconfirmed ? null : this.matrix?.totalActions;
        const hasAnyNonNullActions =
            rawActions !== null &&
            rawActions !== undefined &&
            rawActions !== '' &&
            Number.isFinite(Number(rawActions));
        const measuredActions = hasAnyNonNullActions ? Number(rawActions) : 0;
        const hasDtoCounts =
            this.matrix?.measuredActionRowCount !== undefined ||
            this.matrix?.unmeasuredActionRowCount !== undefined;
        const measuredRowCount = isMatrixUnconfirmed
            ? 0
            : hasDtoCounts
              ? Number(this.matrix?.measuredActionRowCount || 0)
              : measuredActions > 0
                ? 1
                : 0;
        const unmeasuredRowCount = hasDtoCounts ? Number(this.matrix?.unmeasuredActionRowCount || 0) : 0;
        const hasExplicitMeasuredCost =
            this.matrix?.measuredActionsCostUsd !== null &&
            this.matrix?.measuredActionsCostUsd !== undefined &&
            Number.isFinite(Number(this.matrix.measuredActionsCostUsd));
        const hasIncompleteBreakdown = unmeasuredRowCount > 0 && measuredRowCount > 0 && !hasExplicitMeasuredCost;
        const measuredCostUsd = isMatrixUnconfirmed
            ? 0
            : hasExplicitMeasuredCost
              ? Number(this.matrix.measuredActionsCostUsd)
              : Number(this.matrix?.totalAllocatedCostUsd || 0);
        const estimatedAttemptCount = Number(this.matrix?.totalEstimatedAttempts || 0);
        const estimatedFallbackCostUsd = Number(this.matrix?.estimatedFallbackCostUsd || 0);
        const unverifiedLegacyCostUsd = isMatrixLegacyOnly ? Number(this.matrix?.totalAllocatedCostUsd || 0) : 0;
        return {
            totalRows: measuredRowCount + unmeasuredRowCount,
            measuredRowCount,
            unmeasuredRowCount,
            hasAnyNonNullActions,
            hasIncompleteBreakdown,
            measuredActions,
            measuredCostUsd,
            estimatedAttemptCount,
            estimatedFallbackCostUsd,
            unverifiedLegacyCostUsd,
            hasEstimatedFallbackRows: isMatrixEstimatedOnly || estimatedFallbackCostUsd > 0 || estimatedAttemptCount > 0,
            hasUnverifiedLegacyRows: isMatrixLegacyOnly
        };
    }

    get formattedUnitCostPer1kActions() {
        const stats = this.actionCoverageStats;
        if (!stats.hasAnyNonNullActions || stats.measuredActions <= 0 || stats.hasIncompleteBreakdown) {
            return 'N/A';
        }
        const unitCost = `${formatUsd((stats.measuredCostUsd / stats.measuredActions) * 1000)} / 1k`;
        if (stats.unmeasuredRowCount > 0 && stats.totalRows > 0) {
            return `${unitCost} (partial: ${stats.measuredRowCount}/${stats.totalRows} rows measured)`;
        }
        return unitCost;
    }

    get isBusy() {
        return this.isLoading || this.isProcessing;
    }

    get exportDisabled() {
        return this.isBusy || !this.matrix;
    }

    get formattedTotalAllocatedUsd() {
        return formatUsd(this.matrix?.totalAllocatedCostUsd);
    }

    get formattedTotalCredits() {
        return formatNumber(this.matrix?.totalFlexCredits, 0);
    }

    get formattedTotalActions() {
        const stats = this.actionCoverageStats;
        if (!stats.hasAnyNonNullActions) {
            if (stats.estimatedAttemptCount > 0) {
                return `N/A (${formatNumber(stats.estimatedAttemptCount, 0)} est. attempts — unconfirmed)`;
            }
            return 'N/A';
        }
        const base = formatNumber(stats.measuredActions, 0);
        if (stats.unmeasuredRowCount > 0 && stats.measuredRowCount > 0 && stats.totalRows > 0) {
            return `${base} (partial: ${stats.measuredRowCount}/${stats.totalRows} rows)`;
        }
        return base;
    }

    get formattedTotalBudgetUsd() {
        return formatUsd(this.matrix?.totalBudgetUsd);
    }

    get formattedTotalVarianceUsd() {
        const variance = Number(this.matrix?.totalVarianceUsd || 0);
        const sign = variance > 0 ? '+' : '';
        return `${sign}${formatUsd(variance)}`;
    }

    get totalVarianceClass() {
        const variance = Number(this.matrix?.totalVarianceUsd || 0);
        if (variance > 0) return 'fgd-metric-value fgd-tone-danger slds-m-top_x-small';
        return 'fgd-metric-value fgd-tone-healthy slds-m-top_x-small';
    }

    get varianceStatusCaption() {
        const variance = Number(this.matrix?.totalVarianceUsd || 0);
        return variance > 0 ? 'Over budget (overage risk)' : 'Within approved budget';
    }

    get formattedEstimatedSavingsUsd() {
        return formatUsd(this.matrix?.estimatedAnnualSavingsUsd);
    }

    get recommendedModelLabel() {
        return this.matrix?.recommendedContractModel || 'FLEX_CREDITS_PAYGO';
    }

    get recommendedBadgeText() {
        return `${this.comparisonBasisLabel}: ${this.recommendedModelLabel}`;
    }

    get pricingModels() {
        const rec = String(this.matrix?.recommendedContractModel || '').toUpperCase();
        const flexAnnual =
            rec.includes('COMMIT') && this.matrix?.flexCommitAnnualUsd !== undefined
                ? this.matrix.flexCommitAnnualUsd
                : this.matrix?.flexPayGoAnnualUsd;
        const models = [
            {
                id: 'flex',
                testId: 'model-flex',
                keyMatch: 'FLEX',
                name: rec.includes('COMMIT') ? 'Flex Credits Commit Pack (Illustrative)' : 'Flex Credits PayGo (Illustrative)',
                annualUsd: flexAnnual,
                notes: 'Illustrative list assumption (USD 0.005/credit). Confirm actual Order Form tier, commit volume, and marginal rate.'
            },
            {
                id: 'profile',
                testId: 'model-profile',
                keyMatch: 'PROFILE',
                name: 'Per-Seat Profile Pricing (Illustrative)',
                annualUsd: this.matrix?.profilePricingAnnualUsd,
                notes: 'Illustrative per-seat licensing benchmark using configurable seat count and per-seat rate assumptions.'
            },
            {
                id: 'aela',
                testId: 'model-aela',
                keyMatch: 'AELA',
                name: 'Enterprise AELA Floor (Illustrative)',
                annualUsd: this.matrix?.aelaThresholdAnnualUsd,
                notes: 'Illustrative enterprise agreement threshold; actual AELA terms and renewal true-ups vary by contract.'
            }
        ];

        return models.map((m) => {
            const isRecommended = rec.includes(m.keyMatch);
            return {
                ...m,
                isRecommended,
                formattedAnnualUsd: `${formatUsd(m.annualUsd)} / yr`,
                cardClass: isRecommended
                    ? 'fgd-model-card fgd-model-recommended slds-p-around_small'
                    : 'fgd-model-card slds-p-around_small'
            };
        });
    }

    get normalizedRows() {
        const rawRows = this.matrix?.rows;
        if (!Array.isArray(rawRows)) return [];
        const totalCost = Number(this.matrix?.totalAllocatedCostUsd || 0);
        return rawRows.map((row, index) => {
            const department =
                row.departmentCostCenter || row.departmentName || row.costCenter || 'UNATTRIBUTED';
            const businessUnit = row.businessUnit || (department === 'UNATTRIBUTED' ? 'Unattributed (Pending Allocation)' : 'Enterprise Platform');
            const botApiName = row.botApiName || 'GENERAL_PLATFORM';
            const allocationSource = String(row.allocationSource || 'TELEMETRY_DLO').toUpperCase();
            const isEstimatedAttemptOnly = allocationSource === 'ESTIMATED_DECISION_ATTEMPT';
            const isUnverifiedLegacy = allocationSource === 'UNVERIFIED_LEGACY';
            const isUnconfirmedSource = isEstimatedAttemptOnly || isUnverifiedLegacy;
            const estimatedAttemptCount =
                row.estimatedAttemptCount !== null &&
                row.estimatedAttemptCount !== undefined &&
                row.estimatedAttemptCount !== '' &&
                Number.isFinite(Number(row.estimatedAttemptCount))
                    ? Number(row.estimatedAttemptCount)
                    : null;
            const rawActions = isUnconfirmedSource ? null : (row.actionCount ?? row.totalActions);
            const hasMeasuredActions = rawActions !== null && rawActions !== undefined && rawActions !== '';
            const actions = hasMeasuredActions ? Number(rawActions) : null;
            const hasMeasuredRowsField =
                row.measuredActionRows !== null && row.measuredActionRows !== undefined && row.measuredActionRows !== '';
            const hasUnmeasuredRowsField =
                row.unmeasuredActionRows !== null &&
                row.unmeasuredActionRows !== undefined &&
                row.unmeasuredActionRows !== '';
            const hasRowCoverageBreakdown = hasMeasuredRowsField || hasUnmeasuredRowsField;
            const measuredActionRows = isUnconfirmedSource
                ? 0
                : hasMeasuredRowsField
                  ? Number(row.measuredActionRows)
                  : null;
            const unmeasuredActionRows = hasUnmeasuredRowsField ? Number(row.unmeasuredActionRows) : null;
            const measuredActionsCostUsd = isUnconfirmedSource
                ? 0
                : row.measuredActionsCostUsd !== null &&
                    row.measuredActionsCostUsd !== undefined &&
                    row.measuredActionsCostUsd !== '' &&
                    Number.isFinite(Number(row.measuredActionsCostUsd))
                  ? Number(row.measuredActionsCostUsd)
                  : null;
            const credits = Number(row.totalFlexCredits ?? row.flexCredits ?? row.totalCredits ?? 0);
            const costUsd = Number(row.allocatedCostUsd ?? row.usdCost ?? 0);
            const budgetUsd = Number(row.budgetUsd ?? 0);
            const varianceUsd = Number(row.varianceUsd ?? costUsd - budgetUsd);
            const sharePct =
                row.costSharePct !== undefined
                    ? Number(row.costSharePct)
                    : totalCost > 0
                      ? (costUsd / totalCost) * 100
                      : 0;
            const totalUnderlyingRows = (measuredActionRows || 0) + (unmeasuredActionRows || 0);
            const formattedActions = isEstimatedAttemptOnly
                ? estimatedAttemptCount !== null && estimatedAttemptCount > 0
                    ? `N/A (${formatNumber(estimatedAttemptCount, 0)} est. attempts)`
                    : 'N/A (est. attempts only)'
                : isUnverifiedLegacy
                  ? 'N/A (legacy — recalculate)'
                  : actions === null
                    ? 'N/A'
                    : hasRowCoverageBreakdown &&
                        (measuredActionRows || 0) > 0 &&
                        (unmeasuredActionRows || 0) > 0 &&
                        totalUnderlyingRows > 0
                      ? `${formatNumber(actions, 0)} (partial: ${measuredActionRows}/${totalUnderlyingRows} rows)`
                      : formatNumber(actions, 0);
            return {
                key: row.id || `${department}-${index}`,
                department,
                businessUnit,
                botApiName,
                allocationSource,
                isEstimatedAttemptOnly,
                isUnverifiedLegacy,
                showSourceSubtitle: isUnconfirmedSource,
                sourceLabel: isEstimatedAttemptOnly
                    ? 'Est. Decision Attempt (No DLO)'
                    : isUnverifiedLegacy
                      ? 'Unverified Legacy Snapshot (Recalculate)'
                      : 'Confirmed DLO Telemetry',
                estimatedAttemptCount,
                actions,
                hasRowCoverageBreakdown,
                measuredActionRows,
                unmeasuredActionRows,
                measuredActionsCostUsd,
                credits,
                costUsd,
                budgetUsd,
                varianceUsd,
                sharePct,
                flexAnnualUsd: Number(row.flexAnnualUsd ?? this.matrix?.flexPayGoAnnualUsd ?? 0),
                profileAnnualUsd: Number(row.profileAnnualUsd ?? this.matrix?.profilePricingAnnualUsd ?? 0),
                aelaFloorUsd: Number(row.aelaFloorUsd ?? this.matrix?.aelaThresholdAnnualUsd ?? 0),
                recommendedContractModel: row.recommendedContractModel || this.recommendedModelLabel,
                formattedActions,
                formattedCredits: formatNumber(credits, 0),
                formattedCostUsd: formatUsd(costUsd),
                formattedBudgetUsd: formatUsd(budgetUsd),
                formattedVarianceUsd: `${varianceUsd > 0 ? '+' : ''}${formatUsd(varianceUsd)}`,
                formattedSharePct: `${formatNumber(sharePct, 1)}%`,
                varianceClass: varianceUsd > 0 ? 'fgd-tone-danger' : 'fgd-tone-healthy'
            };
        });
    }

    get filteredRows() {
        const needle = (this.searchTerm || '').trim().toLowerCase();
        if (!needle) return this.normalizedRows;
        return this.normalizedRows.filter((r) => r.department.toLowerCase().includes(needle));
    }

    get hasRows() {
        return this.filteredRows.length > 0;
    }

    handlePeriodChange(event) {
        const nextPeriod = event.detail.value;
        if (!nextPeriod || nextPeriod === this.selectedBillingPeriod) {
            return;
        }
        this.selectedBillingPeriod = nextPeriod;
        this.isLoading = true;
    }

    handleSearchChange(event) {
        this.searchTerm = event.detail.value;
    }

    async handleRecalculate() {
        this.isProcessing = true;
        this.errorMessage = '';
        try {
            await runChargebackNow({ billingPeriod: this.selectedBillingPeriod });
            if (this.wiredMatrixResult) {
                await refreshApex(this.wiredMatrixResult);
            }
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Chargeback Job Queued',
                    message: `Asynchronous chargeback allocation queued for ${this.selectedBillingPeriod}. Refresh shortly for updated rows.`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Recalculation Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isProcessing = false;
        }
    }

    /**
     * MW-19: Unified 16-column FOCUS 1.0 aligned Estimated Allocation CSV matching
     * CfoChargebackModelHelper.generateFocusCsv(...) identically (including exclusive BillingPeriodEnd).
     */
    buildClientFocusCsv() {
        const periodStartUtc =
            this.matrix?.billingPeriodStart || formatBillingPeriodStartUtc(this.selectedBillingPeriod);
        const periodEndUtc =
            this.matrix?.billingPeriodEnd || formatBillingPeriodEndUtc(this.selectedBillingPeriod);
        const lines = [FOCUS_CSV_COLUMNS.join(',')];
        for (const row of this.filteredRows) {
            lines.push(
                [
                    sanitizeCsvCell(periodStartUtc),
                    sanitizeCsvCell(periodEndUtc),
                    sanitizeCsvCell('Usage'),
                    sanitizeCsvCell(row.department),
                    sanitizeCsvCell(row.businessUnit),
                    sanitizeCsvCell(row.botApiName),
                    row.credits.toFixed(4),
                    sanitizeCsvCell('FlexCredits'),
                    row.costUsd.toFixed(2),
                    row.budgetUsd.toFixed(2),
                    row.varianceUsd.toFixed(2),
                    sanitizeCsvCell('USD'),
                    sanitizeCsvCell(row.recommendedContractModel),
                    row.flexAnnualUsd.toFixed(2),
                    row.profileAnnualUsd.toFixed(2),
                    row.aelaFloorUsd.toFixed(2)
                ].join(',')
            );
        }
        return lines.join('\n');
    }

    /**
     * MW-22: Strictly uses LWS-allowlisted MIME types WITHOUT ";charset=..." parameters.
     */
    triggerFileDownload(filename, content, mimeType) {
        const anchor = document.createElement('a');
        if (typeof Blob !== 'undefined' && typeof URL !== 'undefined' && typeof URL.createObjectURL === 'function') {
            const blob = new Blob([content], { type: mimeType });
            const objectUrl = URL.createObjectURL(blob);
            anchor.href = objectUrl;
            anchor.download = filename;
            anchor.click();
            if (typeof URL.revokeObjectURL === 'function') {
                setTimeout(() => URL.revokeObjectURL(objectUrl), 100);
            }
            return;
        }
        anchor.href = `data:${mimeType},${encodeURIComponent(content)}`;
        anchor.download = filename;
        anchor.click();
    }

    /**
     * MW-19: Counts actual data rows written into the exported CSV string (excluding header line).
     */
    countExportedDataRows(csvText) {
        if (!csvText || !csvText.trim()) {
            return 0;
        }
        const nonEmptyLines = csvText
            .replace(/\r\n/g, '\n')
            .split('\n')
            .filter((line) => line.trim().length > 0);
        return Math.max(0, nonEmptyLines.length - 1);
    }

    async handleExportCsv() {
        this.isProcessing = true;
        this.errorMessage = '';
        try {
            const activeFilter = (this.searchTerm || '').trim();
            let csvContent = '';
            // MW-19: When a department filter is active, strictly export the filtered rows so
            // file content and announced row count ALWAYS match (never exporting unfiltered server CSV).
            if (activeFilter) {
                csvContent = this.buildClientFocusCsv();
            } else {
                csvContent = this.matrix?.focusCsvContent || '';
                if (!csvContent) {
                    csvContent = await exportChargebackCsv({ billingPeriod: this.selectedBillingPeriod });
                }
                if (!csvContent || !csvContent.trim()) {
                    csvContent = this.buildClientFocusCsv();
                }
            }

            const exportedRowCount = this.countExportedDataRows(csvContent);
            const fileName = `meterward-estimated-allocation-${this.selectedBillingPeriod}-focus.csv`;
            this.triggerFileDownload(fileName, csvContent, 'text/plain');

            this.dispatchEvent(
                new CustomEvent('csvexported', {
                    detail: {
                        fileName,
                        billingPeriod: this.selectedBillingPeriod,
                        rowCount: exportedRowCount,
                        isFiltered: Boolean(activeFilter)
                    }
                })
            );
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Estimated Allocation CSV Exported',
                    message: `Downloaded ${fileName} (${exportedRowCount} row(s)). ${this.exportDisclaimerText}.`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'CSV Export Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isProcessing = false;
        }
    }
}
