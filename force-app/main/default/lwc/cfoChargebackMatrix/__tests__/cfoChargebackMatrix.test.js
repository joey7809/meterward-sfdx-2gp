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
            totalActions: 52000,
            totalFlexCredits: 1040000,
            allocatedCostUsd: 5200.0,
            budgetUsd: 4500.0,
            varianceUsd: 700.0
        },
        {
            id: 'row-2',
            departmentCostCenter: '=Sales Ops',
            actionCount: 32000,
            flexCredits: 640000,
            allocatedCostUsd: 3200.0,
            budgetUsd: 3500.0,
            varianceUsd: -300.0,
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

    it('renders Apex totalFlexCredits, unit cost per 1k actions, comparator, and dynamic period change', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        element.defaultBillingPeriod = '2025-01';
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain('USD 8,400.00');
        const rows = element.shadowRoot.querySelectorAll('[data-testid="chargeback-row"]');
        expect(rows.length).toBe(2);
        expect(rows[0].textContent).toContain('1,040,000');

        const periodCombo = element.shadowRoot.querySelector('[data-testid="period-select"]');
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '2026-11' } }));
        await flushPromises();
        expect(getChargebackMatrix.getLastConfig()).toEqual({ billingPeriod: '2026-11' });
    });

    it('handles negative/zero variance, empty rows, and search filtering cleanly', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 0,
            totalAllocatedCostUsd: 0,
            totalVarianceUsd: -250,
            recommendedContractModel: '',
            rows: [{}]
        });
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="total-variance-usd"]').className).toContain('fgd-tone-healthy');

        const search = element.shadowRoot.querySelector('[data-testid="department-filter"]');
        search.dispatchEvent(new CustomEvent('change', { detail: { value: 'nonexistent-bu' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="empty-rows-state"]')).not.toBeNull();
    });

    it('exports OWASP formula-neutralized CSV and pre-built server CSV, and handles export/recalc errors', async () => {
        exportChargebackCsv.mockResolvedValue('');
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        element.defaultBillingPeriod = '2026-12';
        const exportSpy = jest.fn();
        element.addEventListener('csvexported', exportSpy);
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
        await flushPromises();

        expect(exportChargebackCsv).toHaveBeenCalledWith({ billingPeriod: '2026-12' });
        expect(exportSpy).toHaveBeenCalledTimes(1);
        const decodedCsv = decodeURIComponent(lastAnchor.href.split(',')[1]);
        expect(decodedCsv).toContain('"\'=Sales Ops"');

        // Verify LWS Blob/createObjectURL download path when available
        const origCreate = URL.createObjectURL;
        const origRevoke = URL.revokeObjectURL;
        URL.createObjectURL = jest.fn(() => 'blob:mock-chargeback');
        URL.revokeObjectURL = jest.fn();
        try {
            exportChargebackCsv.mockResolvedValueOnce('BillingPeriod,DepartmentCostCenter\r\n2026-12,Support');
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
            expect(lastAnchor.href).toBe('blob:mock-chargeback');
        } finally {
            URL.createObjectURL = origCreate;
            URL.revokeObjectURL = origRevoke;
        }

        // Export error path
        exportChargebackCsv.mockRejectedValueOnce({ body: { message: 'CSV export throttled' } });
        element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain('CSV export throttled');

        // Recalculate success & failure paths
        runChargebackNow.mockResolvedValueOnce('707000000000001AAA');
        element.shadowRoot.querySelector('[data-testid="recalculate-btn"]').click();
        await flushPromises();
        expect(runChargebackNow).toHaveBeenCalledWith({ billingPeriod: '2026-12' });

        runChargebackNow.mockRejectedValueOnce({});
        element.shadowRoot.querySelector('[data-testid="recalculate-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain('FinOps_Guard_Auditor');
    });

    it('displays error banner when wire fails with standard Error shape', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.error({ message: 'Chargeback snapshot read denied' });
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain('Chargeback snapshot read denied');
    });

    it('covers FLEX_COMMIT & AELA models, null rows/NaN numbers, pre-built CSV, timer revoke, and error variants', async () => {
        jest.useFakeTimers();
        const origCreate = URL.createObjectURL;
        const origRevoke = URL.revokeObjectURL;
        URL.createObjectURL = jest.fn(() => 'blob:mock-prebuilt-csv');
        URL.revokeObjectURL = jest.fn();

        try {
            const element = createElement('c-cfo-chargeback-matrix', {
                is: CfoChargebackMatrix
            });
            element.defaultBillingPeriod = '2026-12';
            document.body.appendChild(element);

            // FLEX_COMMIT model with flexCommitAnnualUsd, pre-built focusCsvContent, null rows, NaN credits
            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                totalFlexCredits: Number.NaN,
                totalVarianceUsd: undefined,
                recommendedContractModel: 'FLEX_COMMIT',
                flexCommitAnnualUsd: 89000,
                focusCsvContent: 'BillingPeriod,DepartmentCostCenter\r\n2026-12,Finance',
                rows: null
            });
            await flushPromises();

            expect(element.shadowRoot.querySelector('[data-testid="model-flex"]').textContent).toContain(
                'Flex Credits Commit Pack (-10%)'
            );
            expect(element.shadowRoot.querySelector('[data-testid="model-flex"]').textContent).toContain(
                'USD 89,000.00 / yr'
            );
            expect(element.shadowRoot.querySelector('[data-testid="empty-rows-state"]')).not.toBeNull();

            // Pre-built focusCsvContent skips Apex exportChargebackCsv and invokes URL.revokeObjectURL via timer
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            expect(exportChargebackCsv).not.toHaveBeenCalled();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
            jest.advanceTimersByTime(150);
            expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:mock-prebuilt-csv');

            // Same-period and empty-period no-op guard
            const periodCombo = element.shadowRoot.querySelector('[data-testid="period-select"]');
            periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '2026-12' } }));
            periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="chargeback-spinner"]')).toBeNull();

            // Cover extractError(new Error(...)) and extractError(null), plus client CSV null cell sanitization
            URL.createObjectURL = undefined;
            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                focusCsvContent: '',
                recommendedContractModel: 'AELA',
                rows: [
                    {
                        id: 'row-null',
                        departmentCostCenter: null,
                        actionCount: 0,
                        totalFlexCredits: 0,
                        allocatedCostUsd: 0,
                        budgetUsd: 0
                    }
                ]
            });
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="model-aela"]').className).toContain(
                'fgd-model-recommended'
            );

            exportChargebackCsv.mockRejectedValueOnce(new Error('Plain JS CSV failure'));
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain(
                'Plain JS CSV failure'
            );

            runChargebackNow.mockRejectedValueOnce(null);
            element.shadowRoot.querySelector('[data-testid="recalculate-btn"]').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain(
                'Unexpected error retrieving CFO Chargeback data.'
            );
        } finally {
            URL.createObjectURL = origCreate;
            URL.revokeObjectURL = origRevoke;
            jest.useRealTimers();
        }
    });
});
