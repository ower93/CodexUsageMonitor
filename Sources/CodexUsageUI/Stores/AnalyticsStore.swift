import Combine
import Foundation

@MainActor
final class AnalyticsStore: ObservableObject {
    @Published var filter: AnalyticsFilter {
        didSet {
            guard filter != oldValue else { return }
            if filter.period != oldValue.period || filter.customStart != oldValue.customStart ||
                filter.customEnd != oldValue.customEnd || filter.model != oldValue.model {
                selectedDay = nil
            }
            guard !isPreview else { return }
            if let value = try? JSONEncoder().encode(filter) { defaults.set(value, forKey: "analytics.filters.v2") }
        }
    }
    @Published var selectedDay: String?
    @Published private(set) var data = AnalyticsData() {
        didSet { invalidateResults() }
    }
    private(set) var modelChoices = [String]()
    private struct Cache {
        let filter: AnalyticsFilter
        let day: Date
        let calendar: Calendar
        let result: AnalyticsResult
    }
    // At most the full range and one selected day. Never retain an entry per hover.
    private var summary: Cache?
    private var focus: Cache?

    private func invalidateResults() {
        summary = nil
        focus = nil
        modelChoices = Set(data.records.lazy.map { $0.value.model }).sorted()
    }
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private let defaults: UserDefaults
    private let database: AnalyticsDatabase
    private let isPreview: Bool

    init(defaults: UserDefaults = .standard, databaseURL: URL = AnalyticsDatabase.defaultURL, previewData: AnalyticsData? = nil) {
        self.defaults = defaults
        database = AnalyticsDatabase(url: databaseURL)
        isPreview = previewData != nil
        filter = defaults.data(forKey: "analytics.filters.v2").flatMap { try? JSONDecoder().decode(AnalyticsFilter.self, from: $0) } ?? AnalyticsFilter()
        if let previewData {
            data = previewData
            filter = AnalyticsFilter()
            filter.period = .last30Days
            invalidateResults()
        }
    }

    private func cached(_ query: AnalyticsFilter, focused: Bool) -> AnalyticsResult {
        let now = Date()
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        if let hit = focused ? focus : summary, hit.filter == query, hit.day == day, hit.calendar == calendar {
            return hit.result
        }
        let fresh = Cache(filter: query, day: day, calendar: calendar,
                          result: AnalyticsEngine.summarize(data, filter: query, now: now, calendar: calendar))
        if focused { focus = fresh } else { summary = fresh }
        return fresh.result
    }

    var result: AnalyticsResult { cached(filter, focused: false) }
    var focusedResult: AnalyticsResult {
        guard let selectedDay else { return result }
        var selected = filter
        selected.period = .custom
        selected.customStart = selectedDay
        selected.customEnd = selectedDay
        return cached(selected, focused: true)
    }

    func reload() async {
        guard !isLoading, !isPreview else { return }
        isLoading = true
        defer { isLoading = false }
        let database = database
        let fingerprint = data.fingerprint
        let worker = Task.detached(priority: .utility) { try database.readIfChanged(since: fingerprint) }
        do {
            let value = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            if let value { data = value }
            if error != nil { error = nil }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "analytics-database-unavailable"
        }
    }
}
