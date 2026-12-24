#global #[Swag.StrictSafety]
#global public
using Core

// A function that calls the closure of a parameter promises for itself only: who gives the closure adds what it does.

struct Counter
{
    value: u32
    total: u32
}

interface IRunner
{
    mtd each(action: func||(u32))
        where never writes
}

struct Runner
{
    count: u32
}

impl IRunner for Runner
{
    mtd impl each(action: func||(u32))
        where never writes
    {
        action(.count)
    }
}

func runs(action: func||())
    where never writes
    where never panics
{
    action()
}

func runsForEach(values: [..] const u32, action: func||(u32))
    where never writes
{
    for value in values
    {
        action(value)
    }
}

// Right: the caller of this one adds it too.
func passesOn(action: func||())
    where never writes
{
    runs(action)
}

// The caller adds what the closure does, and nothing else.
func runsAndCounts(counter: *Counter, action: func||())
    where never writes
{
    action()
    counter.total = 1     // swc-expected-error {{strict_err_effect}}
}

private func runsHere(action: func||()) { action() }

private func passesHere(action: func||()) { runsHere(action) }

private func setsHere(counter: *Counter, action: func||())
{
    action()
    counter.total = 1
}

func getAt(values: [..] const u32, index: u64)->u32
    where index < values.count
    where never writes => values[index]

// The closure can write what the caller had proven.
func forgetsWhatItWrote(values: [..] const u32)->u32
{
    var index = 0_u64
    if index >= values.count
    {
        return 0
    }

    runs(func|ref index|() { index = 9 })
    return getAt(values, index)     // swc-expected-error {{strict_err_unproven_condition}}
}

func forgetsWhatAnotherWrote(values: [..] const u32)->u32
{
    var index = 0_u64
    if index >= values.count
    {
        return 0
    }

    passesOn(func|ref index|() { index = 9 })
    return getAt(values, index)     // swc-expected-error {{strict_err_unproven_condition}}
}

func forgetsWhatItReceived(place: *u64, values: [..] const u32, action: func||())->u32
    where never writes
{
    if deref place >= values.count
    {
        return 0
    }

    action()
    return getAt(values, deref place)     // swc-expected-error {{strict_err_unproven_condition}}
}

func forgetsWhatItPassed(place: *u64, values: [..] const u32, action: func||())->u32
    where never writes
{
    if deref place >= values.count
    {
        return 0
    }

    runs(action)
    return getAt(values, deref place)     // swc-expected-error {{strict_err_unproven_condition}}
}

func givesOneThatWrites(counter: *Counter)
    where never writes
{
    runs(func|counter|() { counter.total = 5 })     // swc-expected-error {{strict_err_effect}}
}

func givesOneThatWritesFurther(counter: *Counter)
    where never writes
{
    passesOn(func|counter|() { counter.total = 5 })     // swc-expected-error {{strict_err_effect}}
}

func givesOneToAPrivate(counter: *Counter)
    where never writes
{
    passesHere(func|counter|() { counter.total = 5 })     // swc-expected-error {{strict_err_effect}}
}

func givesOneThatWritesOneOfTwo(counter: *Counter)->u32
    where never writes
{
    var total = 0_u32
    runs(func|counter, ref total|() { total = 5; counter.total = 5; })     // swc-expected-error {{strict_err_effect}}
    return total
}

func givesOneThatStops(count: u32)->u32
    where never panics
{
    var total = 0_u32
    runs(func|ref total, count|() { total += count; })     // swc-expected-error {{strict_err_effect}}
    return total
}

func givesTheSecondOfTwo(counter: *Counter)
    where never writes
{
    setsHere(counter, func() {})     // swc-expected-error {{strict_err_effect}}
}

func givesOneOfTwo(counter: *Counter, isLoud: bool)
    where never writes
{
    var action = func||() {}
    if isLoud
    {
        action = func|counter|() { counter.total = 5 }
    }

    runs(action)     // swc-expected-error {{strict_err_effect}}
}

struct Holder
{
    action: func||()
}

func givesAField(holder: *const Holder)
    where never writes
{
    runs(holder.action)     // swc-expected-error {{strict_err_effect}}
}

