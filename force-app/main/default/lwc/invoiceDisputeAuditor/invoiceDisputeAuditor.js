import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getInvoiceDiscrepancies from '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies';
import runInvoiceReconciliation from '@salesforce/apex/FinOpsCommandController.runInvoiceReconciliation';
import generateDisputeEvidencePacket from '@salesforce/apex/FinOpsCommandController.generateDisputeEvidencePacket';

const INTEGRITY_DIGEST_LABEL =
    'Payload Integrity Digest (SHA-256) — Verifies Export Consistency Only, Not Billing Authenticity';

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

const SEVERITY_OPTIONS = [
    { label: 'All Severities', value: 'ALL' },
    { label: 'Critical', value: 'CRITICAL' },
    { label: 'High', value: 'HIGH' },
    { label: 'Medium', value: 'MEDIUM' },
    { label: 'Low', value: 'LOW' }
];

function formatNumber(val, decimals = 0) {
    const num = Number(val);
    if (!Number.isFinite(num)) return '0';
    return num.toLocaleString('en-US', {
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals
    });
}

function formatUsd(val) {
    return `USD ${formatNumber(val, 2)}`;
}

function isQuantifiedNumber(val) {
    if (val === null || val === undefined || val === '') return false;
    return Number.isFinite(Number(val));
}

function formatOptionalNumber(val, decimals = 0) {
    if (!isQuantifiedNumber(val)) return 'N/A (Unquantified)';
    return formatNumber(val, decimals);
}

function formatOptionalUsd(val) {
    if (!isQuantifiedNumber(val)) return 'N/A (Unquantified)';
    return formatUsd(val);
}

function partitionAdditiveItems(items) {
    if (!Array.isArray(items) || items.length === 0) {
        return { additiveItems: [], separatedControlCount: 0 };
    }
    const rowDetailPeriods = new Set();
    for (const item of items) {
        if (
            item?.resourceApiName !== 'PERIOD_INVOICE_RECONCILIATION' &&
            item?.auditPeriod &&
            isQuantifiedNumber(item?.varianceCredits) &&
            Number(item.varianceCredits) > 0
        ) {
            rowDetailPeriods.add(item.auditPeriod);
        }
    }
    const additiveItems = [];
    let separatedControlCount = 0;
    for (const item of items) {
        const isUnnettedControl =
            item?.resourceApiName === 'PERIOD_INVOICE_RECONCILIATION' &&
            item?.auditPeriod &&
            rowDetailPeriods.has(item.auditPeriod) &&
            !String(item?.evidenceSummary || '')
                .toLowerCase()
                .includes('net unexplained residual');
        if (isUnnettedControl) {
            separatedControlCount += 1;
        } else {
            additiveItems.push(item);
        }
    }
    return { additiveItems, separatedControlCount };
}

function formatSubtotalUsd(items) {
    if (!Array.isArray(items) || items.length === 0) return formatUsd(0);
    const { additiveItems, separatedControlCount } = partitionAdditiveItems(items);
    let sum = 0;
    let quantified = 0;
    for (const item of additiveItems) {
        if (isQuantifiedNumber(item?.disputedAmountUsd)) {
            sum += Number(item.disputedAmountUsd);
            quantified += 1;
        }
    }
    const unquantified = additiveItems.length - quantified;
    const notes = [];
    if (unquantified > 0) {
        notes.push(`${unquantified} unquantified`);
    }
    if (separatedControlCount > 0) {
        notes.push(`excludes ${separatedControlCount} control total`);
    }
    if (quantified === 0 && unquantified > 0) {
        return `N/A (${notes.join('; ')})`;
    }
    if (unquantified > 0) {
        return `${formatUsd(sum)} (partial; ${notes.join('; ')})`;
    }
    if (separatedControlCount > 0) {
        return `${formatUsd(sum)} (excludes ${separatedControlCount} control total)`;
    }
    return formatUsd(sum);
}

function formatSubtotalCredits(items) {
    if (!Array.isArray(items) || items.length === 0) return '0 cr';
    const { additiveItems, separatedControlCount } = partitionAdditiveItems(items);
    let sum = 0;
    let quantified = 0;
    for (const item of additiveItems) {
        if (isQuantifiedNumber(item?.varianceCredits)) {
            sum += Number(item.varianceCredits);
            quantified += 1;
        }
    }
    const unquantified = additiveItems.length - quantified;
    const notes = [];
    if (unquantified > 0) {
        notes.push(`${unquantified} unquantified`);
    }
    if (separatedControlCount > 0) {
        notes.push(`excludes ${separatedControlCount} control total`);
    }
    if (quantified === 0 && unquantified > 0) {
        return `N/A (${notes.join('; ')})`;
    }
    if (unquantified > 0) {
        return `${formatNumber(sum, 0)} cr (partial; ${notes.join('; ')})`;
    }
    if (separatedControlCount > 0) {
        return `${formatNumber(sum, 0)} cr (excludes ${separatedControlCount} control total)`;
    }
    return `${formatNumber(sum, 0)} cr`;
}

