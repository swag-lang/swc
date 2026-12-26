#global if WINDOWS
#global namespace Time
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

internal func dateTimeFromSystem(systemTime: SYSTEMTIME)->DateTime
{
    return {systemTime.wYear,
            systemTime.wMonth,
            systemTime.wDay,
            systemTime.wHour,
            systemTime.wMinute,
            systemTime.wSecond,
            systemTime.wMilliseconds}
}

internal func readWallClock(kind: WallClockKind)->DateTime
{
    var systemTime: SYSTEMTIME
    #[Swag.Trusted("The system writes one time")]
    {
        switch kind
        {
        case .Utc:   GetSystemTime(ref systemTime)
        case .Local: GetLocalTime(ref systemTime)
        }
    }

    return dateTimeFromSystem(systemTime)
}

internal func localWallClock(utc: DateTime)->DateTime
{
    var universal: SYSTEMTIME
    universal.wYear         = utc.year
    universal.wMonth        = utc.month
    universal.wDay          = utc.day
    universal.wHour         = utc.hour
    universal.wMinute       = utc.minute
    universal.wSecond       = utc.second
    universal.wMilliseconds = utc.millisecond

    var local: SYSTEMTIME
    #[Swag.Trusted("The system reads one time and writes another one")]
    {
        if not SystemTimeToTzSpecificLocalTime(null, ref universal, ref local)
        {
            return utc
        }
    }

    return dateTimeFromSystem(local)
}
