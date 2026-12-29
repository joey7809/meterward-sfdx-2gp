import { createElement } from 'lwc';
import InvoiceDisputeAuditor from 'c/invoiceDisputeAuditor';
import getInvoiceDiscrepancies from '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies';
import runInvoiceReconciliation from '@salesforce/apex/FinOpsCommandController.runInvoiceReconciliation';
import generateDisputeEvidencePacket from '@salesforce/apex/FinOpsCommandController.generateDisputeEvidencePacket';
import { refreshApex } from '@salesforce/apex';

const SHOW_TOAST_EVENT = 'lightning__showtoast';

jest.mock(
    '@salesforce/apex',
    () => ({
        refreshApex: jest.fn(() => Promise.resolve())
    }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.getInvoiceDiscrepancies',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.runInvoiceReconciliation',
    () => ({ default: jest.fn() }),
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
        discrepancyType: 'POTENTIAL_OVERLAP_NEEDS_REVIEW',
        severity: 'CRITICAL',
        status: 'DETECTED',
        resourceApiName: 'Unified_Profile_Sync_Stream',
        departmentCostCenter: 'Data Platform',
        contractedCredits: 400000,
        billedCredits: 820000,
        varianceCredits: 420000,
        disputedAmountUsd: 2100.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08',
        evidenceSummary: 'Possible variance pending human review — co-occurrence does not establish double billing.'
    },
    {
        id: 'a01000000000002AAA',
        name: 'DISC-0002',
        auditPeriod: '2026-12',
        discrepancyType: 'DATA360_REGRESSION',
        severity: 'HIGH',
        status: 'DETECTED',
        resourceApiName: 'Support_Triage_Agent',
        departmentCostCenter: 'Customer Support',
        contractedCredits: 100000,
        billedCredits: 150000,
        varianceCredits: 50000,
        disputedAmountUsd: 250.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '',
        evidenceSummary: 'Possible variance pending human review — unit rate deviation.'
    },
    {
        id: 'a01000000000003AAA',
        name: 'DISC-0003',
        auditPeriod: '2026-12',
        discrepancyType: 'SANDBOX_BILLED_AS_PROD',
        severity: 'MEDIUM',
        status: 'DETECTED',
        resourceApiName: 'QA_Sandbox_Bot',
        departmentCostCenter: 'QA Engineering',
        contractedCredits: 16000,
        billedCredits: 20000,
        varianceCredits: 4000,
        disputedAmountUsd: 20.0,
        orderFormReference: 'OF-2026-00412',
        evidenceHash: '1122334455667788',
        evidenceSummary: 'Sandbox billed at production reference rate.'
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

    it('renders honest POTENTIAL_OVERLAP_NEEDS_REVIEW banner, runs period reconciliation, filters severity, and toggles selections', async () => {
        runInvoiceReconciliation.mockResolvedValueOnce([MOCK_DISCREPANCIES[0]]);
        const toasts = [];
        const reconcileSpy = jest.fn();
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.defaultInvoicePeriod = '2025-01';
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        element.addEventListener('reconciliationcomplete', reconcileSpy);
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        // MW-20: Honest co-occurrence banner wording
        const overlapBanner = element.shadowRoot.querySelector('[data-testid="cxi-overlap-banner"]');
        expect(overlapBanner).not.toBeNull();
        expect(overlapBanner.textContent).toContain('co-occurrence does not establish double billing');
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(3);

        // MW-20: Run Period Reconciliation production trigger
        element.shadowRoot
            .querySelector('[data-testid="contracted-credits-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: '500000' } }));
        element.shadowRoot
            .querySelector('[data-testid="billed-credits-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: '620000' } }));
        element.shadowRoot
            .querySelector('[data-testid="unit-price-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: '0.005' } }));
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();

        expect(runInvoiceReconciliation).toHaveBeenCalledWith({
            invoicePeriod: '2025-01',
            orderFormRef: 'OF-2026-00412',
            contractedCredits: 500000,
            billedCredits: 620000,
            unitPriceUsd: 0.005
        });
        expect(refreshApex).toHaveBeenCalledTimes(1);
        expect(reconcileSpy).toHaveBeenCalledTimes(1);
        expect(toasts[0].message).toContain('Flagged 1 possible variance item(s)');

        // Zero-finding and error reconciliation branches
        runInvoiceReconciliation.mockResolvedValueOnce([]);
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[1].message).toContain('No variance items flagged');

        runInvoiceReconciliation.mockRejectedValueOnce({ body: { message: 'Admin permission required' } });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain('Admin permission required');

        // Toggle Select All off then on, and single row toggle
        const selectAll = element.shadowRoot.querySelector('[data-testid="select-all-checkbox"]');
        selectAll.checked = false;
        selectAll.dispatchEvent(new CustomEvent('change'));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').disabled).toBe(true);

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

        element.shadowRoot.querySelector('[data-testid="severity-filter"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'CRITICAL' } }));
        element.shadowRoot.querySelector('[data-testid="order-form-input"]').dispatchEvent(new CustomEvent('change', { detail: { value: 'OF-CUSTOM-99' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(1);

        element.shadowRoot.querySelector('[data-testid="invoice-period-select"]').dispatchEvent(new CustomEvent('change', { detail: { value: '2026-11' } }));
        await flushPromises();
        expect(getInvoiceDiscrepancies.getLastConfig()).toEqual({ invoicePeriod: '2026-11' });
    });

    it('generates canonical Evidence Packet with honest integrity label and strict LWS-safe data URI downloads', async () => {
        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'REV-202612-001',
            orderFormRef: 'OF-2026-00412',
            generatedAt: '2026-12-28T15:30:00Z',
            discrepancyCount: 3,
            totalDisputedUsd: 2370.0,
            combinedEvidenceHash: 'abc123sha256digest',
            hashIntegrityLabel:
                'Payload Integrity Digest (SHA-256) — Verifies Export Consistency Only, Not Billing Authenticity',
            ruleVersion: 'v2.5.1',
            markdownReport: '# Invoice Variance Review Packet REV-202612-001',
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
        expect(element.shadowRoot.querySelector('[data-testid="digest-integrity-label"]').textContent).toContain(
            'Payload Integrity Digest (SHA-256) — Verifies Export Consistency Only, Not Billing Authenticity'
        );

        // MW-22: Strict MIME types with zero charset on data URI fallback
        element.shadowRoot.querySelector('[data-testid="download-packet-md-btn"]').click();
        expect(lastAnchor.download).toBe('REV-202612-001.md');
        expect(lastAnchor.href.startsWith('data:text/plain,')).toBe(true);
        expect(lastAnchor.href).not.toContain('charset=');

        element.shadowRoot.querySelector('[data-testid="download-packet-json-btn"]').click();
        expect(lastAnchor.download).toBe('REV-202612-001.json');
        expect(lastAnchor.href.startsWith('data:application/json,')).toBe(true);
        expect(lastAnchor.href).not.toContain('charset=');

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

        getInvoiceDiscrepancies.emit({});
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="empty-discrepancies"]')).not.toBeNull();

        getInvoiceDiscrepancies.error({ message: 'Discrepancy object inaccessible' });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain('Discrepancy object inaccessible');
    });

    it('covers LOW severity filter, missing fields, hidden-selection guard, invalid number input, and same-period no-op', async () => {
        runInvoiceReconciliation.mockResolvedValueOnce(null);
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        document.body.appendChild(element);

        const edgeItems = [
            {
                id: 'a01000000000004AAA',
                severity: 'LOW',
                discrepancyType: 'MINOR_ROUNDING',
                evidenceSummary: 'Detected CO-OCCURRENCE mismatch on line 4',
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

        expect(element.shadowRoot.querySelector('[data-testid="cxi-overlap-banner"]')).not.toBeNull();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(2);

        // Non-numeric input parses cleanly to null on reconciliation
        element.shadowRoot
            .querySelector('[data-testid="contracted-credits-input"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: 'abc' } }));
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(runInvoiceReconciliation).toHaveBeenCalledWith(
            expect.objectContaining({ contractedCredits: null, billedCredits: null })
        );

        element.shadowRoot
            .querySelector('[data-testid="severity-filter"]')
            .dispatchEvent(new CustomEvent('change', { detail: { value: 'LOW' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(1);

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

        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-error"]').textContent).toContain(
            'Select at least one visible variance item'
        );

        const periodCombo = element.shadowRoot.querySelector('[data-testid="invoice-period-select"]');
        const currentPeriod = periodCombo.value;
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: currentPeriod } }));
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="auditor-spinner"]')).toBeNull();
    });

    it('asserts strict LWS-safe Blob MIME types (text/plain for .md, application/json for .json) with zero charset parameter', async () => {
        jest.useFakeTimers();
        const origCreate = URL.createObjectURL;
        const origRevoke = URL.revokeObjectURL;
        const capturedBlobs = [];
        URL.createObjectURL = jest.fn((blobArg) => {
            capturedBlobs.push(blobArg);
            return 'blob:mock-review-packet';
        });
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

            getInvoiceDiscrepancies.emit([
                {
                    id: 'a01000000000009AAA',
                    name: 'DISC-0009',
                    discrepancyType: 'DATA360_REGRESSION',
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

            // MW-22: Strict LWS-safe MIME types with zero ';charset='
            element.shadowRoot.querySelector('[data-testid="download-packet-md-btn"]').click();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
            expect(capturedBlobs[0].type).toBe('text/plain');
            expect(capturedBlobs[0].type).not.toContain('charset');
            expect(lastAnchor.download).toBe('review-evidence-packet.md');

            element.shadowRoot.querySelector('[data-testid="download-packet-json-btn"]').click();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(2);
            expect(capturedBlobs[1].type).toBe('application/json');
            expect(capturedBlobs[1].type).not.toContain('charset');
            expect(lastAnchor.download).toBe('review-evidence-packet.json');

            jest.advanceTimersByTime(150);
            expect(URL.revokeObjectURL).toHaveBeenCalledTimes(2);
            expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:mock-review-packet');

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
                'Unexpected error auditing invoice variances.'
            );
        } finally {
            URL.createObjectURL = origCreate;
            URL.revokeObjectURL = origRevoke;
            jest.useRealTimers();
        }
    });
});
