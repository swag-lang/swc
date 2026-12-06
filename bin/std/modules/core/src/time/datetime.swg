#global public
#global namespace Time

using Errors

// English month names, used for formatting and parsing.
internal const MonthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

// English day names, used for formatting and parsing.
internal const DayOfWeekNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

// Identifies a day of the week.
enum DayOfWeek
{
    Sunday    = 0
    Monday    = 1
    Tuesday   = 2
    Wednesday = 3
    Thursday  = 4
    Friday    = 5
    Saturday  = 6
}

internal const DayOfWeekValues: [7] DayOfWeek = [
    .Sunday, .Monday, .Tuesday, .Wednesday, .Thursday, .Friday, .Saturday]

// Selects the text layout [[Core.Time.DateTime.toString]] produces.
enum DateTimeFormat
{
    DateIso           // 'YYYY-MM-DD'
    TimeIso           // 'HH:MM:SS'
    TimeIsoMs         // 'HH:MM:SS.ZZZ'
    TimeIsoHm         // 'HH:MM'
    Date              // 'DAYOFWEEK MONTH DAY YYYY'
    DateTime          // 'DAYOFWEEK MONTH DAY YYYY HH:MM:SS'
    DateTimeMs        // 'DAYOFWEEK MONTH DAY YYYY HH:MM:SS.ZZZ'
    DateTimeIso       // 'YYYY-MM-DD HH:MM:SS'
    DateTimeIsoMs     // 'YYYY-MM-DD HH:MM:SS.ZZZ'
    DateTimeIsoHm     // 'YYYY-MM-DD HH:MM'
}

internal enum WallClockKind
{
    Utc
    Local
}

internal struct WallClockFields
{
    year:        u16
    month:       u16
    day:         u16
    hour:        u16
    minute:      u16
    second:      u16
    millisecond: u16
}

// Stores a calendar date and a time of day, without a time zone.
#[Swag.Operators(opEquals, opCompare), Serialization.Final]
struct DateTime
{
    public
    {
        year:        u16     // Year component (1 to 9999)
        month:       u16     // Month component (1 to 12)
        day:         u16     // Day component (1 to 31 depending on the month)
        hour:        u16     // Hour component (0 to 23)
        minute:      u16     // Minute component (0 to 59)
        second:      u16     // Second component (0 to 59)
        millisecond: u16     // Millisecond component (0 to 999)
    }
}

impl DateTime
{
    internal mtd setWallClock(fields: WallClockFields)
    {
        .year        = fields.year
        .month       = fields.month
        .day         = fields.day
        .hour        = fields.hour
        .minute      = fields.minute
        .second      = fields.second
        .millisecond = fields.millisecond
    }

    // Returns the current UTC date and time.
    func utcNow()->DateTime
    {
        var result: #returntype
        result.setWallClock(readWallClock(.Utc))
        return result
    }

    // Returns this date and time, read as UTC, in the local time zone.
    //
    // The offset is the one in force on that date, daylight saving included, so a file written in
    // winter reads in winter time in summer. A value the system cannot convert is returned as is.
    mtd const toLocal()->DateTime
    {
        var result: #returntype
        result.setWallClock(localWallClock(WallClockFields{.year, .month, .day, .hour, .minute, .second, .millisecond}))
        return result
    }

    // Returns the current local date and time.
    func now()->DateTime
    {
        var result: #returntype
        result.setWallClock(readWallClock(.Local))
        return result
    }

    // Replaces this value with the current local date and time.
    mtd setNow()
    {
        .setWallClock(readWallClock(.Local))
    }

    // Returns whether every component is in range and the day exists in its month.
    mtd const isValid()->bool
    {
        if not .isDateValid()
        {
            return false
        }

        if .hour >= 24
        {
            return false
        }

        if .minute >= 60
        {
            return false
        }

        if .second >= 60
        {
            return false
        }

        if .millisecond >= 1000
        {
            return false
        }

        return true
    }

    private mtd const isDateValid()->bool
    {
        if .year == 0 or .year > 9999
        {
            return false
        }

        if .month == 0 or .month > 12
        {
            return false
        }

        if .day == 0 or .day > daysInMonth(.year, .month)
        {
            return false
        }

        return true
    }

