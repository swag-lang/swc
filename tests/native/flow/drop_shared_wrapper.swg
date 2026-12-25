#global private
// A struct with several owning fields ends its values through one shared function, and a long array
// through a loop. Both must keep the order and the count of the operators they stand for.

var trace: u64

struct Item
{
    id: u64
}

impl Item
{
    mtd opDrop() { trace = trace * 16 + .id }
    mtd opPostCopy() { trace = trace * 16 + .id + 8 }
}

struct Pair
{
    first:  Item
    second: Item
}

// Three operators behind a single field: this one stands for the wrapper of its content.
struct Holder
{
    content: Group
}

struct Group
{
    head: Item
    pair: Pair
}

impl Group
{
    mtd opDrop() { trace = trace * 16 + 0xF }
    mtd opPostCopy() { trace = trace * 16 + 0xA }
}

struct Row
{
    items: [6] Item
}

enum ChoiceKind
{
    None
    Group
    Item
}

struct Choice
{
    using value: union(ChoiceKind)
    {
        case .Group: group: Group
        case .Item:  item:  Item
    } = .None
}

func makeGroup(head, first, second: u64)->Group
{
    return Group{Item{head}, Pair{Item{first}, Item{second}}}
}

func leaveEarly(count: s32) fail
{
    var holder = Holder{makeGroup(1, 2, 3)}
    if count == 0
    {
        return
    }

    var other = makeGroup(4, 5, 6)
    if count == 1
    {
        fail Swag.BaseError{"stop"}
    }

    trace = trace * 16 + 7
}

// The operator of the struct runs first, then its fields from the last one.
#test
{
    trace = 0
    expect leaveEarly(0)
    Swag.require(trace == 0xF321_u64)

    trace = 0
    discard catch leaveEarly(1)
    Swag.require(trace == 0xF654_F321_u64)

    trace = 0
    expect leaveEarly(2)
    Swag.require(trace == 0x7_F654_F321_u64)
}

// A long array still runs its operators from the first element.
#test
{
    trace = 0
    scope
    {
        var row: Row
        for ref item, i in row.items
        {
            item.id = i + 1
        }

        let copy = row
        Swag.require(trace == 0x9A_BCDE_u64)
        Swag.require(copy.items[5].id == 6)
        trace = 0
    }

    Swag.require(trace == 0x1234_5612_3456_u64)
}

// Assigning over a value ends the previous one, and copies the fields from the first one
// before the operator of the struct.
#test
{
    var target = makeGroup(1, 2, 3)
    let source = makeGroup(4, 5, 6)
    trace  = 0
    target = source
    Swag.require(trace == 0xF321_CDEA_u64)
}

// Only the active member of a tagged union ends its value.
#test
{
    trace = 0
    scope
    {
        var choice: Choice
        choice.value = .Group{makeGroup(1, 2, 3)}
        trace        = 0
    }

    Swag.require(trace == 0xF321_u64)

    scope
    {
        var choice: Choice
        choice.value = .Item{5}
        trace        = 0
    }

    Swag.require(trace == 5)
}
