#global #[Swag.Proven(.BoundCheck)]
#global public
#global namespace Time

// Stores a calendar instant as 100-nanosecond ticks since 0001-01-01 00:00:00.
#[Swag.Operators(opCompare)]
struct Timestamp
{
    public readonly ticks: Ticks     // Number of ticks since the documented epoch.
}

impl Timestamp
{
    // Returns the current local wall-clock time.
    func now()->Timestamp => fromDateTime(DateTime.now())

    // Returns the current UTC wall-clock time.
    func utcNow()->Timestamp => fromDateTime(DateTime.utcNow())

    // Replaces this value with the current local wall-clock time.
    mtd setNow()
    {
        deref me = now()
    }

    // Creates a timestamp from raw ticks since 0001-01-01 00:00:00.
    func fromTicks(ticks: Ticks)->Timestamp
    {
        Swag.assert(ticks <= MaxTicks)
        return Timestamp{ticks}
    }

    // Creates a timestamp from a valid calendar date and time.
    func fromDateTime(dateTime: DateTime)->Timestamp
    {
        Swag.assert(dateTime.isValid())
        var result: #returntype
        result.ticks = dateToTicks(dateTime.year, dateTime.month, dateTime.day)
        result.ticks += timeToTicks(dateTime.hour, dateTime.minute, dateTime.second, dateTime.millisecond)
        return result
    }

    // Converts the timestamp to calendar components.
    mtd const toDateTime()->DateTime
    {
        var dateTime: #returntype
        {year: dateTime.year, month: dateTime.month, day: dateTime.day} = ticksToDate(.ticks)
        {hour: dateTime.hour, minute: dateTime.minute, second: dateTime.second, millisecond: dateTime.millisecond} = ticksToTime(.ticks)
        return dateTime
    }

    // Shifts the calendar year, clamping a leap day when necessary.
    mtd addYears(years: s32)
    {
        Swag.assert(-10000 <= years and years <= 10000, "overflow")
        .addMonths(years * 12)
    }

    // Shifts the calendar month, clamping the day when necessary.
    mtd addMonths(months: s32)
    {
        Swag.assert(-120000 <= months and months <= 120000, "overflow")
        var {year: calendarYear, month, day} = ticksToDate(.ticks)
        var year = cast(s32, calendarYear)

        // Shift a zero-based month index, accounting for years crossed in either direction.
        let monthIndex = cast(s32, (month - 1)) + months
        if monthIndex >= 0
        {
            month = cast(u16, (monthIndex % 12 + 1))
            year  += monthIndex / 12
        }
        else
        {
            month = cast(u16, (12 + (monthIndex + 1) % 12))
            year  += (monthIndex - 11) / 12
        }

        Swag.assert(1 <= year and year <= 9999, "overflow")

        // Clamp the day to the destination month and preserve the time within the day.
        calendarYear = cast(u16, year)
        let lastDay = daysInMonth(calendarYear, month)
        if day > lastDay
        {
            day = lastDay
        }

        .ticks = dateToTicks(calendarYear, month, day) + (.ticks % TicksPerDay)
    }

    // Shifts the timestamp by whole 24-hour days.
    mtd addDays(days: s32)
    {
        if days > 0
        {
            .add(cast(u32, days), MillisecondsPerDay)
        }
        else
        {
            .remove(cast(u32, -cast(s64, days)), MillisecondsPerDay)
        }
    }

    // Shifts the timestamp by whole hours.
    mtd addHours(hours: s32)
    {
        if hours > 0
        {
            .add(cast(u32, hours), MillisecondsPerHour)
        }
        else
        {
            .remove(cast(u32, -cast(s64, hours)), MillisecondsPerHour)
        }
    }

    // Shifts the timestamp by whole minutes.
    mtd addMinutes(minutes: s32)
    {
        if minutes > 0
        {
            .add(cast(u32, minutes), MillisecondsPerMinute)
        }
        else
        {
            .remove(cast(u32, -cast(s64, minutes)), MillisecondsPerMinute)
        }
    }

    // Shifts the timestamp by whole seconds.
    mtd addSeconds(seconds: s32)
    {
        if seconds > 0
        {
            .add(cast(u32, seconds), MillisecondsPerSecond)
        }
        else
        {
            .remove(cast(u32, -cast(s64, seconds)), MillisecondsPerSecond)
        }
    }

    // Shifts the timestamp by whole milliseconds.
    mtd addMilliseconds(milliseconds: s32)
    {
        if milliseconds > 0
        {
            .add(cast(u32, milliseconds), 1)
        }
        else
        {
            .remove(cast(u32, -cast(s64, milliseconds)), 1)
        }
    }

    // Returns days elapsed since the timestamp epoch.
    mtd const totalDays()->f64 => .ticks * (1.0_f64 / TicksPerDay)

    // Returns hours elapsed since the timestamp epoch.
    mtd const totalHours()->f64 => .ticks * (1.0_f64 / TicksPerHour)

    // Returns minutes elapsed since the timestamp epoch.
    mtd const totalMinutes()->f64 => .ticks * (1.0_f64 / TicksPerMinute)

    // Returns seconds elapsed since the timestamp epoch.
    mtd const totalSeconds()->f64 => .ticks * (1.0_f64 / TicksPerSecond)

    // Returns milliseconds elapsed since the timestamp epoch.
    mtd const totalMilliseconds()->f64 => .ticks * (1.0_f64 / TicksPerMillisecond)

    // Adds a scaled millisecond interval.
    private mtd add(value: u32, scale: u64)
    {
        var millis = value * scale
        Swag.assert(millis <= MaxMillisecondsToYear10000, "overflow")
        millis *= TicksPerMillisecond
        Swag.assert(millis <= (MaxTicks - .ticks), "overflow")
        .ticks += millis
    }

    // Subtracts a scaled millisecond interval.
    private mtd remove(value: u32, scale: u64)
    {
        var millis = value * scale
        Swag.assert(millis <= MaxMillisecondsToYear10000, "overflow")
        millis *= TicksPerMillisecond
        Swag.assert(millis <= .ticks, "ticks overflow")
        .ticks -= millis
    }
}