    // Returns the day of the week of this date. Panics when the date components are invalid.
    mtd const dayOfWeek()->DayOfWeek
    {
        Swag.assert(.isDateValid(), "invalid date")

        // Count from March so the leap day falls at the end of the year.
        let marchMonth: u32 = (.month + 9) % 12
        let marchYear:  u32 = .year - marchMonth / 10
        var dayNumber       = 365 * marchYear + #wrap marchYear / 4 + #wrap marchYear / 400 +
                              #wrap (marchMonth * 306 + 5) / 10 + #wrap .day - 1 - #wrap marchYear / 100
        dayNumber += 3
        return DayOfWeekValues[dayNumber % 7]
    }

    // Returns the English name of `month`, numbered from 1 to 12.
    //
    // Panics when `month` is outside that range.
    func monthName(month: u16)->string
    {
        Swag.assert(month >= 1 and month <= 12)
        return MonthNames[month - 1]
    }

    // Returns the English name of `day`.
    //
    // Panics when `day` is outside the supported range.
    func dayOfWeekName(day: DayOfWeek)->string
    {
        Swag.assert(cast(u32, day) < DayOfWeekNames.count, "day is outside the supported range")
        return DayOfWeekNames[cast(u32, day)]
    }

    // Parses an 8-bit unsigned integer from the buffer and adds the consumed bytes to `eat`.
    internal func parseU8(buf: *string, eat: *u32)->u16 fail
    {
        let {value, eat: consumedBytes, ovf} = try StrConv.parseU8(deref buf)
        if ovf
        {
            fail SyntaxError{}
        }

        deref eat += consumedBytes
        deref buf = Tokenize.eatCount(deref buf, cast(u64, consumedBytes))
        return value
    }

    // Parses a 16-bit unsigned integer from the buffer and adds the consumed bytes to `eat`.
    internal func parseU16(buf: *string, eat: *u32)->u16 fail
    {
        let {value, eat: consumedBytes, ovf} = try StrConv.parseU16(deref buf)
        if ovf
        {
            fail SyntaxError{}
        }

        deref eat += consumedBytes
        deref buf = Tokenize.eatCount(deref buf, cast(u64, consumedBytes))
        return value
    }

    // Parses the separator `sep` from the buffer and adds the consumed byte to `eat`.
    internal func parseSep(buf: *string, sep: u8, eat: *u32) fail
    {
        let view = deref buf
        if not view.count or view[0] != sep
        {
            fail SyntaxError{}
        }

        deref buf = Tokenize.eatCount(view, 1)
        deref eat += 1
    }

    // Consumes one exact English name and returns its index in the supplied family.
    private func parseName(buf: *string, names: [..] const string, eat: *u32)->u64 fail
    {
        for name, index in names
        {
            let length = name.count
            if (deref buf)[until Math.min((deref buf).count, length)] != name
            {
                continue
            }

            deref buf = Tokenize.eatCount(deref buf, length)
            deref eat += cast(u32, length)
            return index
        }

        fail SyntaxError{}
    }

