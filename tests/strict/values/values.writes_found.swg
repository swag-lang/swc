#global #[Swag.StrictSafety]
#global public
using Core

// A function that never writes stores nothing that its caller can see, and calls only what promises it too.

var g_Count: Swag.AtomicValue!{u32}

struct Point
{
    x, y: u32
}

struct Holder
{
    #[Swag.View]
    point: *Point
}

private func readsX(point: *const Point)->u32 => point.x

private func clearsX(point: *Point) { point.x = 0 }

func setsX(point: *Point)
    where never writes
{
    point.x = 1     // swc-expected-error {{strict_err_effect}}
}

func setsAnElement(values: [..] u32, index: u64)
    where never writes
{
    values[index] = 1     // swc-expected-error {{strict_err_effect}}
}

func setsThroughAVariable(first, second: *Point, isFirst: bool)
    where never writes
{
    var point = first
    if not isFirst
    {
        point = second
    }

    point.y = 1     // swc-expected-error {{strict_err_effect}}
}

func setsOneOfTwo(point: *Point, isLocal: bool)
    where never writes
{
    var mine: Point
    let place = isLocal ? ref mine : point
    place.x = 1     // swc-expected-error {{strict_err_effect}}
}

func setsThroughAHelper(point: *Point)
    where never writes
{
    clearsX(point)     // swc-expected-error {{strict_err_effect}}
}

func setsThroughAField(holder: *const Holder)
    where never writes
{
    var copy = deref holder
    copy.point.x = 1     // swc-expected-error {{strict_err_effect}}
}

func counts()
    where never writes
{
    discard g_Count.add(1)     // swc-expected-error {{strict_err_effect}}
}

func callsWhatSaysNothing(point: *const Point)->u32
    where never writes
{
    return says(point)     // swc-expected-error {{strict_err_effect}}
}

func says(point: *const Point)->u32 => point.x

// Right: its own variables, and what it returns.
func moved(point: *const Point, by: u32)->Point
    where never writes
{
    var result: Point
    var steps:  [4] u32
    for i in 4
    {
        steps[i] = by
    }

    result.x = point.x + #wrap steps[1]
    result.y = readsX(point)
    return result
}

// Right.
func sums(values: [..] const u32)->u32
    where never writes
{
    var sum = 0_u32
    for value in values
    {
        sum += #wrap value
    }

    return sum
}
