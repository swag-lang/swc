#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// A by-value parameter that the function reads only before anything it runs can write memory
// needs no borrow: nothing can meet the borrow while the parameter is still being read. Any read
// that may come after such a write, and any use that is not a plain read, keeps the borrow.
struct Value { first, second, third: u64 }

func mustReject(action: func||())
{
    let caught = Swag.catchPanic(action)
    Swag.require(caught.raised)
    const Prefix = "write of "
    Swag.require(caught.message().count >= Prefix.count)
    Swag.require(Swag.memcmp(caught.message().buffer, Prefix.buffer, Prefix.count) == 0)
}

var shared: Value = Value{first: 11, second: 22, third: 33}

interface IPoker { mtd poke() }

struct Poker {}
impl IPoker for Poker
{
    #[Swag.NoInline]
    mtd impl poke()
    {
        shared.first = 0
    }
}

// The allocator shape: the descriptor is read, then an interface call writes the storage it came from.
#[Swag.NoInline]
func readThenCall(value: Value, poker: IPoker)->u64
{
    let sum = value.first + value.second + value.third
    poker.poke()
    return sum
}

#test
{
    shared = Value{first: 11, second: 22, third: 33}
    var poker: Poker
    let itf = cast(IPoker, ref poker)
    Swag.require(readThenCall(shared, itf) == 66)
    Swag.require(shared.first == 0)
    shared.first = 11
}

// A read that only comes before a pointer write.
#[Swag.NoInline]
func readThenWritePointer(value: Value, target: *Value)->u64
{
    let first = value.first
    target.first = 0
    return first
}

#test
{
    var local: Value = shared
    Swag.require(readThenWritePointer(local, ref local) == 11)
    Swag.require(local.first == 0)
}

// The negative cases: each reads the parameter after a write that can reach its storage.
#[Swag.NoInline]
func readAfterPointerWrite(value: Value, target: *Value)->u64
{
    target.first = 0
    return value.first
}

#[Swag.NoInline]
func readAfterIndirectCall(value: Value, writer: func||())->u64
{
    writer()
    return value.first
}

#[Swag.NoInline]
func readInWritingLoop(value: Value, target: *Value)->u64
{
    var total = 0_u64
    for _ in 3
    {
        total        += value.first
        target.first = 0
    }

    return total
}

#[Swag.NoInline]
func sumValue(value: Value)->u64 => value.first + value.second + value.third

#[Swag.NoInline]
func passAfterWrite(value: Value, target: *Value)->u64
{
    target.first = 0
    return sumValue(value)
}

#[Swag.NoInline]
func addTo(value: Value, other: u64)->u64 => value.first + other

#[Swag.NoInline]
func bump()->u64
{
    shared.first = 0
    return 1
}

#[Swag.NoInline]
func zeroShared() { shared.first = 0 }

#[Swag.NoInline]
func takeAddress(value: Value, target: *Value)->u64
{
    let view = ref value
    target.first = 0
    return view.first
}

#[Swag.NoInline]
func readAfterInterfaceCall(value: Value, poker: IPoker)->u64
{
    poker.poke()
    return value.first
}

#test
{
    var local: Value = shared
    mustReject(func|ref local|() { discard readAfterPointerWrite(local, ref local) })

    mustReject(func|ref local|() { discard readInWritingLoop(local, ref local) })
    mustReject(func|ref local|() { discard passAfterWrite(local, ref local) })
    mustReject(func|ref local|() { discard takeAddress(local, ref local) })

    shared = Value{first: 11, second: 22, third: 33}
    mustReject(func() { discard readAfterIndirectCall(shared, ref zeroShared) })

    shared.first = 11
    mustReject(func() { discard addTo(shared, bump()) })

    shared.first = 11
    var poker: Poker
    let itf = cast(IPoker, ref poker)
    mustReject(func|itf|() { discard readAfterInterfaceCall(shared, itf) })
    shared.first = 11
}

// A call whose result an implicit conversion widens is still a call: it must not hide behind it.
#[Swag.NoInline]
func writeByte()->u8
{
    shared.first = 0
    return 1
}

#[Swag.NoInline]
func addHidden(value: Value)->u64 => writeByte() + value.first

#[Swag.NoInline]
func readAfterHidden(value: Value)->u64
{
    let step: u64 = writeByte()
    return step + value.first
}

#test
{
    shared = Value{first: 11, second: 22, third: 33}
    mustReject(func() { discard addHidden(shared) })
    shared.first = 11
    mustReject(func() { discard readAfterHidden(shared) })
    shared.first = 11
}

// A branch that always returns carries nothing to the code after it.
#[Swag.NoInline]
func readAfterReturningBranch(value: Value, poker: IPoker, early: bool)->u64
{
    if early
    {
        poker.poke()
        return 1
    }

    return value.first + value.second
}

// The same branch without the return: the write reaches the read after it.
#[Swag.NoInline]
func readAfterFallingBranch(value: Value, poker: IPoker, early: bool)->u64
{
    var result = 0_u64
    if early
    {
        poker.poke()
        result = 1
    }

    return result + value.first
}

// Forwarded to an inline callee that reads it before it writes, or after.
#[Swag.Inline]
func inlineReadFirst(value: Value, poker: IPoker)->u64
{
    let sum = value.first + value.second
    poker.poke()
    return sum
}

#[Swag.Inline]
func inlineReadLast(value: Value, poker: IPoker)->u64
{
    poker.poke()
    return value.first
}

#[Swag.NoInline]
func forwardEarly(value: Value, poker: IPoker)->u64 => inlineReadFirst(value, poker)

#[Swag.NoInline]
func forwardLate(value: Value, poker: IPoker)->u64 => inlineReadLast(value, poker)

#test
{
    var poker: Poker
    let itf = cast(IPoker, ref poker)

    shared = Value{first: 11, second: 22, third: 33}
    Swag.require(readAfterReturningBranch(shared, itf, false) == 33)
    Swag.require(readAfterReturningBranch(shared, itf, true) == 1)
    shared.first = 11
    Swag.require(forwardEarly(shared, itf) == 33)
    shared.first = 11

    mustReject(func|itf|() { discard readAfterFallingBranch(shared, itf, true) })
    shared.first = 11
    mustReject(func|itf|() { discard forwardLate(shared, itf) })
    shared.first = 11
}