function parseOptionalNumber(rawValue) {
    if (rawValue === '' || rawValue === null || rawValue === undefined) {
        return null;
    }
    const parsed = Number(rawValue);
    return Number.isFinite(parsed) ? parsed : null;
}

function isPotentialOverlapItem(item) {
    const type = String(item?.discrepancyType || '').toUpperCase();
    const summary = String(item?.evidenceSummary || '').toUpperCase();
    return (
        type === 'POTENTIAL_OVERLAP_NEEDS_REVIEW' ||
        type.includes('OVERLAP') ||
        type.includes('CXI') ||
        type.includes('DOUBLE') ||
        type.includes('DUPLICATE') ||
        type.includes('DATA_360') ||
        summary.includes('CXI') ||
        summary.includes('CO-OCCURRENCE') ||
        summary.includes('DOUBLE BILL')
    );
}

function extractError(error) {
    if (!error) return 'Unexpected error auditing invoice variances.';
    if (error.body && typeof error.body.message === 'string') return error.body.message;
    if (typeof error.message === 'string') return error.message;
    return 'Unable to complete invoice review action. Verify FinOps_Guard_Auditor or Admin permission set.';
}

/**
 * MW-20: Classifies FinOpsReconciliationResultDto strictly by telemetryStatus & telemetryComplete
 * so page-2 errors, PARTIAL_TRUNCATED/STALE_DATA reads, or NO_DATA are NEVER masked as
 * a clean "Period Reconciliation Complete" success!
 */
function buildReconciliationOutcome(result, period) {
    const isEnvelope = Boolean(result && typeof result === 'object' && !Array.isArray(result));
    const findings = isEnvelope && Array.isArray(result.findings) ? result.findings : [];
    const findingCount = isEnvelope && Number.isFinite(Number(result.findingCount))
        ? Number(result.findingCount)
        : findings.length;
    const telemetryStatus = isEnvelope && typeof result.telemetryStatus === 'string' && result.telemetryStatus.trim()
        ? result.telemetryStatus.trim().toUpperCase()
        : 'INCOMPLETE_UNKNOWN';
    const telemetryComplete = isEnvelope ? result.telemetryComplete === true : false;
    const usageReconciliationExecuted = isEnvelope ? result.usageReconciliationExecuted === true : false;
    const contractTotalsEvaluated = isEnvelope ? result.contractTotalsEvaluated === true : false;
    const telemetryDetail = isEnvelope && typeof result.telemetryDetail === 'string' ? result.telemetryDetail : '';
    const totalsNote = contractTotalsEvaluated
        ? ` Independent Order Form totals check ran separately (${findingCount} variance item(s) persisted).`
        : '';

    if (telemetryStatus === 'ERROR' || telemetryStatus === 'INSUFFICIENT_PERMISSION') {
        const summary =
            `DLO usage reconciliation aborted (${telemetryStatus}) for ${period}; ` +
            `partial usage findings were NOT persisted.${totalsNote}` +
            (telemetryDetail ? ` Detail: ${telemetryDetail}` : '');
        return {
            telemetryStatus,
            telemetryDetail,
            telemetryComplete: false,
            usageReconciliationExecuted: false,
            contractTotalsEvaluated,
            findingCount,
            title: 'Reconciliation Incomplete — Telemetry Error',
            summary,
            variant: 'error',
            bannerClass: 'fgd-recon-banner fgd-recon-error'
        };
    }

    if (!telemetryComplete || telemetryStatus === 'PARTIAL_TRUNCATED' || telemetryStatus === 'STALE_DATA' || telemetryStatus === 'INCOMPLETE_UNKNOWN') {
        const summary =
            `DLO telemetry for ${period} is incomplete (${telemetryStatus}); ` +
            `usage-based variance findings were NOT persisted to avoid false conclusions.${totalsNote}` +
            (telemetryDetail ? ` Detail: ${telemetryDetail}` : '');
        return {
            telemetryStatus,
            telemetryDetail,
            telemetryComplete: false,
            usageReconciliationExecuted: false,
            contractTotalsEvaluated,
            findingCount,
            title: 'Reconciliation Incomplete — Partial or Stale Telemetry',
            summary,
            variant: 'warning',
            bannerClass: 'fgd-recon-banner fgd-recon-warning'
        };
    }

    if (telemetryStatus === 'NO_DATA') {
        const summary =
            `DLO telemetry returned 0 rows (NO_DATA) for ${period}; no usage-based variance could be computed.` +
            (contractTotalsEvaluated
                ? ` Separate Order Form totals check flagged ${findingCount} variance item(s) for review.`
                : ' Supply Order Form contracted vs billed totals to evaluate contract-level variances.');
        return {
            telemetryStatus,
            telemetryDetail,
            telemetryComplete: true,
            usageReconciliationExecuted,
            contractTotalsEvaluated,
            findingCount,
            title: 'Period Reconciliation — No DLO Usage Data',
            summary,
            variant: 'info',
            bannerClass: 'fgd-recon-banner fgd-recon-info'
        };
    }

    const summary =
        findingCount > 0
            ? `Complete DLO telemetry reconciled for ${period}: flagged ${findingCount} possible variance item(s) for human review.${totalsNote}`
            : `Complete DLO telemetry reconciled cleanly for ${period}: no variance items flagged.${totalsNote}`;
    return {
        telemetryStatus,
        telemetryDetail,
        telemetryComplete: true,
        usageReconciliationExecuted,
        contractTotalsEvaluated,
        findingCount,
        title: 'Period Reconciliation Complete',
        summary,
        variant: 'success',
        bannerClass: 'fgd-recon-banner fgd-recon-success'
    };
}

