#global #[Swag.StrictSafety]
#global private

using Swag

func assertDateTime(value: Time.DateTime, year, month, day, hour, minute, second, millisecond: u16)
{
    Swag.require(value.year == year)
    Swag.require(value.month == month)
    Swag.require(value.day == day)
    Swag.require(value.hour == hour)
    Swag.require(value.minute == minute)
    Swag.require(value.second == second)
    Swag.require(value.millisecond == millisecond)
}

#test
{
    using Time.DayOfWeek

    Swag.require(cast(u32, Sunday) == 0)
    Swag.require(cast(u32, Monday) == 1)
    Swag.require(cast(u32, Tuesday) == 2)
    Swag.require(cast(u32, Wednesday) == 3)
    Swag.require(cast(u32, Thursday) == 4)
    Swag.require(cast(u32, Friday) == 5)
    Swag.require(cast(u32, Saturday) == 6)
    Swag.require(Time.DayOfWeek.count == 7)

    Swag.require(Time.DateTime.dayOfWeekName(Sunday) == "Sunday")
    Swag.require(Time.DateTime.dayOfWeekName(Monday) == "Monday")
    Swag.require(Time.DateTime.dayOfWeekName(Tuesday) == "Tuesday")
    Swag.require(Time.DateTime.dayOfWeekName(Wednesday) == "Wednesday")
    Swag.require(Time.DateTime.dayOfWeekName(Thursday) == "Thursday")
    Swag.require(Time.DateTime.dayOfWeekName(Friday) == "Friday")
    Swag.require(Time.DateTime.dayOfWeekName(Saturday) == "Saturday")
}

#test
{
    using Time.DateTimeFormat

    Swag.require(cast(u32, DateIso) == 0)
    Swag.require(cast(u32, TimeIso) == 1)
    Swag.require(cast(u32, TimeIsoMs) == 2)
    Swag.require(cast(u32, TimeIsoHm) == 3)
    Swag.require(cast(u32, Date) == 4)
    Swag.require(cast(u32, DateTime) == 5)
    Swag.require(cast(u32, DateTimeMs) == 6)
    Swag.require(cast(u32, DateTimeIso) == 7)
    Swag.require(cast(u32, DateTimeIsoMs) == 8)
    Swag.require(cast(u32, DateTimeIsoHm) == 9)
    Swag.require(Time.DateTimeFormat.count == 10)
}

#test
{
    Swag.require(Time.DateTime.monthName(1) == "January")
    Swag.require(Time.DateTime.monthName(2) == "February")
    Swag.require(Time.DateTime.monthName(3) == "March")
    Swag.require(Time.DateTime.monthName(4) == "April")
    Swag.require(Time.DateTime.monthName(5) == "May")
    Swag.require(Time.DateTime.monthName(6) == "June")
    Swag.require(Time.DateTime.monthName(7) == "July")
    Swag.require(Time.DateTime.monthName(8) == "August")
    Swag.require(Time.DateTime.monthName(9) == "September")
    Swag.require(Time.DateTime.monthName(10) == "October")
    Swag.require(Time.DateTime.monthName(11) == "November")
    Swag.require(Time.DateTime.monthName(12) == "December")
}

#test
{
    let belowRange = Swag.catchPanic(func||() { discard Time.DateTime.monthName(0) })
    let aboveRange = Swag.catchPanic(func||() { discard Time.DateTime.monthName(13) })
    Swag.require(belowRange.raised and aboveRange.raised)
}

#test
{
    let value = Time.DateTime{2024, 2, 29, 1, 2, 3, 456}
    Swag.require(value.isValid())
    Swag.require(value.dayOfWeek() == Time.DayOfWeek.Thursday)

    var invalid = value
    invalid.year = 0
    Swag.require(not invalid.isValid())
    invalid      = value
    invalid.year = 10000
    Swag.require(not invalid.isValid())
    invalid       = value
    invalid.month = 0
    Swag.require(not invalid.isValid())
    invalid       = value
    invalid.month = 13
    Swag.require(not invalid.isValid())
    invalid     = value
    invalid.day = 0
    Swag.require(not invalid.isValid())
    invalid     = value
    invalid.day = 30
    Swag.require(not invalid.isValid())
    invalid      = value
    invalid.hour = 24
    Swag.require(not invalid.isValid())
    invalid        = value
    invalid.minute = 60
    Swag.require(not invalid.isValid())
    invalid        = value
    invalid.second = 60
    Swag.require(not invalid.isValid())
    invalid = value
    invalid.millisecond = 1000
    Swag.require(not invalid.isValid())

    Swag.require(Time.DateTime{1970, 1, 1, 0, 0, 0, 0}.dayOfWeek() == Time.DayOfWeek.Thursday)
    Swag.require(Time.DateTime{2000, 2, 29, 0, 0, 0, 0}.dayOfWeek() == Time.DayOfWeek.Tuesday)
    Swag.require(Time.DateTime{2024, 4, 29, 0, 0, 0, 0}.dayOfWeek() == Time.DayOfWeek.Monday)
}

