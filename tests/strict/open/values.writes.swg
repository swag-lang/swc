#global #[Swag.StrictSafety]
#global public
using Core

// A function that 'never writes' stores nothing that its caller can see. It can write its variables, its result and what it
// allocates.

struct Counter
{
    value: u32
    total: u32
}

struct Shape
{
    counter: Own!{Counter}
}

var g_Last:   u32
var g_Atomic: Swag.AtomicValue!{u32}

func writesParameter(counter: *Counter)
    where never writes
{
    counter.value = 1     // swc-expected-error {{strict_err_effect}}
}

func addsToParameter(value: *u32)
    where never writes
{
    deref value += 1     // swc-expected-error {{strict_err_effect}}
}

func writesElement(values: [..] u32)
    where never writes
{
    if values.count
    {
        values[0] = 1     // swc-expected-error {{strict_err_effect}}
    }
}

func writesGlobal(value: u32)
    where never writes
{
    g_Last = value     // swc-expected-error {{strict_err_effect}}
}

func writesThroughAnAlias(counter: *Counter)
    where never writes
{
    let same  = counter
    let value = ref same.value
    deref value = 1     // swc-expected-error {{strict_err_effect}}
}

func writesOneOfTwo(counter: *Counter, isShared: bool)
    where never writes
{
    var own   = Counter{1, 2}
    let place = isShared ? counter : ref own
    place.value = 3     // swc-expected-error {{strict_err_effect}}
    discard own.total
}

func writesOnOnePath(counter: *Counter, isAsked: bool)
    where never writes
{
    if isAsked
    {
        counter.value = 0     // swc-expected-error {{strict_err_effect}}
    }
}

// What an owner of the caller owns belongs to the caller too.
func writesThroughAnOwner(shape: *Shape)
    where never writes
{
    shape.counter.getMutable().value = 1     // swc-expected-error {{strict_err_effect}}
}

func copiesOver(target: *Counter, source: *const Counter)
    where never writes
{
    deref target = deref source     // swc-expected-error {{strict_err_effect}}
}

func writesReceiverInALoop(counters: [..] Counter)
    where never writes
{
    for ref item in counters
    {
        item.total = 0     // swc-expected-error {{strict_err_effect}}
    }
}

func addsToAnAtomic()
    where never writes
{
    discard g_Atomic.add(1)     // swc-expected-error {{strict_err_effect}}
}

// A lock is storage that the others see, and who had it before can have written.
func takesALock(lock: *Swag.Mutex)
    where never writes
{
    Swag.scopedLock(lock)     // swc-expected-error {{strict_err_effect}}
}

// What ends for the caller is written, whatever the other clauses say.
func endsText(text: *String)
    where never writes
    where ends text.buffer
{
    text.clear()     // swc-expected-error {{strict_err_effect}}
}

func observes(value: u32)
{
    discard value
}

func callsWithoutThePromise(value: u32)
    where never writes
{
    observes(value)     // swc-expected-error {{strict_err_effect}}
}

private func hiddenWrite(counter: *Counter)
{
    counter.value = 1
}

private func hiddenByTwo(counter: *Counter)
{
    hiddenWrite(counter)
}

// The body of a private function is known, and this one writes.
func callsAPrivateWrite(counter: *Counter)
    where never writes
{
    hiddenByTwo(counter)     // swc-expected-error {{strict_err_effect}}
}

// The type of a function that is called by its address promises nothing.
func callsAnUnknownFunction(callback: func(u32), value: u32)
    where never writes
{
    callback(value)     // swc-expected-error {{strict_err_effect}}
}

interface IShown
{
    mtd const show()->u32;
}

func callsAnInterface(shown: IShown)->u32
    where never writes
{
    return shown.show()     // swc-expected-error {{strict_err_effect}}
}

func writesInAClosure(counter: *Counter)
    where never writes
{
    let set = func|counter|() { counter.value = 1; }
    set()     // swc-expected-error {{strict_err_effect}}
}

private func sizeOfPair(first, second: u32)->u32 => first + #wrap second

private func fillsCounter(counter: *Counter)
{
    counter.value = 4
}

// Right: it only reads.
func reads(counter: *const Counter)->u32
    where never writes => counter.value

// Right: a private function has the promise when its body shows it, without a clause.
func callsPrivateRead(counter: *const Counter)->u32
    where never writes => sizeOfPair(counter.value, counter.total)

// Right: its variables are its own.
func writesLocals(values: [..] const u32)->u32
    where never writes
{
    var sum     = 0_u32
    var counter = Counter{0, 0}
    for value in values
    {
        sum += #wrap value
        counter.value = value
    }

    return sum + #wrap counter.value
}

// Right: the pointer only shows a variable of this function.
func writesLocalByAddress()->u32
    where never writes
{
    var counter = Counter{0, 0}
    let place   = ref counter
    place.value = 2
    return counter.value
}

// Right or wrong is said by who calls: a private function that only writes its parameter writes a variable of this one.
func fillsLocal()->u32
    where never writes
{
    var counter = Counter{0, 0}
    fillsCounter(ref counter)     // swc-expected-error {{strict_err_effect}}
    return counter.value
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

// Right: the result is not there before the call.
func writesResult(value: u32)->Counter
    where never writes
{
    var result: #returntype
    result.value = value
    result.total = value
    return result
}

// Right: nobody else has the new storage.
func writesNewStorage(value: u32)->Own!{Counter}
    where never writes
{
    var result = Own!{Counter}.create(Counter{value, 0})
    result.getMutable().total = value
    return result
}

// Right: what it gets by value is its own.
func writesValue(counter: Counter)->u32
    where never writes
{
    var own = counter
    own.value = 0
    return own.total
}

// Right: the write is after the calls, and this function promises nothing.
func readsThenWrites(counter: *Counter)
{
    let value = reads(counter)
    counter.total = value
}
