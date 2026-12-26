import Foundation

/// Pure preparation shared by Calendar export and deterministic regression checks.
enum WorkoutCalendarPlan {
    static func startDate(after date: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
    }

    static func eventTitle(_ title: String, on date: Date, calendar: Calendar = .current) -> String {
        let weekday = calendar.component(.weekday, from: date) - 1
        var english = Calendar(identifier: .gregorian)
        english.locale = Locale(identifier: "en_US_POSIX")
        for symbols in [calendar.weekdaySymbols, calendar.shortWeekdaySymbols, english.weekdaySymbols, english.shortWeekdaySymbols] {
            for symbol in symbols {
                guard let range = title.range(of: symbol, options: [.anchored, .caseInsensitive]) else { continue }
                let suffix = title[range.upperBound...]
                guard suffix.isEmpty || suffix.first.map({ ":–—- ".contains($0) }) == true else { continue }
                return symbols[weekday] + suffix
            }
        }
        return title
    }

    /// Parse workout days from markdown plan
    static func parseWorkoutDays(from text: String) -> [(title: String, details: String)] {
        var workoutDays: [(String, String)] = []

        let lines = text.components(separatedBy: .newlines)
        var currentDay: String?
        var currentDetails: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { continue }

            let lowerLine = trimmed.lowercased()

            // Check if this is a day header (e.g., "### Day 1:", "- Day 1:", "Day 1:")
            if let dayMatch = dayTitle(from: trimmed, forCalendar: true) {
                if let day = currentDay, !currentDetails.isEmpty {
                    let cleanedDetails = normalizeDetails(currentDetails)
                    workoutDays.append((day, cleanedDetails))
                }

                currentDay = dayMatch
                currentDetails = []
            } else if lowerLine.contains("training plan") || lowerLine.contains("workout:") ||
                        lowerLine.contains("week 1") || lowerLine.contains("this week") {
                continue
            } else if currentDay != nil && !trimmed.hasPrefix("#") {
                let cleaned = trimmed.replacingOccurrences(of: "**", with: "")
                if !cleaned.isEmpty {
                    currentDetails.append(cleaned)
                }
            }
        }

        if let day = currentDay, !currentDetails.isEmpty {
            let cleanedDetails = normalizeDetails(currentDetails)
            workoutDays.append((day, cleanedDetails))
        }

        return workoutDays
    }

    private static let dayPatterns = [
        // "### Day 1: Title" or "## Day 1" (1-6 hash marks)
        "^#{1,6}\\s*\\*{0,2}\\s*Day\\s+(\\d+)\\s*\\*{0,2}\\s*[:\\-–]?\\s*(.*)$",
        // "- Day 1: Title" or "• Day 1" (bullet lists)
        "^[-•*]\\s*\\*{0,2}\\s*Day\\s+(\\d+)\\s*\\*{0,2}\\s*[:\\-–]?\\s*(.*)$",
        // "1. Day 1: Title" (numbered lists)
        "^\\d+\\.\\s*\\*{0,2}\\s*Day\\s+(\\d+)\\s*\\*{0,2}\\s*[:\\-–]?\\s*(.*)$",
        // "**Day 1: Title**" (bold without prefix)
        "^\\*{2}\\s*Day\\s+(\\d+)\\s*[:\\-–]?\\s*(.*)\\*{0,2}$",
        // "Day 1: Title" (no prefix at all)
        "^Day\\s+(\\d+)\\s*[:\\-–]?\\s*(.*)$",
        // "### Week 1, Day 1: Title" or "Week 1 - Day 1"
        "^#{0,6}\\s*\\*{0,2}\\s*Week\\s*\\d+[,:\\-–\\s]+Day\\s+(\\d+)\\s*\\*{0,2}\\s*[:\\-–]?\\s*(.*)$",
        // Weekday patterns: "### Monday: Title"
        "^#{1,6}\\s*\\*{0,2}\\s*(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|Mon|Tue|Wed|Thu|Fri|Sat|Sun)\\s*\\*{0,2}\\s*[:\\-–](.*)$",
        // Weekday bullet: "- Monday: Title"
        "^[-•*]\\s*\\*{0,2}\\s*(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|Mon|Tue|Wed|Thu|Fri|Sat|Sun)\\s*\\*{0,2}\\s*[:\\-–](.*)$",
        // Weekday no prefix: "Monday: Title" or "**Monday: Title**"
        "^\\*{0,2}\\s*(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|Mon|Tue|Wed|Thu|Fri|Sat|Sun)\\s*\\*{0,2}\\s*[:\\-–](.*)$"
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    static func dayTitle(from line: String, forCalendar: Bool) -> String? {
        let range = NSRange(line.startIndex..., in: line)
        for pattern in dayPatterns {
            guard let match = pattern.firstMatch(in: line, range: range),
                  let dayRange = Range(match.range(at: 1), in: line),
                  let titleRange = Range(match.range(at: 2), in: line) else { continue }
            let day = String(line[dayRange])
            let title = line[titleRange].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
            let label: String
            if forCalendar {
                label = day.first?.isNumber == true ? "Day \(day)" : day.capitalized
            } else {
                label = day
            }
            return title.isEmpty ? label : "\(label): \(title)"
        }
        return nil
    }

    /// Normalize day details: if any non-rest content exists, drop 'Rest Day'/'Active Recovery' lines; otherwise keep a single rest label
    private static func normalizeDetails(_ details: [String]) -> String {
        let tokens: [(String, String)] = details.map { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            // Remove bullet markers for comparison but keep original
            var s = t
            if s.hasPrefix("- ") { s.removeFirst(2) }
            if s.hasPrefix("• ") { s.removeFirst(2) }
            return (t, s.lowercased().trimmingCharacters(in: .whitespaces))
        }

        let hasTraining = tokens.contains { (_, low) in
            !low.isEmpty && (
                (low != "rest day" &&
                 low != "active recovery" &&
                 !low.starts(with: "rest") &&
                 !low.starts(with: "light")) ||
                low.contains("compound") ||
                low.contains("accessory") ||
                low.contains("cardio") ||
                low.contains("sets")
            )
        }

        if hasTraining {
            // Keep all training-related lines, clean up bullet markers consistently
            let kept = tokens.compactMap { (orig, low) -> String? in
                if low == "rest day" || low == "active recovery" { return nil }
                var line = orig
                if !line.hasPrefix("• ") && !line.hasPrefix("- ") {
                    line = "• " + line
                }
                return line
            }
            return kept.joined(separator: "\n")
        } else {
            if tokens.contains(where: { $0.1.contains("active recovery") }) { return "Active Recovery" }
            if tokens.contains(where: { $0.1.contains("rest") }) { return "Rest Day" }
            return details.joined(separator: "\n")
        }
    }
}