#test
{
    let firstDay = Time.DateTime{1, 1, 1, 0, 0, 0, 0}
    let lastDay  = Time.DateTime{9999, 12, 31, 0, 0, 0, 0}

    Swag.require(firstDay.isValid())
    Swag.require(firstDay.dayOfWeek() == Time.DayOfWeek.Monday)
    Swag.require(lastDay.isValid())
    Swag.require(lastDay.dayOfWeek() == Time.DayOfWeek.Friday)
}

#test
{
    let value    = Time.DateTime{2024, 2, 29, 1, 2, 3, 456}
    let paddedMs = Time.DateTime{2024, 2, 29, 1, 2, 3, 4}

    Swag.require(value.toString(.DateIso) == "2024-02-29")
    Swag.require(value.toString(.TimeIso) == "01:02:03")
    Swag.require(value.toString(.TimeIsoMs) == "01:02:03.456")
    Swag.require(value.toString(.TimeIsoHm) == "01:02")
    Swag.require(value.toString(.Date) == "Thursday February 29 2024")
    Swag.require(value.toString(.DateTime) == "Thursday February 29 2024 01:02:03")
    Swag.require(value.toString(.DateTimeMs) == "Thursday February 29 2024 01:02:03.456")
    Swag.require(value.toString(.DateTimeIso) == "2024-02-29 01:02:03")
    Swag.require(value.toString(.DateTimeIsoMs) == "2024-02-29 01:02:03.456")
    Swag.require(value.toString(.DateTimeIsoHm) == "2024-02-29 01:02")
    Swag.require(value.toString() == "Thursday February 29 2024 01:02:03")

    Swag.require(paddedMs.toString(.TimeIsoMs) == "01:02:03.004")
    Swag.require(paddedMs.toString(.DateTimeMs) == "Thursday February 29 2024 01:02:03.004")
    Swag.require(paddedMs.toString(.DateTimeIsoMs) == "2024-02-29 01:02:03.004")
}

#test
{
    let dateOnly = expect Time.DateTime.parse("2024-02-29")
    assertDateTime(dateOnly.value, 2024, 2, 29, 0, 0, 0, 0)
    Swag.require(dateOnly.eat == 10)

    let datePrefix = expect Time.DateTime.parse("2024-02-29 suffix")
    assertDateTime(datePrefix.value, 2024, 2, 29, 0, 0, 0, 0)
    Swag.require(datePrefix.eat == 10)

    let hourMinute = expect Time.DateTime.parse("2024-02-29 01:02")
    assertDateTime(hourMinute.value, 2024, 2, 29, 1, 2, 0, 0)
    Swag.require(hourMinute.eat == 16)

    let fullIso = expect Time.DateTime.parse("2024-02-29 01:02:03.456")
    assertDateTime(fullIso.value, 2024, 2, 29, 1, 2, 3, 456)
    Swag.require(fullIso.eat == 23)

    let named = expect Time.DateTime.parse("Thursday February 29 2024 01:02:03")
    assertDateTime(named.value, 2024, 2, 29, 1, 2, 3, 0)
    Swag.require(named.eat == 34)
}

#test
{
    let a = Time.DateTime{2024, 2, 29, 1, 2, 3, 456}
    let b = Time.DateTime{2024, 2, 29, 1, 2, 3, 456}
    let c = Time.DateTime{2024, 3, 1, 0, 0, 0, 0}

    Swag.require(a == b)
    Swag.require(a != c)
    Swag.require(a < c)
    Swag.require(c > a)
}

// Fractional seconds read as a fraction, whatever the number of digits.
#test
{
    let half = expect Time.DateTime.parse("2024-02-29 01:02:03.5")
    assertDateTime(half.value, 2024, 2, 29, 1, 2, 3, 500)
    let hundredth = expect Time.DateTime.parse("2024-02-29 01:02:03.05")
    assertDateTime(hundredth.value, 2024, 2, 29, 1, 2, 3, 50)
    let fine = expect Time.DateTime.parse("2024-02-29 01:02:03.4567")
    assertDateTime(fine.value, 2024, 2, 29, 1, 2, 3, 456)
}

