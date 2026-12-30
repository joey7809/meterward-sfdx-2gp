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
    billingPeriodStart: '2026-12-01T00:00:00Z',
    billingPeriodEnd: '2027-01-01T00:00:00Z',
    totalActions: 84000,
    totalFlexCredits: 1680000,
    totalAllocatedCostUsd: 8400.0,
    totalUnattributedCredits: 20000,
    totalUnattributedUsd: 100.0,
    totalBudgetUsd: 7500.0,
    totalVarianceUsd: 900.0,
    comparisonBasis: 'ILLUSTRATIVE_ESTIMATE',
    modelAssumptionsSummary: 'ILLUSTRATIVE_ESTIMATE — Configurable assumptions applied.',
    flexPayGoAnnualUsd: 100800.0,
    profilePricingAnnualUsd: 78000.0,
    aelaThresholdAnnualUsd: 145000.0,
    recommendedContractModel: 'PROFILE_PRICING_UE',
    estimatedAnnualSavingsUsd: 22800.0,
    exportDisclaimer: 'Estimated Allocation CSV (FOCUS-Aligned — Reconcile Against Invoice Before ERP Import)',
    focusCsvContent: '',
    rows: [
        {
            id: 'row-1',
            departmentCostCenter: 'Customer Support',
            businessUnit: 'Customer Operations',
            botApiName: 'Agentforce_Service_Agent',
            totalActions: 52000,
            totalFlexCredits: 1040000,
            allocatedCostUsd: 5200.0,
            budgetUsd: 4500.0,
            varianceUsd: 700.0
        },
        {
            id: 'row-2',
            departmentCostCenter: '=Sales Ops',
            businessUnit: 'Revenue & Sales',
            botApiName: 'Agentforce_SDR_Outbound',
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

    it('renders allocated totals, unattributed spend disclosure, illustrative disclaimer, and dynamic period change', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        element.defaultBillingPeriod = '2025-01';
        document.body.appendChild(element);

        getChargebackMatrix.emit(MOCK_MATRIX);
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain('USD 8,400.00');
        expect(element.shadowRoot.querySelector('[data-testid="export-disclaimer-text"]').textContent).toContain(
            'Estimated Allocation CSV (FOCUS-Aligned — Reconcile Against Invoice Before ERP Import)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="unattributed-banner"]').textContent).toContain('UNATTRIBUTED');
        expect(element.shadowRoot.querySelector('[data-testid="recommended-model-badge"]').label).toContain('ILLUSTRATIVE_ESTIMATE');
        const rows = element.shadowRoot.querySelectorAll('[data-testid="chargeback-row"]');
        expect(rows.length).toBe(2);
        expect(rows[0].textContent).toContain('1,040,000');

        const periodCombo = element.shadowRoot.querySelector('[data-testid="period-select"]');
        periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '2026-11' } }));
        await flushPromises();
        expect(getChargebackMatrix.getLastConfig()).toEqual({ billingPeriod: '2026-11' });
    });

    it('handles negative/zero variance, UNATTRIBUTED fallback row, and search filtering cleanly', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 0,
            totalAllocatedCostUsd: 0,
            totalUnattributedCredits: 0,
            totalUnattributedUsd: 0,
            totalVarianceUsd: -250,
            recommendedContractModel: '',
            comparisonBasis: '',
            modelAssumptionsSummary: '',
            exportDisclaimer: '',
            rows: [{}]
        });
        await flushPromises();

        expect(element.shadowRoot.querySelector('[data-testid="total-variance-usd"]').className).toContain('fgd-tone-healthy');
        expect(element.shadowRoot.querySelector('[data-testid="unattributed-banner"]')).toBeNull();
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-row"]').textContent).toContain('UNATTRIBUTED');

        const search = element.shadowRoot.querySelector('[data-testid="department-filter"]');
        search.dispatchEvent(new CustomEvent('change', { detail: { value: 'nonexistent-bu' } }));
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="empty-rows-state"]')).not.toBeNull();
    });

    it('exports unified 16-col FOCUS 1.0 CSV with BillingPeriodEnd, OWASP neutralization, and strict LWS-safe text/plain Blob MIME type', async () => {
        exportChargebackCsv.mockResolvedValue('');
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        element.defaultBillingPeriod = '2026-12';
        const exportSpy = jest.fn();
        element.addEventListener('csvexported', exportSpy);
        document.body.appendChild(element);

        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            billingPeriodStart: '',
            billingPeriodEnd: ''
        });
        await flushPromises();

        // Fallback data URI path (when URL.createObjectURL is unavailable)
        element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
        await flushPromises();

        expect(exportChargebackCsv).toHaveBeenCalledWith({ billingPeriod: '2026-12' });
        expect(exportSpy).toHaveBeenCalledTimes(1);
        expect(lastAnchor.href.startsWith('data:text/plain,')).toBe(true);
        expect(lastAnchor.href).not.toContain('charset=');
        const decodedCsv = decodeURIComponent(lastAnchor.href.split(',')[1]);
        expect(decodedCsv).toContain(
            'BillingPeriodStart,BillingPeriodEnd,ChargeCategory,SubAccountName,BusinessUnit,ResourceName,ConsumedQuantity,ConsumedUnit,BilledCost,BudgetUSD,VarianceUSD,BillingCurrency,ContractRecommendation,FlexAnnualUSD,ProfileAnnualUSD,AELAFloorUSD'
        );
        expect(decodedCsv).toContain('"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z"');
        expect(decodedCsv).toContain('"\'=Sales Ops"');

        // MW-22: LWS Blob path MUST strictly use 'text/plain' with ZERO ';charset=' parameter
        const origCreate = URL.createObjectURL;
        const origRevoke = URL.revokeObjectURL;
        let capturedBlob = null;
        URL.createObjectURL = jest.fn((blobArg) => {
            capturedBlob = blobArg;
            return 'blob:mock-chargeback';
        });
        URL.revokeObjectURL = jest.fn();
        try {
            exportChargebackCsv.mockResolvedValueOnce(
                'BillingPeriodStart,BillingPeriodEnd\n"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z"'
            );
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            expect(URL.createObjectURL).toHaveBeenCalledTimes(1);
            expect(capturedBlob.type).toBe('text/plain');
            expect(capturedBlob.type).not.toContain('charset');
            expect(lastAnchor.href).toBe('blob:mock-chargeback');
        } finally {
            URL.createObjectURL = origCreate;
            URL.revokeObjectURL = origRevoke;
        }

        exportChargebackCsv.mockRejectedValueOnce({ body: { message: 'CSV export throttled' } });
        element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-error"]').textContent).toContain('CSV export throttled');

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
        let capturedBlob = null;
        URL.createObjectURL = jest.fn((blobArg) => {
            capturedBlob = blobArg;
            return 'blob:mock-prebuilt-csv';
        });
        URL.revokeObjectURL = jest.fn();

        try {
            const element = createElement('c-cfo-chargeback-matrix', {
                is: CfoChargebackMatrix
            });
            element.defaultBillingPeriod = '2026-12';
            document.body.appendChild(element);

            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                totalFlexCredits: Number.NaN,
                totalVarianceUsd: undefined,
                recommendedContractModel: 'FLEX_COMMIT_PACK',
                flexCommitAnnualUsd: 89000,
                focusCsvContent: 'BillingPeriodStart,BillingPeriodEnd\n"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z"',
                rows: null
            });
            await flushPromises();

            expect(element.shadowRoot.querySelector('[data-testid="model-flex"]').textContent).toContain(
                'Flex Credits Commit Pack (Illustrative)'
            );
            expect(element.shadowRoot.querySelector('[data-testid="model-flex"]').textContent).toContain(
                'USD 89,000.00 / yr'
            );
            expect(element.shadowRoot.querySelector('[data-testid="empty-rows-state"]')).not.toBeNull();

            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            expect(exportChargebackCsv).not.toHaveBeenCalled();
            expect(capturedBlob.type).toBe('text/plain');
            jest.advanceTimersByTime(150);
            expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:mock-prebuilt-csv');

            const periodCombo = element.shadowRoot.querySelector('[data-testid="period-select"]');
            periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '2026-12' } }));
            periodCombo.dispatchEvent(new CustomEvent('change', { detail: { value: '' } }));
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="chargeback-spinner"]')).toBeNull();

            URL.createObjectURL = undefined;
            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                focusCsvContent: '',
                flexPayGoAnnualUsd: undefined,
                profilePricingAnnualUsd: undefined,
                aelaThresholdAnnualUsd: undefined,
                recommendedContractModel: 'AELA_ENTERPRISE',
                rows: [
                    {
                        id: 'row-null',
                        departmentCostCenter: null,
                        actionCount: 0,
                        totalFlexCredits: 0,
                        allocatedCostUsd: 0,
                        budgetUsd: 0
                    },
                    {
                        id: 'row-named-no-bu',
                        departmentCostCenter: 'CC-3000-ENG',
                        totalActions: 100,
                        totalFlexCredits: 2000,
                        allocatedCostUsd: 10,
                        budgetUsd: 20
                    }
                ]
            });
            await flushPromises();
            expect(element.shadowRoot.querySelector('[data-testid="model-aela"]').className).toContain(
                'fgd-model-recommended'
            );

            // Export fallback CSV using server-supplied billingPeriodStart / billingPeriodEnd + null-safe numeric defaults
            exportChargebackCsv.mockResolvedValueOnce('');
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            const fallbackCsv = decodeURIComponent(lastAnchor.href.split(',')[1]);
            expect(fallbackCsv).toContain('"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z"');
            expect(fallbackCsv).toContain('"Enterprise Platform"');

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

    it('MW-19 REV-0002 regression: unifies filtered vs unfiltered CSV export scope and exact exported row count across both origins', async () => {
        const origCreate = URL.createObjectURL;
        URL.createObjectURL = undefined;
        try {
            const element = createElement('c-cfo-chargeback-matrix', {
                is: CfoChargebackMatrix
            });
            element.defaultBillingPeriod = '2026-12';
            const exportedEvents = [];
            element.addEventListener('csvexported', (evt) => exportedEvents.push(evt.detail));
            document.body.appendChild(element);

            // Server CSV has BOTH Support + Sales (2 data rows)
            const prebuiltTwoRows = [
                'BillingPeriodStart,BillingPeriodEnd,ChargeCategory,SubAccountName,BusinessUnit,ResourceName,ConsumedQuantity,ConsumedUnit,BilledCost,BudgetUSD,VarianceUSD,BillingCurrency,ContractRecommendation,FlexAnnualUSD,ProfileAnnualUSD,AELAFloorUSD',
                '"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z","Usage","Customer Support","Customer Operations","Agentforce_Service_Agent",1040000.0000,"FlexCredits",5200.00,4500.00,700.00,"USD","PROFILE_PRICING_UE",100800.00,78000.00,145000.00',
                '"2026-12-01T00:00:00Z","2027-01-01T00:00:00Z","Usage","\'=Sales Ops","Revenue & Sales","Agentforce_SDR_Outbound",640000.0000,"FlexCredits",3200.00,3500.00,-300.00,"USD","PROFILE_PRICING_UE",100800.00,78000.00,145000.00'
            ].join('\n');

            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                focusCsvContent: prebuiltTwoRows
            });
            await flushPromises();

            // 1. Unfiltered with server CSV -> exports 2 rows, announces 2
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            let decoded = decodeURIComponent(lastAnchor.href.split(',')[1]);
            expect(decoded.trim().split('\n').length).toBe(3); // 1 header + 2 rows
            expect(exportedEvents[0].rowCount).toBe(2);
            expect(exportedEvents[0].isFiltered).toBe(false);

            // 2. Filtered to "Sales" with prebuilt server CSV -> MUST export ONLY 1 row (Sales) and announce 1!
            const search = element.shadowRoot.querySelector('[data-testid="department-filter"]');
            search.dispatchEvent(new CustomEvent('change', { detail: { value: 'Sales' } }));
            await flushPromises();
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            decoded = decodeURIComponent(lastAnchor.href.split(',')[1]);
            expect(decoded.trim().split('\n').length).toBe(2); // 1 header + 1 row
            expect(decoded).toContain('Sales Ops');
            expect(decoded).not.toContain('Customer Support');
            expect(exportedEvents[1].rowCount).toBe(1);
            expect(exportedEvents[1].isFiltered).toBe(true);

            // 3. Filtered to "Sales" with EMPTY server CSV -> identical 1 row exported and announced
            getChargebackMatrix.emit({
                ...MOCK_MATRIX,
                focusCsvContent: ''
            });
            await flushPromises();
            exportChargebackCsv.mockResolvedValueOnce('');
            element.shadowRoot.querySelector('[data-testid="export-csv-btn"]').click();
            await flushPromises();
            decoded = decodeURIComponent(lastAnchor.href.split(',')[1]);
            expect(decoded.trim().split('\n').length).toBe(2);
            expect(decoded).toContain('Sales Ops');
            expect(decoded).not.toContain('Customer Support');
            expect(exportedEvents[2].rowCount).toBe(1);
            expect(exportedEvents[2].isFiltered).toBe(true);
        } finally {
            URL.createObjectURL = origCreate;
        }
    });

    it('MW-18 REV-0011 & REV-0012 regression: renders N/A when totalActions is null/0 (never USD 0.00 / 1k) and computes partial measured unit cost for mixed rows', async () => {
        const element = createElement('c-cfo-chargeback-matrix', {
            is: CfoChargebackMatrix
        });
        document.body.appendChild(element);

        // 1. All-null actions (USD 500, totalActions: null) -> N/A actions AND Unit Cost: N/A (NEVER USD 0.00 / 1k!)
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: null,
            totalAllocatedCostUsd: 500,
            rows: [
                {
                    id: 'row-unmeasured',
                    departmentCostCenter: 'UNATTRIBUTED',
                    businessUnit: 'Unattributed (Pending Allocation)',
                    botApiName: 'Agentforce_Service_Agent',
                    totalActions: null,
                    totalFlexCredits: 100000,
                    allocatedCostUsd: 500,
                    budgetUsd: 1000,
                    varianceUsd: -500
                }
            ]
        });
        await flushPromises();

        const tileNull = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileNull).toContain('N/A actions');
        expect(tileNull).toContain('Unit Cost: N/A');
        expect(tileNull).not.toContain('USD 0.00 / 1k');

        // 2. Mixed rows: Row 1 (10,000 actions, USD 250) + Row 2 (null actions, USD 250) = USD 500 total
        //    MUST compute unit cost strictly over measured subset: USD 25.00 / 1k (partial: 1/2 rows measured) — NEVER USD 50.00 / 1k!
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 10000,
            totalAllocatedCostUsd: 500,
            measuredActionsCostUsd: 250,
            measuredActionRowCount: 1,
            unmeasuredActionRowCount: 1,
            rows: [
                {
                    id: 'row-measured',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    totalActions: 10000,
                    totalFlexCredits: 50000,
                    allocatedCostUsd: 250,
                    budgetUsd: 500,
                    varianceUsd: -250
                },
                {
                    id: 'row-null-actions',
                    departmentCostCenter: 'UNATTRIBUTED',
                    businessUnit: 'Unattributed (Pending Allocation)',
                    botApiName: 'Agentforce_Legacy_Agent',
                    totalActions: null,
                    totalFlexCredits: 50000,
                    allocatedCostUsd: 250,
                    budgetUsd: 500,
                    varianceUsd: -250
                }
            ]
        });
        await flushPromises();

        const tileMixed = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileMixed).toContain('10,000 (partial: 1/2 rows) actions');
        expect(tileMixed).toContain('Unit Cost: USD 25.00 / 1k (partial: 1/2 rows measured)');
        expect(tileMixed).not.toContain('USD 50.00 / 1k');

        // 3. Fully measured control: USD 500 / 10,000 actions -> exact USD 50.00 / 1k without partial suffix
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 10000,
            totalAllocatedCostUsd: 500,
            rows: [
                {
                    id: 'row-full-measured',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    totalActions: 10000,
                    totalFlexCredits: 100000,
                    allocatedCostUsd: 500,
                    budgetUsd: 500,
                    varianceUsd: 0
                }
            ]
        });
        await flushPromises();

        const tileFull = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileFull).toContain('10,000 actions');
        expect(tileFull).toContain('Unit Cost: USD 50.00 / 1k');
        expect(tileFull).not.toContain('partial:');

        // 4. DTO fallback (empty rows array) carrying partial counts + zero-denominator fallback
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 10000,
            totalAllocatedCostUsd: 500,
            measuredActionsCostUsd: 250,
            measuredActionRowCount: 1,
            unmeasuredActionRowCount: 1,
            rows: []
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: USD 25.00 / 1k (partial: 1/2 rows measured)'
        );

        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 0,
            totalAllocatedCostUsd: 500,
            rows: []
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: N/A'
        );

        // 5. MW-18 REV-0013: Single merged snapshot row (same month, cost center & bot aggregating 2 DLO rows:
        //    10,000 actions / USD 250 + null actions / USD 250 = USD 500 allocated, USD 250 measured)
        //    MUST preserve USD 500.00 allocated AND show USD 25.00 / 1k (partial: 1/2 rows measured) — identical to 2-bot split!
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 10000,
            totalAllocatedCostUsd: 500,
            measuredActionsCostUsd: 250,
            measuredActionRowCount: 1,
            unmeasuredActionRowCount: 1,
            rows: [
                {
                    id: 'row-merged-same-bot',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    totalActions: 10000,
                    measuredActionsCostUsd: 250,
                    measuredActionRows: 1,
                    unmeasuredActionRows: 1,
                    totalFlexCredits: 100000,
                    allocatedCostUsd: 500,
                    budgetUsd: 1000,
                    varianceUsd: -500
                }
            ]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain('USD 500.00');
        const tileMerged = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileMerged).toContain('10,000 (partial: 1/2 rows) actions');
        expect(tileMerged).toContain('Unit Cost: USD 25.00 / 1k (partial: 1/2 rows measured)');
        expect(tileMerged).not.toContain('USD 50.00 / 1k');
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-row"]').textContent).toContain(
            '10,000 (partial: 1/2 rows)'
        );

        // 6. MW-18 REV-0013 fallback: If breakdown cost is missing on a partial merged row, unit cost MUST be N/A (never USD 50.00 / 1k!)
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            totalActions: 10000,
            totalAllocatedCostUsd: 500,
            rows: [
                {
                    id: 'row-merged-no-cost-breakdown',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    totalActions: 10000,
                    measuredActionsCostUsd: null,
                    measuredActionRows: 1,
                    unmeasuredActionRows: 1,
                    totalFlexCredits: 100000,
                    allocatedCostUsd: 500,
                    budgetUsd: 1000,
                    varianceUsd: -500
                }
            ]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: N/A'
        );

        // 7. MW-18 REV-0014 non-DLO fallback: 10 GUARDRAIL_ALLOW decision attempts totaling USD 1.00 estimated
        //    MUST preserve USD 1.00 with explicit ESTIMATED_DECISION_ATTEMPT origin, show Unit Cost: N/A (NEVER USD 100.00 / 1k),
        //    and NEVER display 10 as measured actions!
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'ESTIMATED_DECISION_ATTEMPT',
            totalActions: null,
            measuredActionsCostUsd: 0,
            measuredActionRowCount: 0,
            unmeasuredActionRowCount: 10,
            totalEstimatedAttempts: 10,
            estimatedFallbackCostUsd: 1.0,
            totalFlexCredits: 200,
            totalAllocatedCostUsd: 1.0,
            rows: [
                {
                    id: 'row-decision-attempt-only',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    allocationSource: 'ESTIMATED_DECISION_ATTEMPT',
                    estimatedAttemptCount: 10,
                    totalActions: null,
                    measuredActionsCostUsd: 0,
                    measuredActionRows: 0,
                    unmeasuredActionRows: 10,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                }
            ]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain('USD 1.00');
        expect(element.shadowRoot.querySelector('[data-testid="estimated-source-banner"]').textContent).toContain(
            'ESTIMATED_DECISION_ATTEMPT'
        );
        expect(element.shadowRoot.querySelector('[data-testid="estimated-source-banner"]').textContent).toContain(
            '10 pre-execution guardrail decision attempt(s)'
        );
        const tileEstOnly = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileEstOnly).toContain('N/A (10 est. attempts — unconfirmed) actions');
        expect(tileEstOnly).toContain('Unit Cost: N/A');
        expect(tileEstOnly).not.toContain('USD 100.00 / 1k');
        expect(tileEstOnly).not.toContain('(10 actions');
        const estRowText = element.shadowRoot.querySelector('[data-testid="chargeback-row"]').textContent;
        expect(estRowText).toContain('N/A (10 est. attempts)');
        expect(element.shadowRoot.querySelector('[data-testid="row-source-label"]').textContent).toContain(
            'Est. Decision Attempt (No DLO)'
        );

        // 8. MW-18 REV-0014 DTO-only (rows: []) fallback & mixed DLO + Estimated rows coverage
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'ESTIMATED_DECISION_ATTEMPT',
            totalActions: 10,
            totalEstimatedAttempts: 10,
            estimatedFallbackCostUsd: 1.0,
            totalAllocatedCostUsd: 1.0,
            rows: []
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: N/A'
        );

        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'MIXED_DLO_AND_ESTIMATED',
            totalActions: 10000,
            measuredActionsCostUsd: 250,
            measuredActionRowCount: 1,
            unmeasuredActionRowCount: 1,
            totalEstimatedAttempts: null,
            estimatedFallbackCostUsd: 1.0,
            totalAllocatedCostUsd: 251,
            rows: [
                {
                    id: 'row-dlo-confirmed',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    allocationSource: 'TELEMETRY_DLO',
                    totalActions: 10000,
                    measuredActionsCostUsd: 250,
                    measuredActionRows: 1,
                    unmeasuredActionRows: 0,
                    totalFlexCredits: 50000,
                    allocatedCostUsd: 250,
                    budgetUsd: 500,
                    varianceUsd: -250
                },
                {
                    id: 'row-est-no-count',
                    departmentCostCenter: 'CC-1100-SALES',
                    businessUnit: 'Revenue & Sales',
                    botApiName: 'Agentforce_SDR_Outbound',
                    allocationSource: 'ESTIMATED_DECISION_ATTEMPT',
                    estimatedAttemptCount: null,
                    totalActions: 99,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                }
            ]
        });
        await flushPromises();
        const tileMixedEst = element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent;
        expect(tileMixedEst).toContain('10,000 (partial: 1/2 rows) actions');
        expect(tileMixedEst).toContain('Unit Cost: USD 25.00 / 1k (partial: 1/2 rows measured)');
        const mixedRows = element.shadowRoot.querySelectorAll('[data-testid="chargeback-row"]');
        expect(mixedRows[1].textContent).toContain('N/A (est. attempts only)');

        // 9. MW-18 REV-0015 legacy upgrade safeguard: UNVERIFIED_LEGACY snapshot (blank Allocation_Source__c on pre-upgrade record)
        //    MUST render Unit Cost: N/A and N/A (legacy — recalculate), NEVER USD 100.00 / 1k!
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'UNVERIFIED_LEGACY',
            totalActions: null,
            measuredActionsCostUsd: 0,
            measuredActionRowCount: 0,
            unmeasuredActionRowCount: 1,
            estimatedFallbackCostUsd: 0,
            totalEstimatedAttempts: null,
            totalFlexCredits: 200,
            totalAllocatedCostUsd: 1.0,
            rows: [
                {
                    id: 'row-legacy-unverified',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    allocationSource: 'UNVERIFIED_LEGACY',
                    totalActions: 10,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                }
            ]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-allocated-usd"]').textContent).toContain('USD 1.00');
        expect(element.shadowRoot.querySelector('[data-testid="estimated-source-banner"]').textContent).toContain(
            'UNVERIFIED_LEGACY'
        );
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: N/A'
        );
        expect(element.shadowRoot.querySelector('[data-testid="chargeback-row"]').textContent).toContain(
            'N/A (legacy — recalculate)'
        );
        expect(element.shadowRoot.querySelector('[data-testid="row-source-label"]').textContent).toContain(
            'Unverified Legacy Snapshot (Recalculate)'
        );

        // DTO-only UNVERIFIED_LEGACY (rows: [])
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'UNVERIFIED_LEGACY',
            totalActions: 10,
            totalAllocatedCostUsd: 1.0,
            rows: []
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: N/A'
        );

        // 10. MW-18 REV-0016 mixed TELEMETRY_DLO + UNVERIFIED_LEGACY banner scope precision
        //     Measured DLO subset keeps USD 25.00 / 1k AND banner clarifies N/A applies only to the legacy portion!
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'MIXED_DLO_AND_ESTIMATED',
            totalActions: 10000,
            measuredActionsCostUsd: 250,
            measuredActionRowCount: 1,
            unmeasuredActionRowCount: 1,
            estimatedFallbackCostUsd: 0,
            totalEstimatedAttempts: null,
            totalAllocatedCostUsd: 251.0,
            rows: [
                {
                    id: 'row-dlo-mixed-legacy',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    allocationSource: 'TELEMETRY_DLO',
                    totalActions: 10000,
                    measuredActionsCostUsd: 250,
                    measuredActionRows: 1,
                    unmeasuredActionRows: 0,
                    totalFlexCredits: 50000,
                    allocatedCostUsd: 250,
                    budgetUsd: 500,
                    varianceUsd: -250
                },
                {
                    id: 'row-legacy-mixed',
                    departmentCostCenter: 'CC-1100-SALES',
                    businessUnit: 'Revenue & Sales',
                    botApiName: 'Agentforce_SDR_Outbound',
                    allocationSource: 'UNVERIFIED_LEGACY',
                    totalActions: 10,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                }
            ]
        });
        await flushPromises();
        expect(element.shadowRoot.querySelector('[data-testid="total-actions-unit-cost"]').textContent).toContain(
            'Unit Cost: USD 25.00 / 1k (partial: 1/2 rows measured)'
        );
        const mixedLegacyBanner = element.shadowRoot.querySelector('[data-testid="estimated-source-banner"]').textContent;
        expect(mixedLegacyBanner).toContain('UNVERIFIED_LEGACY');
        expect(mixedLegacyBanner).toContain('unit cost for the legacy portion is N/A and excluded from the measured DLO unit cost');

        // Also cover mixed ESTIMATED_DECISION_ATTEMPT + UNVERIFIED_LEGACY combined disclosure branch
        getChargebackMatrix.emit({
            ...MOCK_MATRIX,
            allocationSource: 'MIXED_DLO_AND_ESTIMATED',
            totalActions: null,
            measuredActionsCostUsd: 0,
            measuredActionRowCount: 0,
            unmeasuredActionRowCount: 2,
            estimatedFallbackCostUsd: 1.0,
            totalEstimatedAttempts: 10,
            totalAllocatedCostUsd: 2.0,
            rows: [
                {
                    id: 'row-est-both',
                    departmentCostCenter: 'CC-2100-SERVICE',
                    businessUnit: 'Customer Operations',
                    botApiName: 'Agentforce_Service_Agent',
                    allocationSource: 'ESTIMATED_DECISION_ATTEMPT',
                    estimatedAttemptCount: 10,
                    totalActions: null,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                },
                {
                    id: 'row-leg-both',
                    departmentCostCenter: 'CC-1100-SALES',
                    businessUnit: 'Revenue & Sales',
                    botApiName: 'Agentforce_SDR_Outbound',
                    allocationSource: 'UNVERIFIED_LEGACY',
                    totalActions: null,
                    totalFlexCredits: 200,
                    allocatedCostUsd: 1.0,
                    budgetUsd: 100,
                    varianceUsd: -99
                }
            ]
        });
        await flushPromises();
        const combinedBanner = element.shadowRoot.querySelector('[data-testid="estimated-source-banner"]').textContent;
        expect(combinedBanner).toContain('ESTIMATED_DECISION_ATTEMPT');
        expect(combinedBanner).toContain('An additional USD 1.00 originates from UNVERIFIED_LEGACY snapshots');
    });
});
