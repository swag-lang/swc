#global private

struct DestructAssignDate
{
    year, month, day: u16
}

struct DestructAssignTime
{
    hour, minute, second, millisecond: u16
}

struct DestructAssignDateTime
{
    year, month, day, hour, minute, second, millisecond: u16
}

struct DestructAssignPair
{
    a, b: s32
}

func makeDate()->DestructAssignDate
{
    return DestructAssignDate{2024, 2, 29}
}

func makeTime()->DestructAssignTime
{
    return DestructAssignTime{1, 2, 3, 4}
}

func makeDateTime()->DestructAssignDateTime
{
    var result: #returntype
    destructure {year: result.year, month: result.month, day: result.day} = makeDate()
    destructure {hour: result.hour, minute: result.minute, second: result.second, millisecond: result.millisecond} = makeTime()
    return result
}

#test
{
    let value = makeDateTime()
    Swag.require(value.year == 2024)
    Swag.require(value.month == 2)
    Swag.require(value.day == 29)
    Swag.require(value.hour == 1)
    Swag.require(value.minute == 2)
    Swag.require(value.second == 3)
    Swag.require(value.millisecond == 4)
}

#test
{
    var pair = DestructAssignPair{1, 2}
    destructure {a: pair.b, b: pair.a} = pair
    Swag.require(pair.a == 2)
    Swag.require(pair.b == 1)

    var other = DestructAssignPair{0, 0}
    destructure {a: other.a, b: _} = pair
    Swag.require(other.a == 2)
    Swag.require(other.b == 0)
}
