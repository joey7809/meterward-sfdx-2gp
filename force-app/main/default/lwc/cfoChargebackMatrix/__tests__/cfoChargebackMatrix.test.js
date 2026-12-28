import { createElement } from 'lwc';
import CfoChargebackMatrix from 'c/cfoChargebackMatrix';
import getChargebackMatrix from '@salesforce/apex/FinOpsCommandController.getChargebackMatrix';
import exportChargebackCsv from '@salesforce/apex/FinOpsCommandController.exportChargebackCsv';
import runChargebackNow from '@salesforce/apex/FinOpsCommandController.runChargebackNow';

jest.mock(
    '@salesforce/apex',
    () => ({
        refreshApex: jest.fn(() => Promise.resolve())
    }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.getChargebackMatrix',
    () => {
        const { createApexTestWireAdapter } = require('@salesforce/sfdx-lwc-jest');
        return { default: createApexTestWireAdapter(jest.fn()) };
    },
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.exportChargebackCsv',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

jest.mock(
    '@salesforce/apex/FinOpsCommandController.runChargebackNow',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const MOCK_MATRIX = {
    billingPeriod: '2026-12',
    totalActions: 84000,
    totalFlexCredits: 1680000,
    totalAllocatedCostUsd: 8400.0,
    totalBudgetUsd: 7500.0,
    totalVarianceUsd: 900.0,
    flexPayGoAnnualUsd: 100800.0,
    profilePricingAnnualUsd: 78000.0,
    aelaThresholdAnnualUsd: 145000.0,
    recommendedContractModel: 'PROFILE_PRICING',
    estimatedAnnualSavingsUsd: 22800.0,
    focusCsvContent: '',
    rows: [
        {
            id: 'row-1',
            departmentCostCenter: 'Customer Support',
            actionCount: 52000,
            flexCredits: 1040000,
            allocatedCostUsd: 5200.0,
            budgetUsd: 4500.0,
            varianceUsd: 700.0,
            costSharePct: 61.9
        },
        {
            id: 'row-2',
            departmentCostCenter: '=Sales Ops',
            actionCount: 32000,
            flexCredits: 640000,
            allocatedCostUsd: 3200.0,
            budgetUsd: 3000.0,
            varianceUsd: 200.0,
            costSharePct: 38.1
        }
    ]
};

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-cfo-chargeback-matrix', () => {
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

    it('renders allocated totals, Flex vs Profile vs AELA comparator, and department rows', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain(
            'USD 8,400.00'
        );
        expect(element.shadowRoot.querySelector('[data-testid="annual-savings-usd"]').textContent).toContain(
            'USD 22,800.00'
        );
        expect(element.shadowRoot.querySelector('[data-testid="recommended-model-badge"]').label).toContain(
            'PROFILE_PRICING'
        );

        const rows = element.shadowRoot.querySelectorAll('[data-testid="chargeback-row"]');
        expect(rows.length).toBe(2);
    });

    it('filters rows by department search input', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        const search = element.shadowRoot.querySelector('[data-testid="department-filter"]');
        search.dispatchEvent(new CustomEvent('change', { detail: { value: 'Support' } }));
        await flushPromises();

        const rows = element.shadowRoot.querySelectorAll('[data-testid="chargeback-row"]');
        expect(rows.length).toBe(1);
        expect(rows[0].textContent).toContain('Customer Support');
    });

    it('exports OWASP formula-neutralized CSV for NetSuite/SAP and fires csvexported event', async () => {
        exportChargebackCsv.mockResolvedValue('');

        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        const exportSpy = jest.fn();
        element.addEventListener('csvexported', exportSpy);
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
        await flushPromises();

        expect(exportChargebackCsv).toHaveBeenCalledWith({ billingPeriod: '2026-12' });
        expect(exportSpy).toHaveBeenCalledTimes(1);
        expect(lastAnchor).not.toBeNull();
        expect(lastAnchor.download).toBe('finops-chargeback-2026-12-netsuite-sap.csv');
        // Verify OWASP CSV formula injection neutralization on "=Sales Ops"
        const decodedCsv = decodeURIComponent(lastAnchor.href.split(',')[1]);
        expect(decodedCsv).toContain('"\'=Sales Ops"');
    });

    it('invokes runChargebackNow when Recalculate is clicked', async () => {
        runChargebackNow.mockResolvedValue('707000000000001AAA');

        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);
        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="recalculate-btn"]').click();
        await flushPromises();

        expect(runChargebackNow).toHaveBeenCalledWith({ billingPeriod: '2026-12' });
    });

    it('displays error banner when wire fails', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.error({ body: { message: 'Chargeback snapshot read denied' } });
        await flushPromises();

        const errorBanner = element.shadowRoot.querySelector('[data-testid="chargeback-error"]');
        expect(errorBanner).not.toBeNull();
        expect(errorBanner.textContent).toContain('Chargeback snapshot read denied');
    });
});