func callsAField(holder: *const Holder)
    where never writes
{
    holder.action()     // swc-expected-error {{strict_err_effect}}
}

// Nothing says who runs a plain function, and when.
func callsAPlainFunction(action: func())
    where never writes
{
    action()     // swc-expected-error {{strict_err_effect}}
}

// The closure receives another one, that nobody adds.
func givesToWhatItReceived(counter: *Counter, action: func||(func||()))
    where never writes
{
    action(func|counter|() { counter.total = 5 })     // swc-expected-error {{strict_err_effect}}
}

func givesToAValue(counter: *Counter)
    where never writes
{
    let call = func(action: func||()) { action(); }
    call(func|counter|() { counter.total = 5 })     // swc-expected-error {{strict_err_effect}}
}

func givesThroughAnInterface(runner: IRunner, counter: *Counter)
    where never writes
{
    runner.each(func|counter|(value: u32) { counter.total = value; })     // swc-expected-error {{strict_err_effect}}
}

// Right: the closure writes a variable of this function.
func sums(values: [..] const u32)->u32
    where never writes
{
    var total = 0_u32
    runsForEach(values, func|ref total|(value: u32) { total += #wrap value; })
    return total
}

// Right.
func sumsHere()->u32
    where never writes
{
    var total = 0_u32
    passesHere(func|ref total|() { total += #wrap 1; })
    return total
}

// Right.
func sumsThroughAnInterface(runner: IRunner)->u32
    where never writes
{
    var total = 0_u32
    runner.each(func|ref total|(value: u32) { total = value; })
    return total
}

// Right: the closure does nothing.
func givesNothing()
    where never writes
    where never panics
{
    runs(func||() {})
}

// Right: the closure only reads, so that what was proven holds.
func keepsWhatWasProven(values: [..] const u32)->u32
{
    let index = 0_u64
    if index >= values.count
    {
        return 0
    }

    runs(func|values|() { discard values.count; })
    return getAt(values, index)
}

func says(counter: *Counter) { counter.total = 1; }

// A closure does what it calls.
func givesOneThatCalls(counter: *Counter)
    where never writes
{
    runs(func|counter|() { says(counter); })     // swc-expected-error {{strict_err_effect}}
}

func givesOneThatAllocates()
    where never allocates
{
    runsLoudly(func||() { var list: Array!{u32}; list.add(1); })     // swc-expected-error {{strict_err_effect}}
}

func runsLoudly(action: func||())
    where never allocates { action() }

func givesItself(count: u32)
    where never recurses
{
    runsOnce(func|count|() { if count { givesItself(count - 1); }; })     // swc-expected-error {{strict_err_effect}}
}

func runsOnce(action: func||())
    where never recurses { action() }

func givesOneInAnother(counter: *Counter)
    where never writes
{
    var inner = func|counter|() { counter.total = 5; }
    runs(func|ref inner|() { inner(); })     // swc-expected-error {{strict_err_effect}}
}

func givesWhatItReceivedInAnother(action: func||())
    where never writes
{
    runs(func|ref action|() { action(); })     // swc-expected-error {{strict_err_effect}}
}

func makes()->func||()
    where never writes => func||() {}

func givesWhatAnotherMade()
    where never writes
{
    runs(makes())     // swc-expected-error {{strict_err_effect}}
}

func givesOneOfItsOwn(counter: *Counter, action: func||(), isOwn: bool)
    where never writes
{
    var chosen = action
    if isOwn
    {
        chosen = func|counter|() { counter.total = 5; }
    }

    runs(chosen)     // swc-expected-error {{strict_err_effect}}
}

func runsTwo(first, second: func||())
    where never writes
{
    first()
    second()
}

// The first one is right, and does not hide the second.
func givesTwo(counter: *Counter)->u32
    where never writes
{
    var total = 0_u32
    runsTwo(func|ref total|() { total = 5; }, func|counter|() { counter.total = 5; })     // swc-expected-error {{strict_err_effect}}
    return total
}

// Right.
func givesTwoOfItsOwn()->u32
    where never writes
{
    var total = 0_u32
    var count = 0_u32
    runsTwo(func|ref total|() { total = 5; }, func|ref count|() { count = 5; })
    return total + #wrap count
}