export default class InvoiceDisputeAuditor extends LightningElement {
    @api defaultInvoicePeriod = '';

    selectedInvoicePeriod = getCurrentUtcPeriod();
    selectedSeverity = 'ALL';
    orderFormRef = '';
    contractedCreditsInput = '';
    billedCreditsInput = '';
    unitPriceUsdInput = '0.005';
    discrepancies = [];
    selectedIds = new Set();
    generatedPacket;
    reconciliationOutcome = null;
    errorMessage = '';
    isLoading = true;
    isGenerating = false;
    isReconciling = false;
    wiredDiscrepanciesResult;

    connectedCallback() {
        if (this.defaultInvoicePeriod && /^\d{4}-\d{2}$/.test(this.defaultInvoicePeriod.trim())) {
            this.selectedInvoicePeriod = this.defaultInvoicePeriod.trim();
        }
    }

    @wire(getInvoiceDiscrepancies, { invoicePeriod: '$selectedInvoicePeriod' })
    wiredDiscrepancies(result) {
        this.wiredDiscrepanciesResult = result;
        const { data, error } = result;
        if (data) {
            this.discrepancies = Array.isArray(data) ? data : [];
            const defaults = new Set();
            for (const d of this.discrepancies) {
                defaults.add(d.id);
            }
            this.selectedIds = defaults;
            if (!this.orderFormRef && this.discrepancies.length > 0 && this.discrepancies[0].orderFormReference) {
                this.orderFormRef = this.discrepancies[0].orderFormReference;
            }
            this.errorMessage = '';
            this.isLoading = false;
        } else if (error) {
            this.discrepancies = [];
            this.selectedIds = new Set();
            this.errorMessage = extractError(error);
            this.isLoading = false;
        }
    }

    get periodOptions() {
        return buildRecentPeriodOptions(this.selectedInvoicePeriod);
    }

    get severityOptions() {
        return SEVERITY_OPTIONS;
    }

    get integrityDigestLabel() {
        return this.generatedPacket?.hashIntegrityLabel || INTEGRITY_DIGEST_LABEL;
    }

    get discrepancyCount() {
        return this.discrepancies.length;
    }

