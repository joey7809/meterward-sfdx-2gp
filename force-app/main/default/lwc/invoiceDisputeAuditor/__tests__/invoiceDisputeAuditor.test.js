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
        evidenceHash: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        evidenceSummary: 'Simple actions billed at 20 credits instead of contracted 2 credits.'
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

    it('detects CXI/Data 360 double-billing banner and displays forensic discrepancy totals', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        const cxiBanner = element.shadowRoot.querySelector('[data-testid="cxi-double-billing-banner"]');
        expect(cxiBanner).not.toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="cxi-overcharge-usd"]').textContent).toContain(
            'USD 2,100.00'
        );
        expect(element.shadowRoot.querySelector('[data-testid="total-disputed-usd"]').textContent).toContain(
            'USD 2,350.00'
        );

        const rows = element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]');
        expect(rows.length).toBe(2);
    });

    it('filters discrepancies by severity combobox', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        document.body.appendChild(element);

        getInvoiceDiscrepancies.emit(MOCK_DISCREPANCIES);
        await flushPromises();

        const sevFilter = element.shadowRoot.querySelector('[data-testid="severity-filter"]');
        sevFilter.dispatchEvent(new CustomEvent('change', { detail: { value: 'CRITICAL' } }));
        await flushPromises();

        const rows = element.shadowRoot.querySelectorAll('[data-testid="discrepancy-row"]');
        expect(rows.length).toBe(1);
        expect(rows[0].textContent).toContain('CXI_DATA_360_DOUBLE_BILLING');
    });

    it('generates Forensic Dispute Evidence Packet and downloads Markdown & JSON artifacts', async () => {
        generateDisputeEvidencePacket.mockResolvedValue({
            packetId: 'FDP-202612-001',
            orderFormRef: 'OF-2026-00412',
            generatedAt: '2026-12-28T15:30:00Z',
            discrepancyCount: 2,
            totalDisputedUsd: 2350.0,
            combinedEvidenceHash: 'abc123sha256digest',
            markdownReport: '# Forensic Dispute Packet FDP-202612-001\nClaim: USD 2,350.00',
            jsonPayload: '{"packetId":"FDP-202612-001","totalDisputedUsd":2350}'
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

        expect(generateDisputeEvidencePacket).toHaveBeenCalledWith({
            discrepancyIds: ['a01000000000001AAA', 'a01000000000002AAA'],
            orderFormRef: 'OF-2026-00412'
        });
        expect(packetSpy).toHaveBeenCalledTimes(1);

        const panel = element.shadowRoot.querySelector('[data-testid="dispute-packet-panel"]');
        expect(panel).not.toBeNull();
        expect(panel.textContent).toContain('FDP-202612-001');

        element.shadowRoot.querySelector('[data-testid="download-packet-md-btn"]').click();
        expect(lastAnchor.download).toBe('FDP-202612-001.md');

        element.shadowRoot.querySelector('[data-testid="download-packet-json-btn"]').click();
        expect(lastAnchor.download).toBe('FDP-202612-001.json');
    });

    it('renders accessible error alert when Apex wire or packet generation fails', async () => {
        const element = createElement('c-invoice-dispute-auditor', {
            is: InvoiceDisputeAuditor
        });
        document.body.appendChild(element);

        getInvoiceDiscrepancies.error({ body: { message: 'Discrepancy object inaccessible' } });
        await flushPromises();

        const errorEl = element.shadowRoot.querySelector('[data-testid="auditor-error"]');
        expect(errorEl).not.toBeNull();
        expect(errorEl.textContent).toContain('Discrepancy object inaccessible');
    });
});
