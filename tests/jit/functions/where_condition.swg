#global private

using Swag

// A condition after 'where' that depends on the arguments is tested at each call.

struct List
{
    items: [4] u32
    count: u64
}

impl List
{
    mtd const at(index: u64)->u32
        where index < .count => .items[index]

    mtd const opIndex(index: u64)->u32
        where index < .count => .items[index] * 2
}

func ratio(value, by: u32)->u32
    where by != 0
    where never panics => value / by

func half!{T}(value: T)->T
    where #sizeof(T) <= 4
    where value >= 2 => value / 2

func between(value, low: u32, high = 10_u32)->u32
    where low <= value and value < high => value - low

func lengthOf(text: maybe *const List)->u64
    where text != null => text.count

func nested(list: *const List, index: u64)->u32
    where index < list.count
    where list.at(index) != 0 => list.at(index)

var g_Calls: u32

func next()->u32
{
    g_Calls += 1
    return g_Calls
}

#test
{
    let list = List{[1, 2, 3, 0], 4}
    Swag.require(list.at(2) == 3)
    Swag.require(list[2] == 6)
    Swag.require(ratio(9, 3) == 3)
    Swag.require(ratio(by: 2, value: 9) == 4)
    Swag.require(half(8_u32) == 4)
    Swag.require(half(9_s16) == 4)
    Swag.require(between(5, 2) == 3)
    Swag.require(between(50, 20, 60) == 30)
    Swag.require(lengthOf(ref list) == 4)
    Swag.require(nested(ref list, 1) == 2)
}

// The arguments are computed once, before the condition.
#test
{
    g_Calls = 0
    Swag.require(between(next(), 0) == 1)
    Swag.require(g_Calls == 1)
}

#test
{
    var sum  = 0_u32
    let list = List{[1, 2, 3, 4], 4}
    for i in list.count
    {
        Swag.prove(i < 4)
        sum += list.at(i)
    }

    Swag.require(sum == 10)
}

// The compiler runs them too.
#static if ratio(9, 3) != 3
{
    Swag.compilerError("the condition is not tested")
}