    get filteredDiscrepancies() {
        const filtered =
            this.selectedSeverity === 'ALL'
                ? this.discrepancies
                : this.discrepancies.filter(
                      (d) => String(d.severity || '').toUpperCase() === this.selectedSeverity
                  );

        return filtered.map((d) => {
            const sev = String(d.severity || 'MEDIUM').toUpperCase();
            const isPeriodNetResidual =
                d.resourceApiName === 'PERIOD_INVOICE_RECONCILIATION' &&
                String(d.evidenceSummary || '')
                    .toLowerCase()
                    .includes('net unexplained residual');
            const computedAttributed =
                isQuantifiedNumber(d.attributedRowVarianceCredits)
                    ? Number(d.attributedRowVarianceCredits)
                    : isPeriodNetResidual &&
                        isQuantifiedNumber(d.billedCredits) &&
                        isQuantifiedNumber(d.contractedCredits) &&
                        isQuantifiedNumber(d.varianceCredits)
                      ? Math.max(0, Number(d.billedCredits) - Number(d.contractedCredits) - Number(d.varianceCredits))
                      : 0;
            const hasAdjustedReconciliationBase = isPeriodNetResidual && computedAttributed > 0;
            const adjustedBaseCr = isQuantifiedNumber(d.adjustedReconciliationBaseCredits)
                ? Number(d.adjustedReconciliationBaseCredits)
                : Number(d.contractedCredits || 0) + computedAttributed;
            return {
                ...d,
                isSelected: this.selectedIds.has(d.id),
                checkboxLabel: `Select variance item ${d.name || d.id}`,
                formattedContracted: formatOptionalNumber(d.contractedCredits, 0),
                hasAdjustedReconciliationBase,
                formattedAdjustedBaseNote: hasAdjustedReconciliationBase
                    ? `+${formatNumber(computedAttributed, 0)} attributed (adj. base ${formatNumber(adjustedBaseCr, 0)})`
                    : '',
                formattedBilled: formatNumber(d.billedCredits, 0),
                formattedVariance: formatOptionalNumber(d.varianceCredits, 0),
                formattedVarianceWithSign: isQuantifiedNumber(d.varianceCredits)
                    ? `+${formatNumber(d.varianceCredits, 0)}`
                    : 'N/A (Unquantified)',
                formattedDisputedUsd: formatOptionalUsd(d.disputedAmountUsd),
                shortHash: d.evidenceHash ? `${String(d.evidenceHash).slice(0, 14)}...` : 'N/A',
                severityClass:
                    sev === 'CRITICAL'
                        ? 'fgd-sev-critical'
                        : sev === 'HIGH'
                          ? 'fgd-sev-high'
                          : 'fgd-sev-medium'
            };
        });
    }

    get hasDiscrepancies() {
        return this.filteredDiscrepancies.length > 0;
    }

    get cxiOverlapItems() {
        return this.discrepancies.filter(isPotentialOverlapItem);
    }

    get hasPotentialOverlap() {
        return this.cxiOverlapItems.length > 0;
    }

    get cxiOverlapCount() {
        return this.cxiOverlapItems.length;
    }

    get formattedCxiOverlapUsd() {
        return formatSubtotalUsd(this.cxiOverlapItems);
    }

    get formattedTotalDisputedUsd() {
        return formatSubtotalUsd(this.discrepancies);
    }

    get formattedTotalVarianceCredits() {
        return formatSubtotalCredits(this.discrepancies);
    }

    get selectedCount() {
        return this.selectedIds.size;
    }

    get formattedSelectedDisputedUsd() {
        const selected = this.discrepancies.filter((item) => this.selectedIds.has(item.id));
        return formatSubtotalUsd(selected);
    }

    get allSelected() {
        return (
            this.filteredDiscrepancies.length > 0 &&
            this.filteredDiscrepancies.every((item) => this.selectedIds.has(item.id))
        );
    }

    get reconcileDisabled() {
        return this.isLoading || this.isReconciling || this.isGenerating;
    }

    get reconcileButtonLabel() {
        return this.isReconciling ? 'Reconciling Period...' : 'Run Period Reconciliation';
    }

    get generateDisabled() {
        return this.isLoading || this.isGenerating || this.isReconciling || this.selectedIds.size === 0;
    }

    get generatePacketButtonLabel() {
        return this.isGenerating ? 'Building Packet...' : 'Generate Review Evidence Packet';
    }

    get formattedPacketClaimUsd() {
        const packet = this.generatedPacket;
        if (!packet) return formatUsd(0);
        const unquantified = Number(packet.unquantifiedCount || 0);
        if (!isQuantifiedNumber(packet.totalDisputedUsd)) {
            const count = unquantified || Number(packet.discrepancyCount || 0);
            return `N/A (${count} unquantified)`;
        }
        if (unquantified > 0) {
            return `${formatUsd(packet.totalDisputedUsd)} (partial; ${unquantified} unquantified)`;
        }
        return formatUsd(packet.totalDisputedUsd);
    }

    handlePeriodChange(event) {
        const nextPeriod = event.detail.value;
        if (!nextPeriod || nextPeriod === this.selectedInvoicePeriod) {
            return;
        }
        this.selectedInvoicePeriod = nextPeriod;
        this.orderFormRef = '';
        this.generatedPacket = undefined;
        this.reconciliationOutcome = null;
        this.isLoading = true;
    }

