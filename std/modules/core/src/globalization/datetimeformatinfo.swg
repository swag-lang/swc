#global namespace Globalization
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Selects the component order of a short date.
public enum DateOrder
{
    MonthDayYear     // Month, day, then year.
    DayMonthYear     // Day, month, then year.
    YearMonthDay     // Year, month, then day.
}

// Provides culture-specific names and patterns for dates and times.
//
// A pattern spells `dddd` for the day name, `MMMM` for the month name, `yyyy` for the year,
// `MM` and `M` for the month, `dd` and `d` for the day, `HH` and `H` for the 24-hour clock,
// `h` for the 12-hour clock, `mm` for the minutes, `ss` for the seconds, and `tt` for the AM or
// PM designator. `/` and `:` stand for `dateSeparator` and `timeSeparator`, and every other
// character is copied as is.
public struct DateTimeFormatInfo
{
    public
    {
        // Full month names borrowed from the culture profile.
        monthNames: [12] string = [
            "January", "February", "March",
            "April", "May", "June",
            "July", "August", "September",
            "October", "November", "December"]

        // Full day names borrowed from the culture profile.
        dayNames: [7] string = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

        shortDatePattern: string = "MM/dd/yyyy"             // Human-readable short-date pattern.
        longDatePattern:  string = "dddd, MMMM d, yyyy"     // Human-readable long-date pattern.
        shortTimePattern: string = "h:mm tt"                // Human-readable short-time pattern.
        longTimePattern:  string = "h:mm:ss tt"             // Human-readable long-time pattern.
        dateSeparator:    u8     = '/'                      // Separator used by short numeric dates.
        timeSeparator:    u8     = ':'                      // Separator used by clock values.
        dateOrder:        DateOrder                         // Component order used by short dates.
        uses24Hour:       bool                              // Whether clock values use a 24-hour cycle.
        amDesignator:     string = "AM"                     // Suffix used before noon in a 12-hour cycle.
        pmDesignator:     string = "PM"                     // Suffix used from noon in a 12-hour cycle.
    }
}

public impl DateTimeFormatInfo
{
    // Returns the localized full name of a month numbered from 1 through 12.
    mtd const monthName(month: u16)->string
    {
        Swag.assert(month >= 1 and month <= 12, "month is outside the supported range")
        return .monthNames[month - 1]
    }

    // Returns the localized full name of a day of the week.
    //
    // Panics when `day` is outside the supported range.
    mtd const dayName(day: Time.DayOfWeek)->string
    {
        Swag.assert(cast(u32, day) < .dayNames.count, "day is outside the supported range")
        return .dayNames[cast(u32, day)]
    }

    // Writes dates as day, month, year and times on the 24-hour clock.
    internal mtd useDayFirst24Hour(longDatePattern: string, dateSeparator = '/'_u8)
        where .longDatePattern keeps longDatePattern
    {
        .shortDatePattern = "dd/MM/yyyy"
        .longDatePattern  = longDatePattern
        .shortTimePattern = "HH:mm"
        .longTimePattern  = "HH:mm:ss"
        .dateSeparator    = dateSeparator
        .dateOrder        = .DayMonthYear
        .uses24Hour       = true
    }

    // Returns the pattern element `pattern` starts with: a field name, or one byte.
    private func nextElement(pattern: string)->string
    {
        for name in ["dddd", "MMMM", "yyyy", "HH", "MM", "dd", "mm", "ss", "tt"] where Utf8.startsWith(pattern, name)
        {
            return pattern[until name.count]
        }

        return pattern[until 1]
    }

    internal mtd const formatPattern(value: Time.DateTime, pattern: string)->String
    {
        var result: #returntype
        var index = 0_u64
        while index < pattern.count
        {
            let element = nextElement(pattern[index to])
            index += element.count
            switch element
            {
            case "dddd": result.append(.dayName(value.dayOfWeek()))
            case "MMMM": result.append(.monthName(value.month))
            case "yyyy": result.append(Format.toString("%{04}", value.year))
            case "HH":   result.append(Format.toString("%{02}", value.hour))
            case "MM":   result.append(Format.toString("%{02}", value.month))
            case "dd":   result.append(Format.toString("%{02}", value.day))
            case "mm":   result.append(Format.toString("%{02}", value.minute))
            case "ss":   result.append(Format.toString("%{02}", value.second))
            case "tt":   result.append(value.hour < 12 ? .amDesignator : .pmDesignator)
            case "h":    result.append(Format.toString("%", value.hour % 12 ? value.hour % 12 : 12))
            case "H":    result.append(Format.toString("%", value.hour))
            case "M":    result.append(Format.toString("%", value.month))
            case "d":    result.append(Format.toString("%", value.day))
            case "/":    result.append(.dateSeparator)
            case ":":    result.append(.timeSeparator)
            default:     result.append(element)
            }
        }

        return result
    }

    // Formats a date using a long or short pattern.
    //
    // The long flag selects the long pattern; otherwise, the short pattern is used.
    mtd const formatDate(value: Time.DateTime, long = false)->String
    {
        Swag.assert(value.isValid(), "cannot format an invalid date")
        return .formatPattern(value, long ? .longDatePattern : .shortDatePattern)
    }

    // Formats a time using a long or short pattern.
    //
    // The withSeconds flag selects the long pattern; otherwise, the short pattern is used.
    mtd const formatTime(value: Time.DateTime, withSeconds = true)->String
    {
        Swag.assert(value.isValid(), "cannot format an invalid time")
        return .formatPattern(value, withSeconds ? .longTimePattern : .shortTimePattern)
    }

    // Formats a date and time separated by one space.
    mtd const formatDateTime(value: Time.DateTime, longDate = false, withSeconds = true)->String
    {
        var result = .formatDate(value, longDate)
        result.append(' '_u8)
        result.append(.formatTime(value, withSeconds))
        return result
    }
}
