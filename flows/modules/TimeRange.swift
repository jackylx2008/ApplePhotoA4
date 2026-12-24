import Foundation

struct ExportError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct TimeRange: Equatable {
    var start: Date
    var end: Date
    var wholeDays = true

    static func recent(_ days: Int = 1, ending now: Date = Date(), calendar: Calendar = .current) -> Self {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        return Self(start: start, end: tomorrow.addingTimeInterval(-60))
    }

    // 界面包含结束日 / 结束分钟，用下一个日历单位的起点作开区间上界。
    func bounds(calendar: Calendar = .current) throws -> Range<Date> {
        let unit: Calendar.Component = wholeDays ? .day : .minute
        guard let lower = calendar.dateInterval(of: unit, for: start)?.start,
              let upper = calendar.dateInterval(of: unit, for: end)?.end, lower < upper else {
            throw ExportError("开始时间不能晚于结束时间。")
        }
        return lower..<upper
    }

    var filename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = wholeDays ? "yyyy-MM-dd" : "yyyy-MM-dd_HHmm"
        let first = formatter.string(from: start), last = formatter.string(from: end)
        return "照片_" + (first == last ? first : "\(first)_至_\(last)") + ".pdf"
    }
}
