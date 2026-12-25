#global #[Swag.StrictSafety]
#global private
using Core

// A value that owns nothing has no value either once it moved, whatever its type.

struct Point
{
    x, y: u32
}

struct Box
{
    point: Point
}

struct Named
{
    name: String
}

func use(value: u32)
{
    discard value
}

func readAfter()
{
    var point = Point{1, 2}
    let other = #move point
    use(other.x)
    use(point.x)     // swc-expected-error {{strict_err_moved_value}}
}

func readAfterOneBranch(isMoved: bool)
{
    var point = Point{1, 2}
    if isMoved
    {
        let other = #move point
        use(other.x)
    }

    use(point.x)     // swc-expected-error {{strict_err_moved_value}}
}

func readAfterField()
{
    var point = Point{1, 2}
    let box   = Box{#move point}
    use(box.point.x)
    use(point.y)     // swc-expected-error {{strict_err_moved_value}}
}

func readThroughAddress()
{
    var point = Point{1, 2}
    let shown = ref point
    let other = #move point
    use(other.x)
    use(shown.x)     // swc-expected-error {{strict_err_ended_view}}
}

func readOtherField()
{
    var point = Point{1, 2}
    let other = #move point
    use(other.x)
    point.x = 3
    use(point.x)
    use(point.y)     // swc-expected-error {{strict_err_moved_value}}
}

func wroteAgain()
{
    var point = Point{1, 2}
    let other = #move point
    use(other.x)
    point = Point{3, 4}
    use(point.x + point.y)
}

func tookAddressAgain()
{
    var point = Point{1, 2}
    let other = #move point
    use(other.x)
    let shown = ref point
    shown.x = 3
    use(shown.x)
}

// Right: a `String` is empty after its move.
func emptyAfter()
{
    var name  = Named{String.from("ab")}
    let other = #move name
    if other.name.toString().count > name.name.toString().count
    {
        use(1)
    }
}

struct Slot
{
    value: u32
    count: u32
}

// Right: two elements change places, and the one that moved out is not read.
func exchanges(values: [..] Slot, one, two: u64)
    where one < values.count
    where two < values.count
{
    let first  = ref values[one]
    let second = ref values[two]
    let other  = #relocate deref first
    deref first  = #relocate deref second
    deref second = #relocate other
}

// Right: another element is read after one moved.
func shifts(values: [..] Slot)
    where values.count > 2
{
    let last = #relocate values[2]
    use(values[1].value)
    values[2] = #relocate values[1]
    values[1] = #relocate last
}
