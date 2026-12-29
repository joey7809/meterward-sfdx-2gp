import { createElement } from 'lwc';
import InvoiceDisputeAuditor from 'c/invoiceDisputeAuditor';
import getInvoiceDiscrepancies from '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies';
import generateDisputeEvidencePacket from '@salesforce/apex/FinOpsCommandController.generateDisputeEvidencePacket';

jest.mock(
    '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.generateDisputeEvidencePacket',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const MOCK_DISCREPANCIES = [
    {
        id: 'a01000000000001AAA',
        name: 'DISC-0001',
        auditPeriod: '2026-12',
        discrepancyType: 'CXI_DATA_360_DOUBLE_BILLING',
        severity: 'CRITICAL',
        status: 'Open',
        resourceApiName: 'Unified_Profile_Sync_Stream',
        departmentCostCenter: 'Data Platform',
        contractedCredits: 400000,
        billedCredits: 820000,
        varianceCredits: 420000,
        disputedAmountUsd: 2100.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08',
        evidenceSummary: 'Duplicate CXI Data 360 metering observed post-release.'
    },
    {
        id: 'a01000000000002AAA',
        name: 'DISC-0002',
        auditPeriod: '2026-12',
        discrepancyType: 'RATE_CARD_REGRESSION',
        severity: 'HIGH',
        status: 'Open',
        resourceApiName: 'Support_Triage_Agent',
        departmentCostCenter: 'Customer Support',
        contractedCredits: 100000,
        billedCredits: 150000,
        varianceCredits: 50000,
        disputedAmountUsd: 250.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '',
        evidenceSummary: 'Simple actions billed at 20 credits instead of contracted 2 credits.'
    },
    {
        id: 'a01000000000003AAA',
        name: 'DISC-0003',
        auditPeriod: '2026-12',
        discrepancyType: 'SANDBOX_BILLED_AS_PROD',
        severity: 'MEDIUM',
        status: 'Open',
        resourceApiName: 'QA_Sandbox_Bot',
        departmentCostCenter: 'QA Engineering',
        contractedCredits: 16000,
        billedCredits: 20000,
        varianceCredits: 4000,
        disputedAmountUsd: 20.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '1122334455667788',
        evidenceSummary: 'Sandbox billed at production multiplier.'
    }
];

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-invoice-dispute-auditor', () => {
    let originalCreateElement;
    let lastAnchor;

    beforeEach(() => {
        lastAnchor = null;
        originalCreateElement = document.createElement.bind(document);
        jest.spyOn(document, 'createElement').mockImplementation((tagName, options) => {
            const el = originalCreateElement(tagName, options);
            if (String(tagName).toLowerCase() === 'a') {
                el.click = jest.fn();
                lastAnchor = el;
            }
            return el;
        });
    });

    afterEach(() => {
        jest.restoreAllMocks();
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('detects CXI double-billing, filters severity, toggles row/all checkboxes, and changes period', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.defaultInvoicePeriod = '2025-01';
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="cxi-double-billing-banner"]')).not.toBeNull();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(3);

        // Toggle Select All off then on
        const selectAll = element.shadowRoot.querySelector('[data-testid="select-all-checkbox"]');
        selectAll.checked = false;
        selectAll.dispatchEvent(new CustomEvent('change'));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').disabled).toBe(true);

        // Toggle single row on then off
        const firstRowCheck = element.shadowRoot.querySelector('[data-testid="row-checkbox"]');
        firstRowCheck.checked = true;
        firstRowCheck.dispatchEvent(new CustomEvent('change'));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').disabled).toBe(false);

        firstRowCheck.checked = false;
        firstRowCheck.dispatchEvent(new CustomEvent('change'));
        await flushPromises();

        selectAll.checked = true;
        selectAll.dispatchEvent(new CustomEvent('change'));
        await flushPromises();

        // Filter severity & update orderFormRef & change invoice period
        element.shadowRoot.querySelector('[data-testid="severity-filter"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'CRITICAL' } }));
        element.shadowRoot.querySelector('[data-testid="order-form-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'OF-CUSTOM-99' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(1);

        element.shadowRoot.querySelector('[data-testid="invoice-period-select"]').dispatchEvent(new CustomEvent('change', { detail: { value: '2026-11' } }));
        await flushPromises();
        expect(getInvoiceDiscrepancies.getLastConfig()).toEqual({ invoicePeriod: '2026-11' });
    });

    it('generates Forensic Dispute Evidence Packet, downloads Markdown & JSON, and handles packet errors', async () => {
        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'FDP-202612-001',
            orderFormRef: 'OF-2026-00412',
            generatedAt: '2026-12-28T15:30:00Z',
            discrepancyCount: 3,
            totalDisputedUsd: 2370.0,
            combinedEvidenceHash: 'abc123sha256digest',
            markdownReport: '# Forensic Dispute Packet FDP-202612-001',
            jsonPayload: ''
        });

        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        const packetSpy = jest.fn();
        element.addEventListener('packetgenerated', packetSpy);
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();

        expect(packetSpy).toHaveBeenCalledTimes(1);
        element.shadowRoot.querySelector('[data-testid="download-packet-md-btn"]').click();
        expect(lastAnchor.download).toBe('FDP-202612-001.md');
        element.shadowRoot.querySelector('[data-testid="download-packet-json-btn"]').click();
        expect(lastAnchor.download).toBe('FDP-202612-001.json');

        // Packet generation rejection with body.message & fallback error
        generateDisputeEvidencePacket.mockRejectedValueOnce({ body: { message: 'Evidence hash failed' } });
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain('Evidence hash failed');

        generateDisputeEvidencePacket.mockRejectedValueOnce({});
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain('FinOps_Guard_Auditor');
    });

    it('renders accessible error alert and empty states cleanly', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.defaultInvoicePeriod = 'invalid-period';
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit([]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="empty-discrepancies"]')).not.toBeNull();

        // Non-array truthy payload falls back cleanly to empty list
        getInvoiceDiscrepancies.emit({});
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="empty-discrepancies"]')).not.toBeNull();

        getInvoiceDiscrepancies.error({ message: 'Discrepancy object inaccessible' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain('Discrepancy object inaccessible');
    });

    it('covers LOW severity filter, missing evidence/CXI fields, hidden-selection guard, and same-period no-op', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        document.body.appendChild(element);

        const edgeItems = [
            {
                id: 'a01000000000004AAA',
                severity: 'LOW',
                discrepancyType: 'MINOR_ROUNDING',
                evidenceSummary: 'Detected DOUBLE BILL mismatch on line 4',
                contractedCredits: Number.NaN,
                billedCredits: 100,
                varianceCredits: undefined,
                disputedAmountUsd: undefined
            },
            {
                id: 'a01000000000005AAA',
                discrepancyType: undefined,
                evidenceSummary: undefined,
                severity: undefined,
                contractedCredits: 50,
                billedCredits: 60,
                varianceCredits: 10,
                disputedAmountUsd: 0.05
            }
        ];
        getInvoiceDiscrepancies.emit(edgeItems);
        await flushPromises();

        // CXI banner detects 'DOUBLE BILL' in evidenceSummary even when discrepancyType is generic
        expect(element.shadowRoot.querySelector('[data-testid="cxi-double-billing-banner"]')).not.toBeNull();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(2);

        // Filter to LOW severity
        element.shadowRoot
            .querySelector('[data-testid="severity-filter"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: 'LOW' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(1);

        // Keep only the LOW row selected, then switch filter to CRITICAL so selected item is hidden
        const selectAll = element.shadowRoot.querySelector('[data-testid="select-all-checkbox"]');
        selectAll.checked = false;
        selectAll.dispatchEvent(new CustomEvent('change'));
        await flushPromises();

        const lowRowCheck = element.shadowRoot.querySelector('[data-testid="row-checkbox"]');
        lowRowCheck.checked = true;
        lowRowCheck.dispatchEvent(new CustomEvent('change'));
        await flushPromises();

        element.shadowRoot
            .querySelector('[data-testid="severity-filter"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: 'CRITICAL' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(0);

        // Clicking generate when only hidden rows are selected shows clear guard error
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain(
            'Select at least one visible discrepancy'
        );

        // Same period or empty period change is a no-op
        const periodCombo = element.shadowRoot.querySelector('[data-testid="invoice-period-select"]');
        const currentPeriod = periodCombo.value;
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: currentPeriod } }));
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-spinner"]')).toBeNull();
    });

    it('uses Blob/URL.createObjectURL download path with revokeObjectURL, fallback orderFormRef, and error variants', async () => {
        jest.useFakeTimers();
        const origCreate = URL.createObjectURL;
        const origRevoke = URL.revokeObjectURL;
        URL.createObjectURL = jest.fn(() => 'blob:mock-dispute-packet');
        URL.revokeObjectURL = jest.fn();

        try {
            generateDisputeEvidencePacket.mockResolvedValueOnce({
                packetId: '',
                orderFormRef: 'OF-2026-12',
                totalDisputedUsd: 250.0,
                combinedEvidenceHash: 'sha256-digest-xyz',
                markdownReport: '',
                jsonPayload: '{"packet":"explicit-json"}'
            });

            const element = createElement('c-invoice-dispute-auditor', {
                is: InvoiceDisputeAuditor
            });
            element.defaultInvoicePeriod = '2026-12';
            document.body.appendChild(element);

            // Emit item with no orderFormReference so default OF-<period> is used
            getInvoiceDiscrepancies.emit([
                {
                    id: 'a01000000000009AAA',
                    name: 'DISC-0009',
                    discrepancyType: 'RATE_CARD_REGRESSION',
                    severity: 'HIGH',
                    contractedCredits: 1000,
                    billedCredits: 2000,
                    varianceCredits: 1000,
                    disputedAmountUsd: 5.0
                }
            ]);
            await flushPromises();

            element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
            await flushPromises();

            expect(generateDisputeEvidencePacket).toHaveBeenCalledWith({
                discrepancyIds: ['a01000000000009AAA'],
                orderFormRef: 'OF-2026-12'
            });

            // Download Markdown & JSON via Blob + URL.createObjectURL
            element.shadowRoot.querySelector('[data-testid="download-packet-md-btn"]').click();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
            expect(lastAnchor.href).toBe('blob:mock-dispute-packet');
            expect(lastAnchor.download).toBe('dispute-packet.md');

            element.shadowRoot.querySelector('[data-testid="download-packet-json-btn"]').click();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(2);
            expect(lastAnchor.download).toBe('dispute-packet.json');

            jest.advanceTimersByTime(150);
            expect(URL.revokeObjectURL).toHaveBeenCalledTimes(2);
            expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:mock-dispute-packet');

            // Cover extractError(new Error(...)) and extractError(null)
            generateDisputeEvidencePacket.mockRejectedValueOnce(new Error('Plain JS packet failure'));
            element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain(
                'Plain JS packet failure'
            );

            generateDisputeEvidencePacket.mockRejectedValueOnce(null);
            element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain(
                'Unexpected error auditing invoice discrepancies.'
            );
        } finally {
            URL.createObjectURL = origCreate;
            URL.revokeObjectURL = origRevoke;
            jest.useRealTimers();
        }
    });
});