    // Parses a date, optionally followed by a time, at the start of `str` and returns it with the number of bytes consumed.
    //
    // The date is either `YYYY-MM-DD` or `DAYOFWEEK MONTH DAY YYYY` with English names. An
    // optional time follows after one space as `HH:MM`, optionally with `:SS` and a fractional
    // part. One or more fractional digits may follow the minutes or seconds; the first three are
    // used as milliseconds, fewer digits are padded with zeroes, and extras are consumed but
    // ignored. These are the layouts [[Core.Time.DateTime.toString]] writes with three digits.
    // `eat` gives the number of input bytes consumed, leaving any suffix unparsed. With
    // `checkDate`, the weekday must match the date and every component must be in range. Fails
    // with a [[Core.Errors.SyntaxError]] otherwise.
    func parse(str: string, checkDate = true)->{ value: DateTime, eat: u32 } fail
    {
        var result: #returntype
        var buf = str

        if not buf.count
        {
            fail SyntaxError{}
        }

        if buf.count >= 1 and
           Latin1.isLetter(buf[0])
        {
            let dayOfWeek = DayOfWeekValues[try parseName(ref buf, DayOfWeekNames, ref result.eat)]
            try parseSep(ref buf, ' ', ref result.eat)
            result.value.month = cast(u16, (try parseName(ref buf, MonthNames, ref result.eat))) + 1

            try parseSep(ref buf, ' ', ref result.eat)
            result.value.day = try parseU8(ref buf, ref result.eat)
            try parseSep(ref buf, ' ', ref result.eat)
            result.value.year = try parseU16(ref buf, ref result.eat)

            // Validate the date before using it to check the written weekday.
            if checkDate and
               (not result.value.isValid() or dayOfWeek != result.value.dayOfWeek())
            {
                fail SyntaxError{}
            }
        }
        else if buf.count >= 10 and
                Latin1.isDigit(buf[0]) and
                Latin1.isDigit(buf[1]) and
                Latin1.isDigit(buf[2]) and
                Latin1.isDigit(buf[3]) and
                buf[4] == '-' and
                Latin1.isDigit(buf[5]) and
                Latin1.isDigit(buf[6]) and
                buf[7] == '-' and
                Latin1.isDigit(buf[8]) and
                Latin1.isDigit(buf[9])
        {
            result.value.year = try parseU16(ref buf, ref result.eat)
            try parseSep(ref buf, '-', ref result.eat)
            result.value.month = try parseU8(ref buf, ref result.eat)
            try parseSep(ref buf, '-', ref result.eat)
            result.value.day = try parseU8(ref buf, ref result.eat)
        }
        else
        {
            fail SyntaxError{}
        }

        if buf.count >= 6 and
           buf[0] == ' ' and
           Latin1.isDigit(buf[1]) and
           Latin1.isDigit(buf[2]) and
           buf[3] == ':' and
           Latin1.isDigit(buf[4]) and
           Latin1.isDigit(buf[5])
        {
            try parseSep(ref buf, ' ', ref result.eat)
        }

        // Time
        if buf.count >= 5 and
           Latin1.isDigit(buf[0]) and
           Latin1.isDigit(buf[1]) and
           buf[2] == ':' and
           Latin1.isDigit(buf[3]) and
           Latin1.isDigit(buf[4])
        {
            result.value.hour = try parseU8(ref buf, ref result.eat)
            try parseSep(ref buf, ':', ref result.eat)
            result.value.minute = try parseU8(ref buf, ref result.eat)

            // Seconds
            if buf.count >= 3 and
               buf[0] == ':' and
               Latin1.isDigit(buf[1]) and
               Latin1.isDigit(buf[2])
            {
                try parseSep(ref buf, ':', ref result.eat)
                result.value.second = try parseU8(ref buf, ref result.eat)
            }

            // Milliseconds
            if buf.count >= 2 and
               buf[0] == '.' and
               Latin1.isDigit(buf[1])
            {
                try parseSep(ref buf, '.', ref result.eat)
                var fraction       = 0_u16
                var fractionDigits = 0_u8
                while buf.count and Latin1.isDigit(buf[0])
                {
                    if fractionDigits < 3
                    {
                        fraction       = fraction * 10 + cast(u16, (buf[0] - '0'))
                        fractionDigits += 1
                    }

                    buf        = Tokenize.eatCount(buf, 1)
                    result.eat += 1
                }

                // Normalize the first three fractional digits to milliseconds.
                while fractionDigits < 3
                {
                    fraction       *= 10
                    fractionDigits += 1
                }

                result.value.millisecond = fraction
            }
        }

        if checkDate and not result.value.isValid()
        {
            fail SyntaxError{}
        }

        return result
    }