// Every English month name keeps its index and its consumed byte count.
#test
{
    for month in 1_u16 to 12_u16
    {
        let original = Time.DateTime{2024, month, 1, 12, 34, 56, 789}
        let text     = original.toString(.DateTimeMs)
        let parsed   = expect Time.DateTime.parse(text.toString())
        Swag.require(parsed.value == original)
        Swag.require(parsed.eat == text.count)
    }
}

// Name matching remains exact, and weekday validation remains optional.
#test
{
    for text in ["Thursda", "Thursday Feb 29 2024", "ThursdayFebruary 29 2024", "Friday February 29 2024"]
    {
        requireError(try Time.DateTime.parse(text), Errors.SyntaxError)
    }

    let unchecked = expect Time.DateTime.parse("Friday February 29 2024", checkDate: false)
    assertDateTime(unchecked.value, 2024, 2, 29, 0, 0, 0, 0)
    Swag.require(unchecked.eat == 23)
}

// Named dates reject invalid calendar values before computing their weekday.
#test
{
    for text in ["Sunday January 1 0", "Sunday February 1 0", "Sunday January 0 2024", "Sunday February 30 2024"]
    {
        requireError(try Time.DateTime.parse(text), Errors.SyntaxError)
    }

    let unchecked = expect Time.DateTime.parse("Sunday January 1 0", checkDate: false)
    assertDateTime(unchecked.value, 0, 1, 1, 0, 0, 0, 0)
    Swag.require(unchecked.eat == 18)

    const MaximumComponents = "Sunday January 255 65535"
    let maximum = expect Time.DateTime.parse(MaximumComponents, checkDate: false)
    assertDateTime(maximum.value, 65_535, 1, 255, 0, 0, 0, 0)
    Swag.require(maximum.eat == MaximumComponents.count)

    for text in ["Sunday January 256 65535", "Sunday January 255 65536"]
    {
        requireError(try Time.DateTime.parse(text, checkDate: false), Errors.SyntaxError)
    }
}

#test
{
    let invalidDate  = Time.DateTime{2024, 4, 31, 0, 0, 0, 0}
    let rejectedDate = Swag.catchPanic(func|invalidDate|() { discard invalidDate.dayOfWeek() }).raised
    Swag.require(rejectedDate)

    let invalidTime = Time.DateTime{2024, 4, 30, 24, 0, 0, 0}
    Swag.require(invalidTime.dayOfWeek() == Time.DayOfWeek.Tuesday)
}

// The current UTC time, read in the local zone, is the current local time.
#test
{
    let local = Time.Timestamp.fromDateTime(Time.DateTime.utcNow().toLocal())
    let now   = Time.Timestamp.fromDateTime(Time.DateTime.now())
    let delta = local.ticks > now.ticks ? local.ticks - now.ticks : now.ticks - local.ticks
    Swag.require(delta < Time.TicksPerMinute)
}

// Local conversion keeps fractional milliseconds and leaves invalid dates unchanged.
#test
{
    for utc in [Time.DateTime{1969, 12, 31, 23, 59, 59, 123},
                Time.DateTime{2000, 2, 29, 12, 34, 56, 789},
                Time.DateTime{2024, 7, 1, 12, 0, 0, 456},
                Time.DateTime{2040, 1, 1, 0, 0, 0, 456}]
    {
        let local = utc.toLocal()
        Swag.require(local.isValid())
        Swag.require(local.millisecond == utc.millisecond)
    }

    let invalid = Time.DateTime{2024, 2, 30, 12, 0, 0, 123}
    Swag.require(invalid.toLocal() == invalid)
}

// ISO text pads the year to the four digits that the parser requires.
#test
{
    let value = Time.DateTime{987, 6, 5, 4, 3, 2, 1}
    Swag.require(value.toString(.DateIso) == "0987-06-05")
    Swag.require(value.toString(.DateTimeIsoHm) == "0987-06-05 04:03")
    Swag.require(value.toString(.DateTimeIso) == "0987-06-05 04:03:02")
    Swag.require(value.toString(.DateTimeIsoMs) == "0987-06-05 04:03:02.001")

    let first  = Time.DateTime{1, 1, 1, 0, 0, 0, 0}
    let parsed = expect Time.DateTime.parse(first.toString(.DateTimeIsoMs).toString())
    Swag.require(parsed.value == first)
}

// An ISO date and its time can be joined by `T`, as RFC 3339 and XML do.
#test
{
    let joined = expect Time.DateTime.parse("2024-02-29T01:02:03.456Z")
    assertDateTime(joined.value, 2024, 2, 29, 1, 2, 3, 456)
    Swag.require(joined.eat == 23)
    Swag.require((expect Time.DateTime.parse("Thursday February 29 2024T01:02")).eat == 25)
}
