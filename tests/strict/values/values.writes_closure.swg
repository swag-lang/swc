#global #[Swag.StrictSafety]
#global public
using Core

// What a closure captured by reference belongs to the function that called it here.

struct Counter
{
    value: u32
    total: u32
}

func writesCapturedParameter(counter: *Counter)
    where never writes
{
    let add = func|counter|() { counter.total = 5; }
    add()     // swc-expected-error {{strict_err_effect}}
}

func writesOneOfTwo(counter: *Counter)->u32
    where never writes
{
    var total = 0_u32
    let add   = func|counter, ref total|() { total = 5; counter.total = 5; }
    add()     // swc-expected-error {{strict_err_effect}}
    return total
}

func writesOneOfTwoPlaces(counter: *Counter, isMine: bool)->u32
    where never writes
{
    var mine  = Counter{0, 0}
    let place = isMine ? ref mine : counter
    let add   = func|place|() { place.total = 5; }
    add()     // swc-expected-error {{strict_err_effect}}
    return mine.total
}

// Right: who gives the closure adds what it does, as in `values.callback.swg`.
func callsWhatItReceived(add: func||())
    where never writes
{
    add()
}

func givesWhatWrites(counter: *Counter)
    where never writes
{
    callsWhatItReceived(func|counter|() { counter.total = 5; })     // swc-expected-error {{strict_err_effect}}
}

func callsOneOfTwo(counter: *Counter, isMine: bool)->u32
    where never writes
{
    var total = 0_u32
    var add   = func|ref total|() { total = 5; }
    if not isMine
    {
        add = func|counter|() { counter.total = 5; }
    }

    add()     // swc-expected-error {{strict_err_effect}}
    return total
}

// Right: the closure writes a variable of this function.
func writesCapturedLocal()->u32
    where never writes
{
    var total = 0_u32
    let add   = func|ref total|() { total = 5; }
    add()
    return total
}

// Right.
func writesSeveralTimes(values: [..] const u32)->u32
    where never writes
{
    var total = 0_u32
    var count = 0_u32
    let add   = func|ref total, ref count|(value: u32)
    {
        total += #wrap value
        count += #wrap 1
    }

    for value in values
    {
        add(value)
    }

    add(1)
    return total + #wrap count
}
