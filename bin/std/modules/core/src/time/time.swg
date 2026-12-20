#global public
#global namespace Time

// Number of 100-nanosecond ticks in one millisecond.
const TicksPerMillisecond: u64 = 10000

// Number of 100-nanosecond ticks in one second.
const TicksPerSecond: u64 = TicksPerMillisecond * 1000

// Number of 100-nanosecond ticks in one minute.
const TicksPerMinute: u64 = TicksPerSecond * 60

// Number of 100-nanosecond ticks in one hour.
const TicksPerHour: u64 = TicksPerMinute * 60

// Number of 100-nanosecond ticks in one day.
const TicksPerDay: u64 = TicksPerHour * 24

// Number of milliseconds in one second.
const MillisecondsPerSecond = 1000_u64

// Number of milliseconds in one minute.
const MillisecondsPerMinute = MillisecondsPerSecond * 60

// Number of milliseconds in one hour.
const MillisecondsPerHour = MillisecondsPerMinute * 60

// Number of milliseconds in one day.
const MillisecondsPerDay = MillisecondsPerHour * 24

// Number of days in a common year.
const DaysPerYear = 365

// Number of days in four consecutive years, one of them a leap year.
const DaysPer4Years = (DaysPerYear * 4) + 1

// Number of days in a century that does not start a 400-year cycle.
const DaysPer100Years = (DaysPer4Years * 25) - 1

// Number of days in one 400-year cycle of the Gregorian calendar.
const DaysPer400Years = (DaysPer100Years * 4) + 1

internal const DaysToMonth365 = [0_u16, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 365]

internal const DaysToMonth366 = [0_u16, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335, 366]

internal const MaxMilliseconds = Swag.U64.Max / TicksPerMillisecond

internal const DaysTo1601:  u64 = (DaysPer400Years * 4)            // Number of days from 1/1/0001 to 12/31/1600
internal const DaysTo1899:  u64 = ((DaysPer400Years * 4) + (DaysPer100Years * 3)) - 367     // Number of days from 1/1/0001 to 12/30/1899
internal const DaysTo1970:  u64 = (DaysPer400Years * 4) + (DaysPer100Years * 3) + (DaysPer4Years * 17) + DaysPerYear     // Number of days from 1/1/0001 to 12/31/1969
internal const DaysTo10000: u64 = (DaysPer400Years * 25) - 366     // Number of days from 1/1/0001 to 12/31/9999
internal const MaxTicks:    u64 = (DaysTo10000 * TicksPerDay) - 1

internal const MaxMillisecondsToYear10000: u64 = DaysTo10000 * MillisecondsPerDay

// Returns monotonic milliseconds from an unspecified origin.
func monotonicMilliseconds()->u64 => scaleMonotonicTicks(monotonicTicks(), MillisecondsPerSecond)

// Returns monotonic microseconds from an unspecified origin.
func monotonicMicroseconds()->u64 => scaleMonotonicTicks(monotonicTicks(), 1_000_000)

// Scale the whole seconds and the remaining ticks separately to avoid multiplying the full counter.
#[Swag.Inline]
internal func scaleMonotonicTicks(ticks, unitsPerSecond: u64)->u64
{
    let frequency       = monotonicFrequency()
    let elapsedSeconds  = ticks / frequency
    let remainingTicks  = ticks % frequency
    let wholeUnits      = elapsedSeconds * unitsPerSecond
    let fractionalUnits = (remainingTicks * unitsPerSecond) / frequency
    return wholeUnits + fractionalUnits
}

// Counts 100-nanosecond intervals.
alias Ticks = u64

// Returns the ticks from midnight to the given time of day.
func timeToTicks(hour, minute, second, millisecond: u16)->Ticks
{
    Swag.assert(0 <= hour and hour < 24)
    Swag.assert(0 <= minute and minute < 60)
    Swag.assert(0 <= second and second < 60)
    Swag.assert(0 <= millisecond and millisecond < 1000)

    // The asserted ranges keep the total below one day, so the arithmetic cannot overflow.
    var totalMilli = (hour * 3600_u32 + minute * 60_u32 + second) * 1000_u64
    totalMilli += millisecond
    Swag.assert(totalMilli <= MaxMilliseconds)
    return totalMilli * TicksPerMillisecond
}

