#global private

// The operands of an operator are read from left to right: a call on the right does not change what the left gave.

struct Point { x, y: s64 }

enum Side { Left, Right }

var shared: s32
var values: [4] f32
var side:   Side

#[Swag.NoInline]
func setShared(value: s32)->s32
{
    shared = 100
    return value
}

#[Swag.NoInline]
func setValue(value: f32)->f32
{
    values[1] = 100
    return value
}

#[Swag.NoInline]
func setSide()->Side
{
    side = .Right
    return .Left
}

#[Swag.NoInline]
func setPoint(point: *Point)->s64
{
    point.y = 100
    return 5
}

#[Swag.NoInline]
func moveOn(cursor: *[*] const u8)->u64
{
    deref cursor = deref cursor + 2
    return 1
}

#[Swag.NoInline]
func rename(name: *string)->string
{
    deref name = "after"
    return "before"
}

#[Swag.ConstExpr]
func change(value: *s32)->s32
{
    deref value = 100
    return 5
}

#[Swag.ConstExpr]
func addChanged(first: s32)->s32
{
    var value = first
    return value + change(ref value)
}

struct Counter
{
    count: s32
}

impl Counter
{
    #[Swag.NoInline]
    mtd opIndex(index: u64)->s32
    {
        .count += 10
        return cast(s32, index)
    }
}

#test
{
    // Variables of the program, with each kind of operator.
    shared = 1
    Swag.require(shared + setShared(5) == 6)
    shared = 7
    Swag.require(shared % setShared(4) == 3)
    shared = 6
    Swag.require((shared & setShared(4)) == 4)
    shared = 1
    Swag.require((shared << cast(u32, setShared(3))) == 8)
    shared = 1
    Swag.require(shared + setShared(5) + shared == 106)

    // Comparisons.
    shared = 1
    Swag.require(shared < setShared(5))
    shared = 5
    Swag.require(shared == setShared(5))
    shared = 1
    Swag.require((shared <=> setShared(5)) == -1)
    side = .Left
    Swag.require(side == setSide())
    Swag.require(side == .Right)

    // An element, and a field reached through an address.
    values = [1, 2, 3, 4]
    Swag.require(values[1] * setValue(3) == 6)
    var point = Point{1, 2}
    Swag.require(point.y + setPoint(ref point) == 7)
    let there = ref point
    point.y = 2
    Swag.require(there.y - setPoint(there) == -3)
}

#test
{
    // Local variables, in the program and when it is compiled.
    var value = 1_s32
    Swag.require(value + change(ref value) == 6)
    Swag.require(value == 100)
    value = 1
    Swag.require(change(ref value) + value == 105)
    const Known = addChanged(1)
    #assert(Known == 6)
    Swag.require(addChanged(1) == 6)

    // A string has two words, and an address is a value too.
    var name = "before"
    Swag.require(name == rename(ref name))
    Swag.require(name == "after")
    let bytes = [1_u8, 2, 3, 4]
    var cursor: [*] const u8 = ref bytes[0]
    let next = cursor + moveOn(ref cursor)
    Swag.require(next[0] == 2)
    Swag.require(cursor[0] == 3)

    // The operator that gives an element can change something too.
    var counter: Counter
    Swag.require(counter.count + counter[3] == 3)
    Swag.require(counter.count == 10)
}

#test
{
    // What writes reads its target last.
    shared = 1
    shared += setShared(5)
    Swag.require(shared == 105)
}
