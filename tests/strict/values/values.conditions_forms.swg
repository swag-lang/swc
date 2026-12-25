#global #[Swag.StrictSafety]
#global public
using Core

// Conditions on receivers, operators, generic functions and macros.

struct Table!{T}
{
    #[Swag.View]
    items: [..] T = []
}

impl Table
{
    mtd const count()->u64
        where never writes => .items.count

    mtd const at(index: u64)->T
        where index < .items.count
        where never writes
        where never panics => .items[index]

    mtd const opIndex(index: u64)->T
        where index < .items.count => .items[index]
}

func small!{T}(value: T)->T
    where #sizeof(T) <= 4
    where value < 8
    where never panics => value * 2

func ratio(value, by: u32)->u32
    where by != 0
    where never panics => value / by

func between(value, low, high: u32)->u32
    where low <= value and value < high
    where never panics => value - low

func present(text: maybe *const u32)->u32
    where text != null
    where never panics => deref text

func use(table: *const Table!{u32}, index: u64)->u32
{
    var sum = table.at(index)     // swc-expected-error {{strict_err_unproven_condition}}
    if index < table.items.count
    {
        sum += #wrap table.at(index)
    }

    for i in table.items.count
    {
        sum += #wrap table.at(i)
    }

    return sum
}

func useOperator(table: *const Table!{u32}, index: u64)->u32
{
    let first = index < table.items.count ? table[index] : 0
    return first + #wrap table[index]     // swc-expected-error {{strict_err_unproven_condition}}
}

func useNumbers(a, b: u32)->u32
{
    var sum = small(3_u32)
    sum += #wrap small(a)     // swc-expected-error {{strict_err_unproven_condition}}
    sum += #wrap small(a & 7)
    sum += #wrap small(a % 8)
    sum += #wrap b == 0 ? 0 : ratio(a, b)
    sum += #wrap ratio(a, b)     // swc-expected-error {{strict_err_unproven_condition}}
    sum += #wrap ratio(a, by: 3)
    sum += #wrap between(a & 7, 0, 8)
    sum += #wrap between(a, 1, 8)     // swc-expected-error {{strict_err_unproven_condition}}
    if a <= b
    {
        Swag.prove(a <= b)
        sum += #wrap between(b, a, 8)     // swc-expected-error {{strict_err_unproven_condition}}
    }

    return sum
}

func usePointer(a: maybe *const u32)->u32
{
    if a
    {
        return present(a)
    }

    return present(a)     // swc-expected-error {{strict_err_unproven_condition}}
}

func stepByStep(a, b, c: u32)
{
    if a < b and b < c
    {
        Swag.prove(a < c)
        Swag.prove(a + 1 < c)
        Swag.prove(a + 2 < c)     // swc-expected-error {{strict_err_unproven_condition}}
    }
}
