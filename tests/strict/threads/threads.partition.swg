#global #[Swag.StrictSafety]
#global private
using Core

// A partition writes what no other one can reach: the element of its own index, always found the same way.

struct Counter
{
    value: u32
}

struct Slot
{
    #[Swag.View]
    counter: *Counter
}

func sharedTotal()->u32
{
    var total = 0_u32
    parallel for |ref total| 8
    {
        total += 1     // swc-expected-error {{strict_err_shared_write}}
    }

    return total
}

func constantIndex()
{
    var values: [8] u32
    parallel for |ref values| index in 8
    {
        values[0] = cast(u32, index)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func twoForms(count: u64)
{
    var values: Array!{u32}
    values.resize(count * 8)
    parallel for |ref values| index in count
    {
        values[index] = 1     // swc-expected-error@+0..+3 {{strict_err_shared_write}}
        for k in 4_u32
        {
            values[index * 4 + k] = 2
        }
    }
}

func readsTheNext()
{
    var values: [9] u32
    parallel for |ref values| index in 8
    {
        values[index] = values[index + 1]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func partTooLarge()
{
    var values: [40] u32
    parallel for |ref values| index in 8
    {
        for k in 5_u32
        {
            values[index * 4 + k] = 1     // swc-expected-error {{strict_err_shared_write}}
        }
    }
}

func throughAnElement(counters: *Array!{Slot})
{
    parallel for |counters| index in counters.count
    {
        counters[index].counter.value += 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func innerLoop()
{
    var values: [8] u32
    parallel for |ref values| 4
    {
        parallel for |ref values| j in 8
        {
            values[j] = 1     // swc-expected-error {{strict_err_shared_write}}
        }
    }
}

func throughATable(order: [..] const u64)
{
    var values: [8] u32
    parallel for |ref values, order| index in order.count
    {
        values[order[index]] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func sameStorageTwice()
{
    var values: [9] u32
    let left  = values[0 until 8]
    let right = values[1 until 9]
    parallel for |left, right| index in 8
    {
        left[index] = right[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func growsTheList()
{
    var values: Array!{u32}
    parallel for |ref values| index in 8
    {
        values.add(cast(u32, index))     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right.
func ownElement()
{
    var values: [8] u32
    parallel for |ref values| index in 8
    {
        values[index] = 1
        values[index] += cast(u32, index)
    }
}

// Right: the parts have the size of the step.
func ownPart()
{
    var values: [32] u32
    parallel for |ref values| index in 8
    {
        for k in 4_u32
        {
            values[index * 4 + k] = 1
        }
    }
}

// Right: one is read, the other one written.
func fromAnother()
{
    let source: [9] u32 = [1, 2, 3, 4, 5, 6, 7, 8, 9]
    var target: [8] u32
    parallel for |source, ref target| index in 8
    {
        target[index] = source[index] + source[index + 1]
    }
}

// Right: the element owns what it leads to.
func ownedByTheElement()
{
    var names: Array!{String}
    names.resize(8)
    parallel for |ref names| index in names.count
    {
        names[index].append("a")
    }
}

// Right.
func atomicTotal()->u64
{
    var total: Swag.AtomicValue!{u64}
    parallel for |ref total| index in 8
    {
        total.add(index)
    }

    return total.load()
}

// Right: the inner loop shares the part of the outer one.
func innerPart()
{
    var values: [4][8] u32
    parallel for |ref values| i in 4
    {
        let row = values[i][0 until 8]
        parallel for |row| j in 8
        {
            row[j] = 1
        }
    }
}
