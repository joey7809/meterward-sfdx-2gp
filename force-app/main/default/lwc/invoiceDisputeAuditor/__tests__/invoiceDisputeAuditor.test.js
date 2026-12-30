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

    it('renders honest POTENTIAL_OVERLAP_NEEDS_REVIEW banner, distinguishes complete/NO_DATA/PARTIAL_TRUNCATED/ERROR reconciliations, filters severity, and toggles selections', async () => {
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            orderFormRef: 'OF-2026-00412',
            telemetryStatus: 'OK',
            telemetryDetail: 'Retrieved complete window of 120 telemetry row(s).',
            telemetryComplete: true,
            usageReconciliationExecuted: true,
            contractTotalsEvaluated: true,
            findingCount: 1,
            findings: [MOCK_DISCREPANCIES[0]]
        });
        const toasts = [];
        const reconcileEvents = [];
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.defaultInvoicePeriod = '2025-01';
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        element.addEventListener('reconciliationcomplete', (evt) => reconcileEvents.push(evt.detail));
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        // MW-20: Honest co-occurrence banner wording
        const overlapBanner = element.shadowRoot.querySelector('[data-testid="cxi-overlap-banner"]');
        expect(overlapBanner).not.toBeNull();
        expect(overlapBanner.textContent).toContain('co-occurrence does not establish double billing');
        expect(element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]').length).toBe(3);

        // MW-20: 1) Complete OK reconciliation with 1 finding -> success toast & banner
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
        expect(reconcileEvents[0]).toEqual(
            expect.objectContaining({ telemetryStatus: 'OK', telemetryComplete: true, findingCount: 1 })
        );
        expect(toasts[0].title).toBe('Period Reconciliation Complete');
        expect(toasts[0].variant).toBe('success');
        expect(toasts[0].message).toContain('flagged 1 possible variance item(s)');

        // MW-20: 2) Complete OK reconciliation with 0 findings -> clean success
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            telemetryStatus: 'OK',
            telemetryComplete: true,
            usageReconciliationExecuted: true,
            contractTotalsEvaluated: false,
            findingCount: 0,
            findings: []
        });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[1].variant).toBe('success');
        expect(toasts[1].message).toContain('no variance items flagged');

        // MW-20: 3) PARTIAL_TRUNCATED with 0 findings MUST show warning (NEVER success / Complete!)
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            telemetryStatus: 'PARTIAL_TRUNCATED',
            telemetryDetail: 'Keyset pagination reached maxPages with additional rows remaining.',
            telemetryComplete: false,
            usageReconciliationExecuted: false,
            contractTotalsEvaluated: false,
            findingCount: 0,
            findings: []
        });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[2].variant).toBe('warning');
        expect(toasts[2].title).toBe('Reconciliation Incomplete — Partial or Stale Telemetry');
        expect(toasts[2].title).not.toContain('Complete');
        const warnBanner = element.shadowRoot.querySelector('[data-testid="reconciliation-status-banner"]');
        expect(warnBanner.dataset.telemetryStatus).toBe('PARTIAL_TRUNCATED');

        // MW-20: 4) Page-2 ERROR with separate contract totals finding -> error toast + separate totals note
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            telemetryStatus: 'ERROR',
            telemetryDetail: 'Transient page-2 SQL timeout',
            telemetryComplete: false,
            usageReconciliationExecuted: false,
            contractTotalsEvaluated: true,
            findingCount: 1,
            findings: [MOCK_DISCREPANCIES[1]]
        });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[3].variant).toBe('error');
        expect(toasts[3].title).toBe('Reconciliation Incomplete — Telemetry Error');
        expect(toasts[3].message).toContain('Independent Order Form totals check ran separately');

        // MW-20: 5) NO_DATA -> info toast distinguishing empty DLO from audited data
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            telemetryStatus: 'NO_DATA',
            telemetryComplete: true,
            usageReconciliationExecuted: true,
            contractTotalsEvaluated: false,
            findingCount: 0,
            findings: []
        });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[4].variant).toBe('info');
        expect(toasts[4].title).toBe('Period Reconciliation — No DLO Usage Data');

        // MW-20: 6) NO_DATA with separate contract totals check
        runInvoiceReconciliation.mockResolvedValueOnce({
            auditPeriod: '2025-01',
            telemetryStatus: 'NO_DATA',
            telemetryComplete: true,
            usageReconciliationExecuted: true,
            contractTotalsEvaluated: true,
            findingCount: 1,
            findings: [MOCK_DISCREPANCIES[1]]
        });
        element.shadowRoot.querySelector('[data-testid="run-reconciliation-btn"]').click();
        await flushPromises();
        expect(toasts[5].variant).toBe('info');
        expect(toasts[5].message).toContain('Separate Order Form totals check flagged 1 variance item(s)');

        // Apex exception branch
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

    it('covers LOW severity filter, missing fields, hidden-selection guard, invalid number input, unexpected null reconciliation, and same-period no-op', async () => {
        runInvoiceReconciliation.mockResolvedValueOnce(null);
        const toasts = [];
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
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
        expect(toasts[0].variant).toBe('warning');
        expect(toasts[0].title).toBe('Reconciliation Incomplete — Partial or Stale Telemetry');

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

    it('MW-20 & MW-22 REV-0010 & REV-0012 regression: renders identical panel and ShowToastEvent labels for [null], [0], [200], [null, 200] and prevents period control-total double-counting', async () => {
        const toasts = [];
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        element.addEventListener(SHOW_TOAST_EVENT, (evt) => toasts.push(evt.detail));
        document.body.appendChild(element);

        const unqRow = {
            id: 'a01000000000099AAA',
            name: 'DISC-UNQ-001',
            auditPeriod: '2026-03',
            discrepancyType: 'SANDBOX_BILLED_AS_PROD',
            severity: 'LOW',
            status: 'DETECTED',
            resourceApiName: 'Agentforce_Service_Agent',
            departmentCostCenter: 'UNATTRIBUTED',
            contractedCredits: null,
            billedCredits: 160000,
            varianceCredits: null,
            disputedAmountUsd: null,
            orderFormReference: 'OF-2026-MW20',
            evidenceHash: 'abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890',
            evidenceSummary: 'Unquantified pending evidence: Sandbox row lacks verified action count.'
        };
        const zeroRow = {
            id: 'a01000000000098AAA',
            name: 'DISC-ZERO-001',
            auditPeriod: '2026-03',
            discrepancyType: 'SANDBOX_BILLED_AS_PROD',
            severity: 'LOW',
            status: 'DETECTED',
            resourceApiName: 'Agentforce_Service_Agent',
            departmentCostCenter: 'CC-2100-SERVICE',
            contractedCredits: 160000,
            billedCredits: 160000,
            varianceCredits: 0,
            disputedAmountUsd: 0,
            orderFormReference: 'OF-2026-MW20',
            evidenceHash: '0000000000000000000000000000000000000000000000000000000000000000',
            evidenceSummary: 'Zero variance verified.'
        };
        const quantRow = {
            id: 'a01000000000100AAA',
            name: 'DISC-QNT-002',
            auditPeriod: '2026-03',
            discrepancyType: 'SANDBOX_BILLED_AS_PROD',
            severity: 'MEDIUM',
            status: 'DETECTED',
            resourceApiName: 'Agentforce_Service_Agent',
            departmentCostCenter: 'CC-2100-SERVICE',
            contractedCredits: 160000,
            billedCredits: 200000,
            varianceCredits: 40000,
            disputedAmountUsd: 200,
            orderFormReference: 'OF-2026-MW20',
            evidenceHash: '1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef',
            evidenceSummary: 'Verified sandbox overcharge.'
        };

        // Case 1: [null] -> BOTH panel AND ShowToastEvent MUST show N/A (1 unquantified), NEVER USD 0.00!
        getInvoiceDiscrepancies.emit([unqRow]);
        await flushPromises();

        const rowText = element.shadowRoot.querySelector('[data-testid="discrepancy-row"]').textContent;
        expect(rowText).toContain('N/A (Unquantified)');
        expect(rowText).not.toContain('+N/A');
        expect(rowText).not.toContain('USD 799.92');
        expect(element.shadowRoot.querySelector('[data-testid="total-disputed-usd"]').textContent).toBe('N/A (1 unquantified)');
        expect(element.shadowRoot.querySelector('[data-testid="total-variance-credits"]').textContent).toBe('N/A (1 unquantified)');
        expect(element.shadowRoot.querySelector('[data-testid="selected-claim-usd"]').textContent).toBe('N/A (1 unquantified)');

        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'REV-UNQ-ONLY',
            orderFormRef: 'OF-2026-MW20',
            discrepancyCount: 1,
            quantifiedCount: 0,
            unquantifiedCount: 1,
            totalDisputedUsd: null,
            combinedEvidenceHash: 'deadbeef',
            markdownReport: '# Unquantified only',
            jsonPayload: '{}'
        });
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="dispute-packet-panel"]').textContent).toContain('N/A (1 unquantified)');
        expect(toasts[0].message).toContain('N/A (1 unquantified)');
        expect(toasts[0].message).not.toContain('USD 0.00');

        // Case 2: [0] -> BOTH panel AND ShowToastEvent MUST show exact USD 0.00 (measured zero)
        getInvoiceDiscrepancies.emit([zeroRow]);
        await flushPromises();
        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'REV-ZERO-001',
            orderFormRef: 'OF-2026-MW20',
            discrepancyCount: 1,
            quantifiedCount: 1,
            unquantifiedCount: 0,
            totalDisputedUsd: 0,
            combinedEvidenceHash: '0000aaaa',
            markdownReport: '# Zero measured',
            jsonPayload: '{}'
        });
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="dispute-packet-panel"]').textContent).toContain('USD 0.00');
        expect(toasts[1].message).toContain('USD 0.00 pending human review');
        expect(toasts[1].message).not.toContain('N/A');

        // Case 3: [200] -> BOTH panel AND ShowToastEvent MUST show exact USD 200.00
        getInvoiceDiscrepancies.emit([quantRow]);
        await flushPromises();
        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'REV-QNT-200',
            orderFormRef: 'OF-2026-MW20',
            discrepancyCount: 1,
            quantifiedCount: 1,
            unquantifiedCount: 0,
            totalDisputedUsd: 200,
            combinedEvidenceHash: '2000bbbb',
            markdownReport: '# Quantified 200',
            jsonPayload: '{}'
        });
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="dispute-packet-panel"]').textContent).toContain('USD 200.00');
        expect(toasts[2].message).toContain('USD 200.00 pending human review');
        expect(toasts[2].message).not.toContain('partial');

        // Case 4: [null, 200] -> BOTH panel AND ShowToastEvent MUST disclose partial subtotal!
        getInvoiceDiscrepancies.emit([unqRow, quantRow]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-disputed-usd"]').textContent).toBe(
            'USD 200.00 (partial; 1 unquantified)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="total-variance-credits"]').textContent).toBe(
            '40,000 cr (partial; 1 unquantified)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="selected-claim-usd"]').textContent).toBe(
            'USD 200.00 (partial; 1 unquantified)'
        );

        generateDisputeEvidencePacket.mockResolvedValueOnce({
            packetId: 'REV-MIXED-001',
            orderFormRef: 'OF-2026-MW20',
            discrepancyCount: 2,
            quantifiedCount: 1,
            unquantifiedCount: 1,
            totalDisputedUsd: 200,
            combinedEvidenceHash: 'cafebabe',
            markdownReport: '# Partial subtotal',
            jsonPayload: '{}'
        });
        element.shadowRoot.querySelector('[data-testid="generate-packet-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="dispute-packet-panel"]').textContent).toContain(
            'USD 200.00 (partial; 1 unquantified)'
        );
        expect(toasts[3].message).toContain('USD 200.00 (partial; 1 unquantified)');

        // Case 5 (MW-20 REV-0012): Un-netted PERIOD_INVOICE_RECONCILIATION co-present with same-period row detail MUST NOT double-count (USD 200, NEVER USD 400)!
        const unnettedControl = {
            id: 'a01000000000101AAA',
            name: 'DISC-CTRL-003',
            auditPeriod: '2026-03',
            discrepancyType: 'RATE_CARD_MISMATCH',
            severity: 'MEDIUM',
            status: 'DETECTED',
            resourceApiName: 'PERIOD_INVOICE_RECONCILIATION',
            departmentCostCenter: 'UNATTRIBUTED',
            contractedCredits: 160000,
            billedCredits: 200000,
            varianceCredits: 40000,
            disputedAmountUsd: 200,
            orderFormReference: 'OF-2026-MW20',
            evidenceHash: '3333cccc',
            evidenceSummary: 'Possible variance pending human review — period control total: period billed credits (200000) exceeded Order Form baseline (160000) by 40000 credits.'
        };
        getInvoiceDiscrepancies.emit([quantRow, unnettedControl]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-disputed-usd"]').textContent).toBe(
            'USD 200.00 (excludes 1 control total)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="total-variance-credits"]').textContent).toBe(
            '40,000 cr (excludes 1 control total)'
        );

        // Case 6 (MW-20 REV-0012 & REV-0013): Netted residual PERIOD_INVOICE_RECONCILIATION preserves raw Contracted Cr (160,000),
        // distinguishes attributed (40,000) & adjusted base (200,000), and adds cleanly (USD 200 + USD 150 = USD 350.00)!
        const nettedResidual = {
            ...unnettedControl,
            id: 'a01000000000102AAA',
            contractedCredits: 160000,
            billedCredits: 230000,
            varianceCredits: 30000,
            attributedRowVarianceCredits: 40000,
            adjustedReconciliationBaseCredits: 200000,
            disputedAmountUsd: 150,
            evidenceSummary: 'Possible variance pending human review — net unexplained residual after row-level reconciliation: period billed credits (230000) exceeded Order Form baseline (160000) by 70000 total excess credits; 40000 credits are already attributed to row-level findings (adjusted reconciliation base 200000), leaving 30000 net unexplained residual credits.'
        };
        getInvoiceDiscrepancies.emit([quantRow, nettedResidual]);
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-disputed-usd"]').textContent).toBe('USD 350.00');
        expect(element.shadowRoot.querySelector('[data-testid="total-variance-credits"]').textContent).toBe('70,000 cr');
        const rowsCase6 = element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]');
        expect(rowsCase6[1].textContent).toContain('160,000');
        expect(rowsCase6[1].textContent).toContain('230,000');
        expect(rowsCase6[1].textContent).toContain('+30,000');
        const adjBaseNote = rowsCase6[1].querySelector('[data-testid="adjusted-base-note"]');
        expect(adjBaseNote).not.toBeNull();
        expect(adjBaseNote.textContent).toBe('+40,000 attributed (adj. base 200,000)');
    });
});
