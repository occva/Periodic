import Foundation
import Observation

@MainActor
@Observable
final class DashboardFeature {
    private(set) var exchangeRateQuote: ExchangeRateQuote?
    private(set) var exchangeRateError: PresentedError?
    private var generation = 0
    private var loadedRequest: DashboardExchangeRateRequest?

    func loadExchangeRates(
        using client: FrankfurterExchangeRateClient,
        request: DashboardExchangeRateRequest
    ) async {
        guard loadedRequest != request else { return }

        generation &+= 1
        let currentGeneration = generation
        let currencies = request.currencies
        guard !currencies.isEmpty else {
            exchangeRateQuote = nil
            exchangeRateError = nil
            loadedRequest = request
            return
        }
        if currencies == Set([request.baseCurrency]) {
            exchangeRateQuote = ExchangeRateQuote(
                baseCurrency: request.baseCurrency,
                date: request.referenceDate.displayText,
                ratesPerBaseUnit: [request.baseCurrency: 1],
                isStale: false,
                source: .identity
            )
            exchangeRateError = nil
            loadedRequest = request
            return
        }

        do {
            let quote = try await client.latestQuote(
                baseCurrency: request.baseCurrency,
                currencies: currencies
            )
            guard currentGeneration == generation else { return }
            exchangeRateQuote = quote
            exchangeRateError = nil
            loadedRequest = request
        } catch {
            guard currentGeneration == generation else { return }
            exchangeRateQuote = nil
            exchangeRateError = PresentedError(error, title: "无法更新汇率")
        }
    }
}

struct DashboardExchangeRateRequest: Hashable, Sendable {
    let baseCurrency: CurrencyCode
    let currencies: Set<CurrencyCode>
    let referenceDate: LocalDate
    let refreshRevision: Int
}
