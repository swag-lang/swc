#global #[Swag.StrictSafety]
#global #[Swag.Safety(Swag.SafetyWhat.All, true)]
#global private

// A test that stops the program is only an effect of a function that never panics, whatever it calls to stop. The other sources
// around catch panics, and each kind of test then has its own message.

struct Refused
{
    code: s32
}

enum Shape
{
    Round
    Square
}

func mayFail(value: s32)->s32 fail
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    if value == 0
    {
        fail Refused{1}
    }

    return value
}

func indexes(values: [..] const s32, at: u64)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return values[at]
}

func indexesArray(at: u64)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    let values = [1_s32, 2, 3]
    return values[at]
}

func slices(values: [..] const s32, first, last: u64)->u64
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    let part = values[first until last]
    return part.count
}

func counts(count: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    var result = 0_s32
    for count
    {
        result += #wrap 1
    }

    return result
}

func adds(left, right: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return left + right
}

func negates(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return -value
}

func narrows(value: s32)->u8
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return cast(u8, value)
}

func rounds(value: f64)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return cast(s32, value)
}

func shifts(value, by: u32)->u32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return value << by
}

func divides(left, right: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return left / right
}

func roots(value: f64)->f64
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return Swag.sqrt(value)
}

func reads(value: any)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return assume cast(s32, value)
}

func switches(shape: Shape)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    switch shape
    {
    case .Round:  return 1
    case .Square: return 2
    }
}

func reaches(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    if value == 0
    {
        unreachable
    }

    return value
}

func unwraps(value: maybe *const s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return deref (unwrap value)
}

func asserts(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    Swag.assert(value != 0)
    return value
}

func assumes(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    discard assume cast(s32, cast(any, value))
    return value
}

func requires(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    Swag.require(value != 0)
    return value
}

func panics(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    if value == 0
    {
        Swag.panic("zero", #curlocation)
    }

    return value
}

func expects(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return expect mayFail(value)
}

func chooses(isFirst: bool)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return isFirst ? 1 : 2
}

func averages(left, right: f64)->f64
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    return (left + right) / 2
}

struct Held
{
    value: s32
}

impl Held
{
    mtd opDrop()
        where never writes
        where never allocates
        where never locks
        where never waits
        where never varies
        where never touches disk
        where never touches network
        where never touches process
    {
        .value = 0
    }
}

// The bytes of a value that was moved are replaced, which nobody else sees.
func moves(value: s32)->s32
    where never writes
    where never allocates
    where never locks
    where never waits
    where never varies
    where never touches disk
    where never touches network
    where never touches process
{
    var first  = Held{value}
    let second = #move first
    return second.value
}

func stops(body: func())->bool => Swag.catchPanic(body).raised

#test
{
    // Each one passes, then stops.
    Swag.require(indexes([1, 2], 1) == 2 and
                 indexesArray(2) == 3 and
                 slices([1, 2, 3], 1, 3) == 2 and
                 counts(3) == 3)
    Swag.require(stops(func() { discard indexes([1, 2], 2) }))
    Swag.require(stops(func() { discard indexesArray(3) }))
    Swag.require(stops(func() { discard slices([1, 2, 3], 1, 4) }))
    Swag.require(stops(func() { discard counts(-1) }))
}

#test
{
    Swag.require(adds(1, 2) == 3 and
                 negates(1) == -1 and
                 narrows(255) == 255 and
                 rounds(2.0) == 2 and
                 shifts(1, 3) == 8)
    Swag.require(divides(6, 3) == 2 and roots(4.0) == 2.0)
    Swag.require(stops(func() { discard adds(Swag.S32.Max, 1) }))
    Swag.require(stops(func() { discard negates(Swag.S32.Min) }))
    Swag.require(stops(func() { discard narrows(256) }))
    Swag.require(stops(func() { discard rounds(1e30) }))
    Swag.require(stops(func() { discard shifts(1, 32) }))
    Swag.require(stops(func() { discard divides(1, 0) }))
    Swag.require(stops(func() { discard roots(-1.0) }))
}

#test
{
    let value = 7_s32
    Swag.require(reads(value) == 7 and
                 switches(.Round) == 1 and
                 reaches(1) == 1 and
                 unwraps(ref value) == 7 and
                 asserts(1) == 1)
    Swag.require(chooses(true) == 1 and averages(1, 3) == 2 and moves(5) == 5)
    Swag.require(requires(1) == 1 and panics(1) == 1 and expects(1) == 1)
    Swag.require(stops(func() { discard reads("text") }))
    Swag.require(stops(func() { discard reaches(0) }))
    Swag.require(stops(func() { discard unwraps(null) }))
    Swag.require(stops(func() { discard asserts(0) }))
    Swag.require(stops(func() { discard requires(0) }))
    Swag.require(stops(func() { discard panics(0) }))
    Swag.require(stops(func() { discard expects(0) }))
}
