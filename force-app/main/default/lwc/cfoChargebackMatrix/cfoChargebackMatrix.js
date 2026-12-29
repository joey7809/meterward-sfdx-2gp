import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getChargebackMatrix from '@salesforce/apex/FinOpsCommandController.getChargebackMatrix';
import exportChargebackCsv from '@salesforce/apex/FinOpsCommandController.exportChargebackCsv';
import runChargebackNow from '@salesforce/apex/FinOpsCommandController.runChargebackNow';

function getCurrentUtcPeriod() {
    const now = new Date();
    return `${now.getUTCFullYear()}-${String(now.getUTCMonth() + 1).padStart(2, '0')}`;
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
 * OWASP CSV Formula Injection Defense for NetSuite / SAP / Excel ERP Exports.
 */
function sanitizeCsvCell(value) {
    const raw = value === null || value === undefined ? '' : String(value);
    const neutralized = /^[=+\-@\t\r]/.test(raw) ? `'${raw}` : raw;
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

    get formattedUnitCostPer1kActions() {
        const actions = Number(this.matrix?.totalActions || 0);
        const cost = Number(this.matrix?.totalAllocatedCostUsd || 0);
        if (actions <= 0) return 'USD 0.00 / 1k';
        return `${formatUsd((cost / actions) * 1000)} / 1k`;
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
        return formatNumber(this.matrix?.totalActions, 0);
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
        return this.matrix?.recommendedContractModel || 'FLEX_PAYGO';
    }

    get recommendedBadgeText() {
        return `RECOMMENDED: ${this.recommendedModelLabel}`;
    }

    get pricingModels() {
        const rec = String(this.matrix?.recommendedContractModel || '').toUpperCase();
        const flexAnnual = rec.includes('COMMIT') && this.matrix?.flexCommitAnnualUsd !== undefined
            ? this.matrix.flexCommitAnnualUsd
            : this.matrix?.flexPayGoAnnualUsd;
        const models = [
            {
                id: 'flex',
                testId: 'model-flex',
                keyMatch: 'FLEX',
                name: rec.includes('COMMIT') ? 'Flex Credits Commit Pack (-10%)' : 'Flex Credits Pay-As-You-Go',
                annualUsd: flexAnnual,
                notes: 'USD 500 per 100k credits (USD 0.005/credit). Optimal for variable or low-mid volume with MeterWard hard caps.'
            },
            {
                id: 'profile',
                testId: 'model-profile',
                keyMatch: 'PROFILE',
                name: 'Per-Seat Profile Pricing (UE+)',
                annualUsd: this.matrix?.profilePricingAnnualUsd,
                notes: 'Flat annual per-seat Agentforce licensing tier for steady high-volume internal workloads.'
            },
            {
                id: 'aela',
                testId: 'model-aela',
                keyMatch: 'AELA',
                name: 'Salesforce AELA Threshold',
                annualUsd: this.matrix?.aelaThresholdAnnualUsd,
                notes: 'Enterprise all-you-can-eat agreement threshold; requires renewal true-up audit protection.'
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
                row.departmentCostCenter || row.departmentName || row.costCenter || `Department ${index + 1}`;
            const actions = Number(row.actionCount ?? row.totalActions ?? 0);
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
            return {
                key: row.id || `${department}-${index}`,
                department,
                actions,
                credits,
                costUsd,
                budgetUsd,
                varianceUsd,
                sharePct,
                formattedActions: formatNumber(actions, 0),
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

    buildClientFocusCsv() {
        const header = [
            'BillingPeriod',
            'DepartmentCostCenter',
            'ActionCount',
            'FlexCredits',
            'AllocatedCostUSD',
            'BudgetUSD',
            'VarianceUSD',
            'CostSharePct',
            'RecommendedContractModel'
        ];
        const lines = [header.map(sanitizeCsvCell).join(',')];
        for (const row of this.filteredRows) {
            lines.push(
                [
                    this.selectedBillingPeriod,
                    row.department,
                    row.actions,
                    row.credits,
                    row.costUsd.toFixed(2),
                    row.budgetUsd.toFixed(2),
                    row.varianceUsd.toFixed(2),
                    row.sharePct.toFixed(2),
                    this.recommendedModelLabel
                ]
                    .map(sanitizeCsvCell)
                    .join(',')
            );
        }
        return lines.join('\r\n');
    }

    triggerFileDownload(filename, content, mimeType) {
        const anchor = document.createElement('a');
        if (typeof Blob !== 'undefined' && typeof URL !== 'undefined' && typeof URL.createObjectURL === 'function') {
            const blob = new Blob([content], { type: `${mimeType};charset=utf-8;` });
            const objectUrl = URL.createObjectURL(blob);
            anchor.href = objectUrl;
            anchor.download = filename;
            anchor.click();
            if (typeof URL.revokeObjectURL === 'function') {
                setTimeout(() => URL.revokeObjectURL(objectUrl), 100);
            }
            return;
        }
        anchor.href = `data:${mimeType};charset=utf-8,${encodeURIComponent(content)}`;
        anchor.download = filename;
        anchor.click();
    }

    async handleExportCsv() {
        this.isProcessing = true;
        this.errorMessage = '';
        try {
            let csvContent = this.matrix?.focusCsvContent || '';
            if (!csvContent) {
                csvContent = await exportChargebackCsv({ billingPeriod: this.selectedBillingPeriod });
            }
            if (!csvContent || !csvContent.trim()) {
                csvContent = this.buildClientFocusCsv();
            }
            const fileName = `finops-chargeback-${this.selectedBillingPeriod}-netsuite-sap.csv`;
            this.triggerFileDownload(fileName, csvContent, 'text/csv');

            this.dispatchEvent(
                new CustomEvent('csvexported', {
                    detail: {
                        fileName,
                        billingPeriod: this.selectedBillingPeriod,
                        rowCount: this.filteredRows.length
                    }
                })
            );
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Accounting CSV Exported',
                    message: `Downloaded ${fileName} (NetSuite / SAP FOCUS 1.0 compatible).`,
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
