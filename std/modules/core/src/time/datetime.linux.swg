#global if #os == Swag.TargetOs.Linux
#global namespace Time
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns whether the calendar holds a time that DateTime can store.
private func isInRange(value: Linux.tm)->bool => value.tm_year >= -1899 and value.tm_year <= 8099 and value.tm_sec <= 59

private func dateTimeFromCalendar(value: Linux.tm, millisecond: u16)->DateTime
{
    return {cast(u16, value.tm_year + 1900),
            cast(u16, value.tm_mon + 1),
            cast(u16, value.tm_mday),
            cast(u16, value.tm_hour),
            cast(u16, value.tm_min),
            cast(u16, value.tm_sec),
            millisecond}
}

// Writes the UTC calendar of `seconds`, and returns whether it has one.
private func universalCalendar(seconds: s64, calendar: *Linux.tm)->bool
{
    #[Swag.Trusted("The system reads one time and writes one calendar")]
    {
        return Linux.gmtime_r(ref seconds, calendar) != null
    }
}

// Writes the calendar of `seconds` in the time zone of the host, and returns whether it has one.
private func localCalendar(seconds: s64, calendar: *Linux.tm)->bool
{
    #[Swag.Trusted("The system reads one time and writes one calendar")]
    {
        return Linux.localtime_r(ref seconds, calendar) != null
    }
}

internal func readWallClock(kind: WallClockKind)->DateTime
{
    var now:   Linux.timespec
    var error: s32
    #[Swag.Trusted("The system writes one time")]
    {
        error = Linux.clock_gettime(Linux.CLOCK_REALTIME, ref now)
    }

    if error != 0
    {
        Swag.panic("cannot read the wall clock", #curlocation)
    }

    var calendar: Linux.tm
    let converted = kind == .Utc ? universalCalendar(now.tv_sec, ref calendar) : localCalendar(now.tv_sec, ref calendar)
    if not converted or not isInRange(calendar)
    {
        Swag.panic("wall clock is outside the supported calendar range", #curlocation)
    }

    return dateTimeFromCalendar(calendar, cast(u16, now.tv_nsec / 1_000_000))
}

internal func localWallClock(utc: DateTime)->DateTime
{
    if not utc.isValid()
    {
        return utc
    }

    var universal: Linux.tm
    universal.tm_year = cast(s32, utc.year) - 1900
    universal.tm_mon  = cast(s32, utc.month) - 1
    universal.tm_mday = utc.day
    universal.tm_hour = utc.hour
    universal.tm_min  = utc.minute
    universal.tm_sec  = utc.second

    // Valid Core dates fit 64-bit time_t. -1 is also a valid instant in 1969.
    var seconds: s64
    #[Swag.Trusted("The system reads and corrects one calendar")]
    {
        seconds = Linux.timegm(ref universal)
    }

    var local: Linux.tm
    if not localCalendar(seconds, ref local) or not isInRange(local)
    {
        return utc
    }

    return dateTimeFromCalendar(local, utc.millisecond)
}

internal func dateTimeFromUnix(seconds: s64, nanoseconds: u32)->DateTime
{
    var calendar: Linux.tm
    if not universalCalendar(seconds, ref calendar) or not isInRange(calendar)
    {
        return {}
    }

    return dateTimeFromCalendar(calendar, cast(u16, nanoseconds / 1_000_000))
}
