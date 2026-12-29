import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getInvoiceDiscrepancies from '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies';
import generateDisputeEvidencePacket from '@salesforce/apex/FinOpsCommandController.generateDisputeEvidencePacket';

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

function isCxiDoubleBillingItem(item) {
    const type = String(item?.discrepancyType || '').toUpperCase();
    const summary = String(item?.evidenceSummary || '').toUpperCase();
    return (
        type.includes('CXI') ||
        type.includes('DOUBLE') ||
        type.includes('DUPLICATE') ||
        type.includes('DATA_360') ||
        summary.includes('CXI') ||
        summary.includes('DOUBLE BILL')
    );
}

function extractError(error) {
    if (!error) return 'Unexpected error auditing invoice discrepancies.';
    if (error.body && typeof error.body.message === 'string') return error.body.message;
    if (typeof error.message === 'string') return error.message;
    return 'Unable to complete forensic invoice audit. Verify FinOps_Guard_Auditor permission set.';
}

export default class InvoiceDisputeAuditor extends LightningElement {
    @api defaultInvoicePeriod = '';

    selectedInvoicePeriod = getCurrentUtcPeriod();
    selectedSeverity = 'ALL';
    orderFormRef = '';
    discrepancies = [];
    selectedIds = new Set();
    generatedPacket;
    errorMessage = '';
    isLoading = true;
    isGenerating = false;

    connectedCallback() {
        if (this.defaultInvoicePeriod && /^\d{4}-\d{2}$/.test(this.defaultInvoicePeriod.trim())) {
            this.selectedInvoicePeriod = this.defaultInvoicePeriod.trim();
        }
    }

    @wire(getInvoiceDiscrepancies, { invoicePeriod: '$selectedInvoicePeriod' })
    wiredDiscrepancies({ data, error }) {
        if (data) {
            this.discrepancies = Array.isArray(data) ? data : [];
            // Default-select all high/critical findings for fast 1-click packet generation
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
            return {
                ...d,
                isSelected: this.selectedIds.has(d.id),
                checkboxLabel: `Select discrepancy ${d.name || d.id}`,
                formattedContracted: formatNumber(d.contractedCredits, 0),
                formattedBilled: formatNumber(d.billedCredits, 0),
                formattedVariance: formatNumber(d.varianceCredits, 0),
                formattedDisputedUsd: formatUsd(d.disputedAmountUsd),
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

    get cxiAnomalies() {
        return this.discrepancies.filter(isCxiDoubleBillingItem);
    }

    get hasCxiDoubleBilling() {
        return this.cxiAnomalies.length > 0;
    }

    get cxiAnomalyCount() {
        return this.cxiAnomalies.length;
    }

    get formattedCxiOverchargeUsd() {
        const sum = this.cxiAnomalies.reduce((acc, item) => acc + Number(item.disputedAmountUsd || 0), 0);
        return formatUsd(sum);
    }

    get formattedTotalDisputedUsd() {
        const sum = this.discrepancies.reduce((acc, item) => acc + Number(item.disputedAmountUsd || 0), 0);
        return formatUsd(sum);
    }

    get formattedTotalVarianceCredits() {
        const sum = this.discrepancies.reduce((acc, item) => acc + Number(item.varianceCredits || 0), 0);
        return `${formatNumber(sum, 0)} cr`;
    }

    get selectedCount() {
        return this.selectedIds.size;
    }

    get formattedSelectedDisputedUsd() {
        const sum = this.discrepancies
            .filter((item) => this.selectedIds.has(item.id))
            .reduce((acc, item) => acc + Number(item.disputedAmountUsd || 0), 0);
        return formatUsd(sum);
    }

    get allSelected() {
        return (
            this.filteredDiscrepancies.length > 0 &&
            this.filteredDiscrepancies.every((item) => this.selectedIds.has(item.id))
        );
    }

    get generateDisabled() {
        return this.isLoading || this.isGenerating || this.selectedIds.size === 0;
    }

    get generatePacketButtonLabel() {
        return this.isGenerating ? 'Generating Packet...' : 'Generate Forensic Dispute Packet';
    }

    get formattedPacketClaimUsd() {
        return formatUsd(this.generatedPacket?.totalDisputedUsd);
    }

    handlePeriodChange(event) {
        const nextPeriod = event.detail.value;
        if (!nextPeriod || nextPeriod === this.selectedInvoicePeriod) {
            return;
        }
        this.selectedInvoicePeriod = nextPeriod;
        this.orderFormRef = '';
        this.generatedPacket = undefined;
        this.isLoading = true;
    }

    handleSeverityChange(event) {
        this.selectedSeverity = event.detail.value;
    }

    handleOrderFormChange(event) {
        this.orderFormRef = event.detail.value;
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

    async handleGeneratePacket() {
        const visibleIds = new Set(this.filteredDiscrepancies.map((item) => item.id));
        const ids = Array.from(this.selectedIds).filter((id) => visibleIds.has(id));
        if (ids.length === 0) {
            this.errorMessage = 'Select at least one visible discrepancy to generate a Forensic Dispute Packet.';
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
                    title: 'Forensic Dispute Packet Generated',
                    message: `Packet ${packet.packetId} ready (${formatUsd(packet.totalDisputedUsd)} claim).`,
                    variant: 'success'
                })
            );
        } catch (err) {
            this.errorMessage = extractError(err);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Dispute Packet Generation Failed',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isGenerating = false;
        }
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

    handleDownloadPacketMarkdown() {
        if (!this.generatedPacket) return;
        const fileName = `${this.generatedPacket.packetId || 'dispute-packet'}.md`;
        this.triggerFileDownload(fileName, this.generatedPacket.markdownReport || '', 'text/markdown');
    }

    handleDownloadPacketJson() {
        if (!this.generatedPacket) return;
        const fileName = `${this.generatedPacket.packetId || 'dispute-packet'}.json`;
        const payload = this.generatedPacket.jsonPayload || JSON.stringify(this.generatedPacket, null, 2);
        this.triggerFileDownload(fileName, payload, 'application/json');
    }
}