    // Formats this value using the layout `fmt` selects.
    //
    // The named `Date`, `DateTime`, and `DateTimeMs` layouts require a valid calendar date and
    // panic otherwise. Numeric layouts format the stored components without validating them.
    mtd const toString(fmt = DateTimeFormat.DateTime)->String
    {
        switch #complete fmt
        {
        case .DateIso:   return Format.toString("%-%{02}-%{02}", .year, .month, .day)
        case .TimeIso:   return Format.toString("%{02}:%{02}:%{02}", .hour, .minute, .second)
        case .TimeIsoMs: return Format.toString("%{02}:%{02}:%{02}.%{03}", .hour, .minute, .second, .millisecond)
        case .TimeIsoHm: return Format.toString("%{02}:%{02}", .hour, .minute)

        case .Date: return Format.toString("% % % %",
                                           dayOfWeekName(.dayOfWeek()),
                                           monthName(.month),
                                           .day,
                                           .year)

        case .DateTime: return Format.toString("% % % % %{02}:%{02}:%{02}",
                                               dayOfWeekName(.dayOfWeek()),
                                               monthName(.month),
                                               .day,
                                               .year,
                                               .hour,
                                               .minute,
                                               .second)

        case .DateTimeMs: return Format.toString("% % % % %{02}:%{02}:%{02}.%{03}",
                                                 dayOfWeekName(.dayOfWeek()),
                                                 monthName(.month),
                                                 .day,
                                                 .year,
                                                 .hour,
                                                 .minute,
                                                 .second,
                                                 .millisecond)

        case .DateTimeIso: return Format.toString("%-%{02}-%{02} %{02}:%{02}:%{02}",
                                                  .year,
                                                  .month,
                                                  .day,
                                                  .hour,
                                                  .minute,
                                                  .second)

        case .DateTimeIsoMs: return Format.toString("%-%{02}-%{02} %{02}:%{02}:%{02}.%{03}",
                                                    .year,
                                                    .month,
                                                    .day,
                                                    .hour,
                                                    .minute,
                                                    .second,
                                                    .millisecond)

        case .DateTimeIsoHm: return Format.toString("%-%{02}-%{02} %{02}:%{02}", .year, .month, .day, .hour, .minute)
        }
    }
}

impl Serialization.ISerialize for DateTime
{
    // Reads the value from the text written by `write`; a binary decoder reads the fields instead.
    mtd impl read(decoder: Serialization.IDecoder)->bool fail
    {
        if decoder.isTextual()
        {
            let val = try decoder.readString()
            deref me = try parse(val).value
            return true
        }

        return false
    }

    // Writes the value as [[Core.Time.DateTimeFormat.DateTimeIsoMs]] text; a binary encoder writes the fields instead.
    mtd impl write(encoder: Serialization.IEncoder)->bool fail
    {
        if not encoder.isTextual()
        {
            return false
        }

        encoder.writeString(.toString(.DateTimeIsoMs))
        return true
    }

    mtd impl readElement(_: Swag.TypeValue, _: maybe *void, _: Serialization.IDecoder)->bool fail        => false
    mtd impl writeElement(_: Swag.TypeValue, _: maybe *const void, _: Serialization.IEncoder)->bool fail => false
    mtd impl postRead(_: maybe *void, _: Serialization.IDecoder) fail {}
}

impl StrConv.IConvert for DateTime
{
    // Appends the layout a one-letter format selects, [[Core.Time.DateTimeFormat.DateTime]] by default.
    //
    // The letters `a` to `j` select, in order, `DateTime`, `DateTimeMs`, `DateTimeIso`,
    // `DateTimeIsoMs`, `DateTimeIsoHm`, `DateIso`, `TimeIso`, `TimeIsoMs`, `TimeIsoHm`, and
    // `Date`. Any other format uses the default.
    mtd const impl convert(buf: *ConcatBuffer, _: StrConv.ConvertFormat, strFormat: maybe string)
    {
        var fmt = DateTimeFormat.DateTime
        if strFormat.count == 1
        {
            switch strFormat![0]
            {
            case 'b': fmt = .DateTimeMs
            case 'c': fmt = .DateTimeIso
            case 'd': fmt = .DateTimeIsoMs
            case 'e': fmt = .DateTimeIsoHm
            case 'f': fmt = .DateIso
            case 'g': fmt = .TimeIso
            case 'h': fmt = .TimeIsoMs
            case 'i': fmt = .TimeIsoHm
            case 'j': fmt = .Date
            }
        }

        buf.addBytes(.toString(fmt))
    }
}
