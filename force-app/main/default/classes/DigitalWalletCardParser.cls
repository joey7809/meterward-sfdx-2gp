/**
 * @description Multi-card parser for Salesforce Digital Wallet standard 'computeConsumption'
 *              outputs. Parses the official 'cards' array across multiple cards, unit types,
 *              and billing periods. Returns status = 'UNVERIFIED_OR_MISSING_CARDS' with null
 *              balances whenever 'cards' is absent, empty, or malformed.
 */
public with sharing class DigitalWalletCardParser {

    public static final String STATUS_OK = 'OK';
    public static final String STATUS_UNVERIFIED = 'UNVERIFIED_OR_MISSING_CARDS';

    /**
     * @description Builds a truthful DigitalWalletCardSnapshot from computeConsumption outputs.
     * @param safeCardType Validated target card identifier (or 'ALL' to aggregate all parsed cards).
     * @param outputs      Raw output map returned by ISqlQueryGateway.invokeComputeConsumption.
     * @return Populated DigitalWalletCardSnapshot with null balances when cards are missing/malformed.
     */
    public static DigitalWalletTelemetryService.DigitalWalletCardSnapshot parseWalletSnapshot(
        String safeCardType,
        Map<String, Object> outputs
    ) {
        DigitalWalletTelemetryService.DigitalWalletCardSnapshot snapshot =
            new DigitalWalletTelemetryService.DigitalWalletCardSnapshot();
        snapshot.cardType = safeCardType;
        if (outputs == null || outputs.isEmpty() || outputs.get('available') == false) {
            String note = (outputs == null) ? null
                : DigitalWalletTelemetryHelper.readString(outputs, new List<String>{ 'reason', 'statusNote' });
            snapshot.statusNote = String.isBlank(note) ? 'Digital Wallet computeConsumption unavailable.' : note;
            return snapshot;
        }

        List<DigitalWalletTelemetryService.ConsumptionCardDetail> allCards = extractCards(outputs.get('cards'));
        if (allCards.isEmpty()) {
            snapshot.statusNote = 'Digital Wallet computeConsumption response did not include a valid cards array.';
            return snapshot;
        }

        snapshot.parsedCards = allCards;
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> matching = filterMatchingCards(allCards, safeCardType);
        if (matching.isEmpty()) {
            snapshot.statusNote = 'No Digital Wallet ConsumptionCard matched ' + safeCardType + '.';
            return snapshot;
        }

        aggregateMatchingCards(snapshot, matching);
        return snapshot;
    }

    private static List<DigitalWalletTelemetryService.ConsumptionCardDetail> extractCards(Object rawCards) {
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> parsed =
            new List<DigitalWalletTelemetryService.ConsumptionCardDetail>();
        Object candidate = deserializeIfString(rawCards);
        if (!(candidate instanceof List<Object>)) {
            return parsed;
        }
        for (Object item : (List<Object>) candidate) {
            appendParsedCard(parsed, item);
        }
        return parsed;
    }

    private static Object deserializeIfString(Object rawCards) {
        if (!(rawCards instanceof String) || String.isBlank((String) rawCards)) {
            return rawCards;
        }
        try {
            return JSON.deserializeUntyped((String) rawCards);
        } catch (Exception ex) {
            return null;
        }
    }

    private static void appendParsedCard(
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> parsed,
        Object item
    ) {
        if (!(item instanceof Map<String, Object>)) {
            return;
        }
        DigitalWalletTelemetryService.ConsumptionCardDetail detail = parseSingleCard((Map<String, Object>) item);
        if (detail != null) {
            parsed.add(detail);
        }
    }

    private static DigitalWalletTelemetryService.ConsumptionCardDetail parseSingleCard(Map<String, Object> raw) {
        Decimal entitled = DigitalWalletTelemetryHelper.readDecimal(
            raw,
            new List<String>{ 'entitledUnits', 'entitlement', 'totalEntitlement', 'entitledCredits', 'allocatedUnits' },
            null
        );
        Decimal consumed = DigitalWalletTelemetryHelper.readDecimal(
            raw,
            new List<String>{ 'consumedUnits', 'consumption', 'totalConsumption', 'consumedCredits', 'usedUnits' },
            null
        );
        if (entitled == null && consumed == null) {
            return null;
        }
        DigitalWalletTelemetryService.ConsumptionCardDetail detail =
            new DigitalWalletTelemetryService.ConsumptionCardDetail();
        detail.cardId = DigitalWalletTelemetryHelper.readString(raw, new List<String>{ 'cardId', 'id', 'consumptionCardId' });
        detail.cardName = DigitalWalletTelemetryHelper.readString(raw, new List<String>{ 'cardType', 'cardName', 'developerName', 'name' });
        detail.unitType = DigitalWalletTelemetryHelper.readString(raw, new List<String>{ 'unitType', 'unit', 'unitOfMeasure' });
        detail.periodStart = DigitalWalletTelemetryHelper.readString(raw, new List<String>{ 'periodStart', 'startDate', 'effectiveStartDate' });
        detail.periodEnd = DigitalWalletTelemetryHelper.readString(raw, new List<String>{ 'periodEnd', 'endDate', 'effectiveEndDate' });
        detail.entitledUnits = entitled;
        detail.consumedUnits = consumed;
        Decimal explicitRem = DigitalWalletTelemetryHelper.readDecimal(raw, new List<String>{ 'remainingUnits', 'remainingCredits' }, null);
        detail.remainingUnits = (explicitRem != null)
            ? explicitRem
            : ((entitled != null && consumed != null) ? Math.max(0, entitled - consumed) : null);
        return detail;
    }

    private static List<DigitalWalletTelemetryService.ConsumptionCardDetail> filterMatchingCards(
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> allCards,
        String requestedType
    ) {
        if ('ALL'.equalsIgnoreCase(requestedType)) {
            return allCards;
        }
        String targetNorm = String.valueOf(requestedType).trim().toLowerCase().replaceAll('[^a-z0-9]', '');
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> matched =
            new List<DigitalWalletTelemetryService.ConsumptionCardDetail>();
        for (DigitalWalletTelemetryService.ConsumptionCardDetail card : allCards) {
            String cardNorm = String.valueOf(card.cardName).toLowerCase().replaceAll('[^a-z0-9]', '');
            String unitNorm = String.valueOf(card.unitType).toLowerCase().replaceAll('[^a-z0-9]', '');
            if (cardNorm == targetNorm || unitNorm == targetNorm) {
                matched.add(card);
            }
        }
        return matched;
    }

    private static void aggregateMatchingCards(
        DigitalWalletTelemetryService.DigitalWalletCardSnapshot snapshot,
        List<DigitalWalletTelemetryService.ConsumptionCardDetail> matching
    ) {
        Decimal totalEntitled = 0;
        Decimal totalConsumed = 0;
        Set<String> units = new Set<String>();
        Set<String> windows = new Set<String>();

        for (DigitalWalletTelemetryService.ConsumptionCardDetail card : matching) {
            totalEntitled += (card.entitledUnits == null) ? 0 : card.entitledUnits;
            totalConsumed += (card.consumedUnits == null) ? 0 : card.consumedUnits;
            if (String.isNotBlank(card.unitType)) {
                units.add(card.unitType.trim());
            }
            if (String.isNotBlank(card.periodStart)) {
                windows.add(card.periodStart + '..' + String.valueOf(card.periodEnd));
            }
        }

        snapshot.available = true;
        snapshot.status = STATUS_OK;
        snapshot.entitledCredits = totalEntitled;
        snapshot.consumedCredits = totalConsumed;
        snapshot.remainingCredits = Math.max(0, totalEntitled - totalConsumed);
        snapshot.burnPercentage = (totalEntitled > 0) ? ((totalConsumed / totalEntitled) * 100).setScale(2) : 0;
        snapshot.estimatedRemainingUsd =
            (snapshot.remainingCredits * DigitalWalletTelemetryService.STANDARD_USD_PER_CREDIT).setScale(2);
        snapshot.unitType = units.isEmpty() ? null : String.join(new List<String>(units), ', ');
        snapshot.periodWindow = windows.isEmpty() ? null : String.join(new List<String>(windows), '; ');
        snapshot.statusNote = 'Digital Wallet telemetry synchronized across ' + matching.size() + ' card(s).';
    }
}
