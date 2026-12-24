#global if #os == Swag.TargetOs.Linux
#global namespace Time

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

internal func readWallClock(kind: WallClockKind)->DateTime
{
    var now: Linux.timespec
    if Linux.clock_gettime(Linux.CLOCK_REALTIME, ref now) != 0
    {
        Swag.panic("cannot read the wall clock", #curlocation)
    }

    var calendar: Linux.tm
    let converted = kind == .Utc ? Linux.gmtime_r(ref now.tv_sec, ref calendar) : Linux.localtime_r(ref now.tv_sec, ref calendar)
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
    let seconds   = Linux.timegm(ref universal)
    var local: Linux.tm
    let converted = Linux.localtime_r(ref seconds, ref local)
    if not converted or not isInRange(local)
    {
        return utc
    }

    return dateTimeFromCalendar(local, utc.millisecond)
}

internal func dateTimeFromUnix(seconds: s64, nanoseconds: u32)->DateTime
{
    var calendar: Linux.tm
    if not Linux.gmtime_r(ref seconds, ref calendar) or not isInRange(calendar)
    {
        return {}
    }

    return dateTimeFromCalendar(calendar, cast(u16, nanoseconds / 1_000_000))
}
