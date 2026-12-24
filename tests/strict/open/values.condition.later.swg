#global #[Swag.StrictSafety]
#global public
using Core

// The caller shows the condition of what it calls, and what it knows of memory is forgotten when a write can reach it.

struct List
{
    #[Swag.View]
    items: [..] u32
    count: u64
}

func elementAt(list: *const List, index: u64)->u32
    where index < list.count => list.items[index]

func silentElementAt(list: *const List, index: u64)->u32
    where index < list.count
    where never writes => list.items[index]

func unknown(list: *const List, index: u64)->u32
{
    return elementAt(list, index)     // swc-expected-error {{strict_err_unproven_condition}}
}

func wrongBound(list: *const List, index: u64)->u32
{
    return index <= list.count ? elementAt(list, index) : 0     // swc-expected-error {{strict_err_unproven_condition}}
}

func throughTheOther(a, b: *List, index: u64)->u32
{
    if index < a.count
    {
        b.count = 0
        return elementAt(a, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func changes(list: *List)
{
    list.count = 0
}

func acrossACall(list: *List, index: u64)->u32
{
    if index < list.count
    {
        changes(list)
        return elementAt(list, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

// The bound was tested before the first turn, and each call forgets it: 'elementAt' does not say that it writes nothing.
func inALoop(list: *const List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum += #wrap elementAt(list, i)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return sum
}

func wrongStep(count, index: u64)
{
    Swag.prove(index < count)     // swc-expected-error {{strict_err_unproven_condition}}
}

// Right.
func tested(list: *const List, index: u64)->u32 => index < list.count ? elementAt(list, index) : 0

// Right: the clause of the caller says it.
func passesOn(list: *const List, index: u64)->u32
    where index < list.count => elementAt(list, index)

// Right: the call says that it writes nothing, so that the bound is still known at each turn.
func inASilentLoop(list: *const List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum += #wrap silentElementAt(list, i)
    }

    return sum
}

private func privateElementAt(list: *const List, index: u64)->u32
    where index < list.count => list.items[index]

// Right: the body of a private function shows that it writes nothing.
func inAPrivateLoop(list: *const List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum += #wrap privateElementAt(list, i)
    }

    return sum
}

// Right: what is tested again is known again.
func testedAtEachTurn(list: *const List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum += #wrap i < list.count ? elementAt(list, i) : 0
    }

    return sum
}

func atOf(items: [..] const u32, index: u64)->u32
    where index < items.count => items[index]

// Right: the count of a slice by value is not in memory that a call can write.
func inASlice(list: *const List)->u32
{
    let items = list.items
    var sum   = 0_u32
    for i in items.count
    {
        sum += #wrap atOf(items, i)
    }

    return sum
}

// Right: in two steps.
func inSteps(list: *const List, first, count: u64)->u32
{
    if first < count and count <= list.count
    {
        Swag.prove(first < list.count)
        return elementAt(list, first)
    }

    return 0
}
