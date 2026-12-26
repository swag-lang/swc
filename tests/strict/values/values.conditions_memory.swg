#global #[Swag.StrictSafety]
#global public
using Core

// What a test proved of memory lasts until something can write there, on any path to the call.

struct List
{
    #[Swag.View]
    items: [..] u32 = []
    count: u64
}

var g_List: List

func at(list: *const List, index: u64)->u32
    where index < list.count
    where never writes => list.items[index]

func made(count: u64)->List
    where never writes
{
    var result: #returntype
    result.count = count
    return result
}

func later(list: *List)->u32
{
    var sum = 0_u32
    for i in list.count
    {
        sum        += #wrap at(list, i)     // swc-expected-error {{strict_err_unproven_condition}}
        list.count = 0
    }

    return sum
}

func inner(list: *List, index: u64)->u32
{
    var sum = 0_u32
    if index < list.count
    {
        for i in 3
        {
            sum += #wrap at(list, index)     // swc-expected-error {{strict_err_unproven_condition}}
            for j in 3
            {
                if j == i
                {
                    list.count = j
                }
            }
        }
    }

    return sum
}

func throughAnAlias(index: u64)->u32
{
    var list: List
    list.count = 4
    let same = ref list
    if index < list.count
    {
        same.count = 0
        return at(ref list, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func reassigned(a, b: *const List, index: u64)->u32
{
    var it = a
    if index < it.count
    {
        it = b
        return at(it, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func replaced(a: *List, b: *const List, index: u64)->u32
    where a.items keeps b
{
    if index < a.count
    {
        a.items = b.items
        a.count = b.count
        return at(a, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func onOnePath(a: *List, index: u64, isLess: bool)->u32
{
    if index < a.count
    {
        if isLess
        {
            a.count -= #wrap 1
        }

        return at(a, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func next(a: *const List, index: u64)->u32
{
    var i = index
    if i < a.count
    {
        i += 1
        return at(a, i)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func resultOver(index: u64)->u32
{
    var list = made(4)
    if index < list.count
    {
        list = made(index)
        return at(ref list, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func observes(value: u32) { discard value; }

func ofGlobal(index: u64)->u32
{
    if index < g_List.count
    {
        observes(1)
        return at(ref g_List, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

private func shrinks(list: *List) { list.count = 0; }

func afterPrivate(index: u64)->u32
{
    var list = made(4)
    if index < list.count
    {
        shrinks(ref list)
        return at(ref list, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

func inAClosure(index: u64)->u32
{
    var list = made(4)
    let cut  = func|ref list|() { list.count = 0; }
    if index < list.count
    {
        cut()
        return at(ref list, index)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return 0
}

// Right.
func ofGlobalAtOnce(index: u64)->u32
{
    if index < g_List.count
    {
        return at(ref g_List, index)
    }

    return 0
}

func otherField(a: *List, index: u64)->u32
{
    if index < a.count
    {
        a.items = []
        return at(a, index)
    }

    return 0
}

func ofLocal(index: u64)->u32
{
    var list = made(4)
    if index < list.count
    {
        observes(1)
        return at(list, index)
    }

    return 0
}

func known(items: [..] u32)->u32
{
    var list = List{items, 4}
    return at(list, 3)
}

func copied(a: *const List, index: u64)->u32
{
    if index < a.count
    {
        let own = deref a
        observes(1)
        return at(own, index)
    }

    return 0
}

func forgetsWhatAClosureWrites(value: u32)->u32
{
    var total = value
    let clear = func|ref total|() { total = 0; }
    if total != 0
    {
        clear()
        Swag.prove(total != 0)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return total
}

// Right: the closure only reads.
func keepsWhatAClosureReads(value: u32)->u32
{
    var total = value
    let twice = func|ref total|()->u32 => total * #wrap 2
    if total != 0
    {
        let result = twice()
        Swag.prove(total != 0)
        return result
    }

    return total
}
