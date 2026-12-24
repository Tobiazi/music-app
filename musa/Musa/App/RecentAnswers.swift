import Foundation

/// Answers of the last few minutes by what was asked, so asking for the same
/// thing again shows it at once.
struct RecentAnswers<Answer> {
    private var kept: [String: (answer: Answer, at: Date)] = [:]
    private let limit: Int
    private let maxAge: TimeInterval

    init(limit: Int, maxAge: TimeInterval) {
        self.limit = limit
        self.maxAge = maxAge
    }

    /// Nil when nothing was kept or it's too old.
    func answer(for question: String, at now: Date = Date()) -> Answer? {
        kept[question].flatMap { now.timeIntervalSince($0.at) < maxAge ? $0.answer : nil }
    }

    /// Drops the oldest one when there are too many.
    mutating func keep(_ answer: Answer, for question: String, at now: Date = Date()) {
        kept[question] = (answer, now)
        if kept.count > limit, let oldest = kept.min(by: { $0.value.at < $1.value.at }) {
            kept[oldest.key] = nil
        }
    }
}
