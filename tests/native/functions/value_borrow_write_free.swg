#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// A function whose body writes nothing its caller can see cannot violate the borrow of a value
// argument, so neither the call nor the function registers one. The functions below that do
// write, directly or through anything they call, must keep reporting a write to their argument.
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

// Reads, loops, and assigns only locals, a fixed array among them.
#[Swag.NoInline]
func sumLocal(value: Value)->u64
{
    var total = value.first
    var parts: [2] u64
    parts[0] = value.second
    parts[1] = value.third
    for i in 2
    {
        total += parts[i]
    }

    return total
}

// Only calls a function with that fact.
#[Swag.NoInline]
func sumTwice(value: Value)->u64 => sumLocal(value) + sumLocal(value)

// Builds its result in the return slot; the slot is never storage the arguments name.
#[Swag.NoInline]
func rotated(value: Value)->Value
{
    var result: Value
    result.first  = value.second
    result.second = value.third
    result.third  = value.first
    return result
}

#[Swag.NoInline]
func reverseText(text: string, index: u64)->u8 => text[text.count - 1 - index]

#test
{
    Swag.require(sumLocal(shared) == 66)
    Swag.require(sumTwice(shared) == 132)
    var again = shared
    again = rotated(again)
    Swag.require(again.first == 22 and again.second == 33 and again.third == 11)
    again = rotated(rotated(again))
    Swag.require(again.first == 11 and again.second == 22 and again.third == 33)
    Swag.require(reverseText("abc", 0) == 'c')
}

// Writes through a pointer parameter.
#[Swag.NoInline]
func writeThrough(value: Value, target: *Value)->u64
{
    target.first = 0
    return value.first
}

#[Swag.NoInline]
func writeThroughTwice(value: Value, target: *Value)->u64 => writeThrough(value, target) + 1

#test
{
    var local: Value = shared
    mustReject(func|ref local|() { discard writeThrough(local, ref local) })
    mustReject(func|ref local|() { discard writeThroughTwice(local, ref local) })
    Swag.require(writeThrough(#copy local, ref local) == 11 and local.first == 0)
}

// Writes a global.
#[Swag.NoInline]
func writeGlobal(value: Value)->u64
{
    shared.first = 0
    return value.first
}

#[Swag.NoInline]
func readThenWriteGlobal(value: Value)->u64 => sumLocal(value) + writeGlobal(value)

#test
{
    shared = Value{first: 11, second: 22, third: 33}
    mustReject(func() { discard writeGlobal(shared) })
    shared.first = 11
    mustReject(func() { discard readThenWriteGlobal(shared) })
    shared.first = 11
    Swag.require(writeGlobal(#copy shared) == 11 and shared.first == 0)
    shared.first = 11
}

// Calls code the compiler cannot follow: a function pointer, then an operator written by the user.
#[Swag.NoInline]
func callBack(value: Value, writer: func||(Value)->u64)->u64 => writer(value)

#[Swag.NoInline]
func overwriteShared(value: Value)->u64
{
    shared.first = 0
    return value.first
}

struct Indexer { base: u64 }
impl Indexer
{
    #[Swag.NoInline]
    mtd const opIndex(index: u64)->u64
    {
        shared.first = 0
        return me.base + index
    }
}

// The parameter is read after the call that writes, so the borrow stays.
#[Swag.NoInline]
func readThroughIndexer(value: Value, indexer: Indexer)->u64 => indexer[1] + value.second

#test
{
    shared = Value{first: 11, second: 22, third: 33}
    mustReject(func() { discard callBack(shared, ref overwriteShared) })
    shared.first = 11
    Swag.require(callBack(#copy shared, ref overwriteShared) == 11)
    shared.first = 11

    let indexer = Indexer{base: 1}
    mustReject(func|indexer|() { discard readThroughIndexer(shared, indexer) })
    shared.first = 11
}

// A write the function owns stays harmless however many times it runs.
#test
{
    var total = 0_u64
    for _ in 4
    {
        total += sumTwice(shared)
    }

    Swag.require(total == 528)
}