// Returns the time of day of `ticks`.
func ticksToTime(ticks: Ticks)->{ hour: u16, minute: u16, second: u16, millisecond: u16 }
{
    var result: #returntype
    result.hour        = cast(u16, ((ticks / TicksPerHour) % 24))
    result.minute      = cast(u16, ((ticks / TicksPerMinute) % 60))
    result.second      = cast(u16, ((ticks / TicksPerSecond) % 60))
    result.millisecond = cast(u16, ((ticks / TicksPerMillisecond) % 1000))
    return result
}

// Returns the ticks from 0001-01-01 to midnight of the given Gregorian date.
func dateToTicks(year, month, day: u16)->Ticks
{
    Swag.assert(1 <= year and year <= 9999)
    Swag.assert(1 <= month and month <= 12)
    Swag.assert(1 <= day and day <= daysInMonth(year, month))

    let monthStartDays = isLeapYear(year) ? DaysToMonth366.buffer : DaysToMonth365.buffer
    let completeYears  = cast(u64, (year - 1))
    let daysSinceYear1 = completeYears * 365 + #wrap completeYears / 4 + #wrap completeYears / 400 +
                         #wrap monthStartDays[month - 1] + #wrap day - 1 - #wrap completeYears / 100
    return daysSinceYear1 * TicksPerDay
}

// Returns the Gregorian date that contains `ticks`, within years 1 through 9999.
//
// Panics when `ticks` exceeds the supported calendar range.
func ticksToDate(ticks: Ticks)->{ year: u16, month: u16, day: u16 }
{
    Swag.assert(ticks <= MaxTicks, "overflow")

    var remainingDays = ticks / TicksPerDay

    let complete400YearCycles = remainingDays / DaysPer400Years
    remainingDays -= complete400YearCycles * DaysPer400Years

    var complete100YearCycles = remainingDays / DaysPer100Years
    if complete100YearCycles == 4
    {
        complete100YearCycles = 3
    }

    remainingDays -= complete100YearCycles * DaysPer100Years

    let complete4YearCycles = remainingDays / DaysPer4Years
    remainingDays -= complete4YearCycles * DaysPer4Years

    var yearsWithin4YearCycle = remainingDays / DaysPerYear
    if yearsWithin4YearCycle == 4
    {
        yearsWithin4YearCycle = 3
    }

    remainingDays -= yearsWithin4YearCycle * DaysPerYear

    // These cycle counts are relative to year 1, so the leap-year calculation differs from isLeapYear.
    let leapYear       = yearsWithin4YearCycle == 3 and (complete4YearCycles != 24 or complete100YearCycles == 3)
    let monthStartDays = leapYear ? DaysToMonth366.buffer : DaysToMonth365.buffer

    // All months have fewer than 32 days, so this is a conservative starting estimate.
    var month = (remainingDays >> 5) + 1
    while remainingDays >= monthStartDays[month]
    {
        month += 1
    }

    let completeYears = complete400YearCycles * 400 + complete100YearCycles * 100 +
                        complete4YearCycles * 4 + yearsWithin4YearCycle
    var result: #returntype
    result.year  = cast(u16, (completeYears + 1))
    result.month = cast(u16, month)
    result.day   = cast(u16, (remainingDays - monthStartDays[month - 1] + 1))
    return result
}

// Returns whether `year` is a leap year of the Gregorian calendar.
func isLeapYear(year: u16)->bool => year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)

// Returns the number of days of `month` in `year`.
func daysInMonth(year, month: u16)->u16
{
    Swag.assert(1 <= month and month <= 12)
    if isLeapYear(year)
    {
        return cast(u16, (DaysToMonth366[month] - DaysToMonth366[month - 1]))
    }

    return cast(u16, (DaysToMonth365[month] - DaysToMonth365[month - 1]))
}
