import Foundation

/// Parses and formats human-entered working durations for inline duration editing.
public enum DurationParser {
    /// Maximum accepted duration (1,000 hours) to avoid nonsensical dates.
    public static let maxDurationSeconds: Double = 1_000 * 3600

    /// Formats a duration in seconds as `HH:MM` (rounded to the nearest minute).
    public static func formatHHMM(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "00:00" }
        let clamped = min(Double(Int.max / 2), max(0, seconds))
        let totalMinutes = Int(round(clamped / 60.0))
        return String(format: "%02d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    /// Parses flexible duration text into seconds.
    ///
    /// Accepted formats:
    /// - Colon notation: `"1:30"`, `"01:30"`, `":45"`, `"0:05"`, `"1:30:00"`
    /// - Unit notation: `"1h 30m"`, `"1h30m"`, `"1h 30"`, `"1.5h"`, `"90m"`, `"45 min"`, `"2 hours"`, `"30s"`
    /// - Decimal hours: `"1.5"`, `"0.25"`, `".5"`, `"2.0"`
    /// - Plain integer minutes: `"45"`, `"90"`, `"15"`, `"120"`
    ///
    /// Returns `nil` for empty, negative, malformed, or out-of-range input.
    public static func parseSeconds(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.contains("-") else { return nil }

        let result: Double?
        if trimmed.contains(":") {
            result = parseColonNotation(trimmed)
        } else if trimmed.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) {
            result = parseUnitNotation(trimmed)
        } else if trimmed.contains(".") {
            result = parseDecimalHours(trimmed)
        } else {
            result = parsePlainMinutes(trimmed)
        }

        guard let seconds = result,
              seconds.isFinite,
              seconds >= 0,
              seconds <= maxDurationSeconds else {
            return nil
        }
        return seconds
    }

    /// Steps a duration up (`direction > 0`) or down (`direction < 0`) to the next/previous
    /// `stepMinutes` boundary (default 15 minutes), clamped to `[minSeconds, maxDurationSeconds]`.
    public static func steppedSeconds(
        from currentSeconds: Double,
        direction: Int,
        stepMinutes: Int = 15,
        minSeconds: Double = 60
    ) -> Double {
        let safeSeconds = currentSeconds.isFinite ? min(maxDurationSeconds, max(0, currentSeconds)) : 0
        let step = max(1, stepMinutes)
        let currentMinutes = Int(round(safeSeconds / 60.0))
        let safeMinSeconds = minSeconds.isFinite ? min(maxDurationSeconds, max(0, minSeconds)) : 0
        let minMinutes = Int(ceil(safeMinSeconds / 60.0))

        let nextMinutes: Int
        if direction > 0 {
            nextMinutes = ((currentMinutes / step) + 1) * step
        } else if direction < 0 {
            if currentMinutes % step == 0 {
                nextMinutes = currentMinutes - step
            } else {
                nextMinutes = (currentMinutes / step) * step
            }
        } else {
            nextMinutes = currentMinutes
        }

        let clampedMinutes = max(minMinutes, nextMinutes)
        return min(maxDurationSeconds, Double(clampedMinutes) * 60.0)
    }

    // MARK: - Private Parsers

    private static func parseColonNotation(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }

        // Hours part may be empty for shorthand like ":30"
        let hours: Int
        if parts[0].isEmpty {
            hours = 0
        } else {
            guard isASCIIUnsignedInt(parts[0]), let h = Int(parts[0]) else { return nil }
            hours = h
        }

        guard !parts[1].isEmpty, isASCIIUnsignedInt(parts[1]), let minutes = Int(parts[1]), minutes < 60 else {
            return nil
        }

        if parts.count == 2 {
            return Double(hours) * 3600.0 + Double(minutes) * 60.0
        } else {
            guard !parts[2].isEmpty, isASCIIUnsignedInt(parts[2]), let secs = Int(parts[2]), secs < 60 else {
                return nil
            }
            return Double(hours) * 3600.0 + Double(minutes) * 60.0 + Double(secs)
        }
    }

    private static func parseUnitNotation(_ text: String) -> Double? {
        var index = text.startIndex
        var totalSeconds: Double = 0
        var tokenCount = 0
        var sawHours = false
        var sawMinutes = false
        var sawSeconds = false

        while index < text.endIndex {
            // Skip whitespace and (between tokens) at most one comma separator
            var sawSeparator = false
            var commaCount = 0
            while index < text.endIndex && (text[index].isWhitespace || text[index] == ",") {
                if text[index] == "," {
                    commaCount += 1
                    if tokenCount == 0 || commaCount > 1 {
                        return nil
                    }
                }
                sawSeparator = true
                index = text.index(after: index)
            }
            if index == text.endIndex {
                // Reject trailing commas (e.g. "1h 30m,")
                if commaCount > 0 { return nil }
                break
            }

            // Read number (digits and at most one decimal point)
            let numStart = index
            var dotCount = 0
            var digitCount = 0
            while index < text.endIndex {
                let ch = text[index]
                if ch.isASCII && ch.isNumber {
                    digitCount += 1
                    index = text.index(after: index)
                } else if ch == "." && dotCount == 0 {
                    dotCount += 1
                    index = text.index(after: index)
                } else {
                    break
                }
            }
            guard digitCount > 0, let value = Double(text[numStart..<index]) else {
                return nil
            }

            // Skip whitespace between number and unit
            while index < text.endIndex && text[index].isWhitespace {
                index = text.index(after: index)
            }

            // Read alphabetic unit
            let unitStart = index
            while index < text.endIndex && text[index].isLetter {
                index = text.index(after: index)
            }
            let unit = String(text[unitStart..<index])

            switch unit {
            case "h", "hr", "hrs", "hour", "hours":
                guard !sawHours else { return nil }
                sawHours = true
                totalSeconds += value * 3600.0
            case "m", "min", "mins", "minute", "minutes":
                guard !sawMinutes else { return nil }
                sawMinutes = true
                totalSeconds += value * 60.0
            case "s", "sec", "secs", "second", "seconds":
                guard !sawSeconds else { return nil }
                sawSeconds = true
                totalSeconds += value
            case "":
                // Allow shorthand like "1h 30" -> 1h 30m, but require a separator before bare minutes
                guard sawHours && !sawMinutes && !sawSeconds && sawSeparator && dotCount == 0 else { return nil }
                sawMinutes = true
                totalSeconds += value * 60.0
            default:
                return nil
            }

            tokenCount += 1
        }

        return tokenCount > 0 ? round(totalSeconds) : nil
    }

    private static func parseDecimalHours(_ text: String) -> Double? {
        var dotCount = 0
        var digitCount = 0
        for ch in text {
            if ch.isASCII && ch.isNumber {
                digitCount += 1
            } else if ch == "." {
                dotCount += 1
                if dotCount > 1 { return nil }
            } else {
                return nil
            }
        }
        guard digitCount > 0, let hours = Double(text) else { return nil }
        return round(hours * 3600.0)
    }

    private static func parsePlainMinutes(_ text: String) -> Double? {
        guard isASCIIUnsignedInt(text[...]), let minutes = Int(text) else { return nil }
        return Double(minutes) * 60.0
    }

    private static func isASCIIUnsignedInt(_ sub: Substring) -> Bool {
        !sub.isEmpty && sub.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
