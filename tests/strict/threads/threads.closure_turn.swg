#global #[Swag.StrictSafety]
#global private
using Core

// What a closure does when it is called in a turn of a loop, or before a `join`, counts for the function that calls it.

func runs(body: func||())
{
    body()
}

func calledInATurn()->u32
{
    var x = 0_u32
    parallel for |ref x| 8
    {
        let set = func|ref x|() { x = 1; }
        set()     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

func givenInATurn()->u32
{
    var x = 0_u32
    parallel for |ref x| 8
    {
        runs(func|ref x|() { x = 1; })     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

func twoTurnsForOneElement()->u32
{
    var values: [8] u32
    parallel for |ref values| i in 8
    {
        runs(func|ref values, i|() { values[i / 2] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    }

    return values[0]
}

func throughAPointer()->u32
{
    var x     = 0_u32
    let place = ref x
    parallel for |place| 8
    {
        let set = func|place|() { deref place = 1; }
        set()     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

func startsATask()->u32 fail
{
    var x     = 0_u32
    var group: TaskGroup
    let start = func|ref x, ref group|() { group.spawn(func|ref x|() { x = 1; }); }     // swc-expected-error {{strict_err_not_sendable}}
    start()
    x = 2
    try group.join()
    return x
}

// Right: the closure only reads.
func readsInATurn(values: [..] const u32)->u32
{
    var total: Swag.AtomicValue!{u32}
    parallel for |values, ref total| i in values.count
    {
        let one = func|values, i|()->u32 { return values[i]; }
        discard total.add(one())
    }

    return total.load()
}

struct Holder
{
    #[Swag.View]
    place: *u32
}

func writesBehind(holder: *Holder)
{
    deref holder.place = 1
}

func inAStruct()->u32
{
    var x = 0_u32
    parallel for |ref x| 8
    {
        var holder = Holder{ref x}
        writesBehind(ref holder)     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

func inAClosureOfAClosure()->u32
{
    var x = 0_u32
    parallel for |ref x| 8
    {
        let outer = func|ref x|()
        {
            let inner = func|ref x|() { x = 1; }
            inner()
        }

        outer()     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

func chosen(isFirst: bool)->u32
{
    var x = 0_u32
    parallel for |ref x, isFirst| 8
    {
        var set = func|ref x|() { discard x; }
        if isFirst
        {
            set = func|ref x|() { x = 1; }
        }

        set()     // swc-expected-error {{strict_err_shared_write}}
    }

    return x
}

// Right: each turn gives the element of its index.
func givesItsElement(values: [..] u32)
    where lends values
{
    parallel for |values| i in values.count
    {
        let item = ref values[i]
        runs(func|item|() { deref item = 1; })
    }
}

// Right: the closure writes a variable of the turn.
func writesItsOwn(values: [..] u32)
    where lends values
{
    parallel for |values| i in values.count
    {
        var sum = 0_u32
        runs(func|ref sum|() { sum += 1; })
        values[i] = sum
    }
}