    handleSeverityChange(event) {
        this.selectedSeverity = event.detail.value;
    }

    handleOrderFormChange(event) {
        this.orderFormRef = event.detail.value;
    }

    handleContractedCreditsChange(event) {
        this.contractedCreditsInput = event.detail.value;
    }

    handleBilledCreditsChange(event) {
        this.billedCreditsInput = event.detail.value;
    }

    handleUnitPriceChange(event) {
        this.unitPriceUsdInput = event.detail.value;
    }

    handleToggleSelectAll(event) {
        const checked = event.target.checked;
        const next = new Set(this.selectedIds);
        for (const item of this.filteredDiscrepancies) {
            if (checked) {
                next.add(item.id);
            } else {
                next.delete(item.id);
            }
        }
        this.selectedIds = next;
    }

    handleRowSelect(event) {
        const rowId = event.target.dataset.id;
        const checked = event.target.checked;
        const next = new Set(this.selectedIds);
        if (checked) {
            next.add(rowId);
        } else {
            next.delete(rowId);
        }
        this.selectedIds = next;
    }

    async handleRunReconciliation() {
        this.isReconciling = true;
        this.errorMessage = '';
        this.reconciliationOutcome = null;
        try {
            const effectiveRef = (this.orderFormRef || '').trim() || `OF-${this.selectedInvoicePeriod}`;
            const reconResult = await runInvoiceReconciliation({
                invoicePeriod: this.selectedInvoicePeriod,
                orderFormRef: effectiveRef,
                contractedCredits: parseOptionalNumber(this.contractedCreditsInput),
                billedCredits: parseOptionalNumber(this.billedCreditsInput),
                unitPriceUsd: parseOptionalNumber(this.unitPriceUsdInput)
            });
            if (this.wiredDiscrepanciesResult) {
                await refreshApex(this.wiredDiscrepanciesResult);
            }
            const outcome = buildReconciliationOutcome(reconResult, this.selectedInvoicePeriod);
            this.reconciliationOutcome = outcome;
            this.dispatchEvent(
                new CustomEvent('reconciliationcomplete', {
                    detail: {
                        invoicePeriod: this.selectedInvoicePeriod,
                        findingCount: outcome.findingCount,
                        telemetryStatus: outcome.telemetryStatus,
                        telemetryComplete: outcome.telemetryComplete,
                        usageReconciliationExecuted: outcome.usageReconciliationExecuted,
                        contractTotalsEvaluated: outcome.contractTotalsEvaluated
                    }
                })
            );
            this.dispatchEvent(
                new ShowToastEvent({
                    title: outcome.title,
                    message: outcome.summary,
                    variant: outcome.variant
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Period Reconciliation Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isReconciling = false;
        }
    }

    async handleGeneratePacket() {
        const visibleIds = new Set(this.filteredDiscrepancies.map((item) => item.id));
        const ids = Array.from(this.selectedIds).filter((id) => visibleIds.has(id));
        if (ids.length === 0) {
            this.errorMessage = 'Select at least one visible variance item to generate a Review Evidence Packet.';
            return;
        }

        this.isGenerating = true;
        this.errorMessage = '';
        try {
            const effectiveRef = (this.orderFormRef || '').trim() || `OF-${this.selectedInvoicePeriod}`;
            const packet = await generateDisputeEvidencePacket({
                discrepancyIds: ids,
                orderFormRef: effectiveRef
            });
            this.generatedPacket = packet;
            this.dispatchEvent(
                new CustomEvent('packetgenerated', {
                    detail: packet
                })
            );
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Review Evidence Packet Ready',
                    message: `Packet ${packet.packetId} assembled (${this.formattedPacketClaimUsd} pending human review).`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Evidence Packet Generation Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isGenerating = false;
        }
    }

    /**
     * MW-22: Strictly uses LWS-allowlisted MIME types ('text/plain', 'application/json')
     * WITHOUT ";charset=..." parameters.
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

    handleDownloadPacketMarkdown() {
        if (!this.generatedPacket) return;
        const fileName = `${this.generatedPacket.packetId || 'review-evidence-packet'}.md`;
        this.triggerFileDownload(fileName, this.generatedPacket.markdownReport || '', 'text/plain');
    }

    handleDownloadPacketJson() {
        if (!this.generatedPacket) return;
        const fileName = `${this.generatedPacket.packetId || 'review-evidence-packet'}.json`;
        const payload = this.generatedPacket.jsonPayload || JSON.stringify(this.generatedPacket, null, 2);
        this.triggerFileDownload(fileName, payload, 'application/json');
    }
}
