#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// Runtime versions of the constructor, publication, and callback cases from the static experiment.
struct Value { first, second, third: u64 }
func mustReject(action: func||())
{
    let caught = Swag.catchPanic(action)
    Swag.assert(caught.raised)
    Swag.assert(isBorrowReport(caught.message()))
}

struct SelfValue { value, padding: u64, target: maybe *SelfValue }
impl SelfValue
{
    #[Swag.Implicit]
    mtd opSet(value: u64) { .value = value
        .target = me }
}
#[Swag.NoInline]
func writeConstructed(value: SelfValue)->u64
{
    value.target!.value = 0
    return value.value
}
#test
{
    mustReject(func() { discard writeConstructed(179_u64) })
}

var globalValue: Value
struct MovedValue { first, second, third: u64 }
impl MovedValue
{
    mtd opPostMove() { globalValue.first = 0 }
}
#[Swag.NoInline]
func readSelection(value: Value, selected: MovedValue)->u64 => value.first + selected.first
#test
{
    for selectFirst in [true, false]
    {
        globalValue.first = 181
        var first, second: MovedValue
        mustReject(func|selectFirst, ref first, ref second|() {
            discard readSelection(globalValue, selectFirst ? #copy first : #copy second)
        })
        Swag.require(globalValue.first == 181)
    }
}

alias Writer = func(Value, *Value)->u64
#[Swag.NoInline]
func write(value: Value, target: *Value)->u64
{
    target.first = 0
    return value.first
}
#test
{
    var value: Value = Value{first: 191}
    let encoded      = cast(u64, cast(*void, ref write))
    let callback     = cast(Writer, cast(*void, encoded))
    mustReject(func|callback, ref value|() { discard callback(value, ref value) })
    Swag.require(value.first == 191)
    let observed = callback(#copy value, ref value)
    Swag.require(observed == 191 and value.first == 0)
}

var published: u64
#[Swag.NoInline]
func publish(address: u64) { discard Swag.atomicExchange(ref published, address) }
struct PublishedValue { first, second, third: u64 }
impl PublishedValue
{
    #[Swag.Implicit]
    mtd opSet(value: u64) { .first = value
        publish(cast(u64, me)) }
    mtd opPostCopy() { publish(cast(u64, me)) }
}
#[Swag.NoInline]
func mutatePublished(value: PublishedValue, target: *PublishedValue)->u64
{
    target.first = 0
    return value.first
}
#test
{
    var value: PublishedValue = PublishedValue{first: 193}
    mustReject(func|ref value|() {
        discard mutatePublished(#copy value, cast(*PublishedValue, published))
    })
    Swag.require(value.first == 193)
    published = 0
}

#[Swag.NoInline]
func replaceString(value: string, target: *string)->u64
{
    deref target = "replacement"
    return value.count
}
#[Swag.NoInline]
func replaceSlice(value: [..] u64, target: *[..] u64, replacement: [..] u64)->u64
{
    deref target = replacement
    return value.count
}
#test
{
    var text = "original"
    mustReject(func|ref text|() { discard replaceString(text, ref text) })
    Swag.require(text == "original")
    let length = replaceString(#copy text, ref text)
    Swag.require(length == 8 and text == "replacement")

    var first          = [1_u64, 2]
    var second         = [3_u64, 4, 5]
    var view: [..] u64 = first
    mustReject(func|ref view, ref second|() { discard replaceSlice(view, ref view, second) })
    Swag.require(view.count == 2)
    let count = replaceSlice(#copy view, ref view, second)
    Swag.require(count == 2 and view.count == 3)
}

struct BorrowError {}
#[Swag.NoInline]
func failWhileBorrowing(value: Value, observed: *u64) fail
{
    defer deref observed = value.first
    fail BorrowError{}
}
#[Swag.NoInline]
func failLater()->u64 fail { fail BorrowError{} }
#[Swag.NoInline]
func readLater(value: Value, later: u64)->u64 => value.first + later
#[Swag.NoInline]
func readFailingLater(value: Value)->u64 fail => readLater(value, try failLater())
#test
{
    var value:    Value = Value{first: 197}
    var observed: u64
    catch failWhileBorrowing(value, ref observed)
    Swag.require(observed == 197)
    value.first = 199
    discard catch readFailingLater(value)
    value.first = 211
    Swag.require(value.first == 211)
}

#[Swag.NoInline]
func writeInDefer(value: Value, target: *Value)->u64
{
    defer target.first = 0
    return value.first
}
#test
{
    var value: Value = Value{first: 223}
    mustReject(func|ref value|() { discard writeInDefer(value, ref value) })
    Swag.require(value.first == 223)
    let observed = writeInDefer(#copy value, ref value)
    Swag.require(observed == 223 and value.first == 0)
}

#[Swag.NoInline]
func writeByte(value: Value, target: [*] u8, offset: u64, count: u64)->u64
{
    Swag.memset(target + offset, 0, count)
    return value.first
}
#test
{
    var values: [3] Value
    values[1].first = 227
    let bytes = cast([*] u8, ref values)
    let width = #sizeof(Value)
    // Empty and adjacent ranges are valid; crossing either boundary by one byte is not.
    let empty  = writeByte(values[1], bytes, width, 0)
    let before = writeByte(values[1], bytes, width - 1, 1)
    let after  = writeByte(values[1], bytes, width * 2, 1)
    Swag.require(empty == 227 and before == 227 and after == 227)
    mustReject(func|ref values, bytes, width|() { discard writeByte(values[1], bytes, width - 1, 2) })
    mustReject(func|ref values, bytes, width|() { discard writeByte(values[1], bytes, width * 2 - 1, 2) })
    Swag.require(values[1].first == 227)
}

// The caller must protect an earlier argument before evaluating the next one,
// including calls emitted directly inside a test or compiler-run entry point.
#[Swag.NoInline]
func probeEarlierArgument(target: *Value, borrowed: bool)->u64
{
    let caught = Swag.catchPanic(func|target|() { target.first = 0 })
    Swag.assert(caught.raised == borrowed)
    if borrowed
    {
        Swag.assert(isBorrowReport(caught.message()))
    }
    return 1
}
#[Swag.NoInline]
func sumEarlierArgument(value: Value, other: u64)->u64 => value.first + other
#[Swag.Inline]
func inlineEarlierArgument(value: Value, other: u64)->u64 => value.first + other
#test
{
    var value: Value = Value{first: 229}
    let ordinary     = sumEarlierArgument(value, probeEarlierArgument(ref value, true))
    Swag.require(ordinary == 230 and value.first == 229)
    let copied = sumEarlierArgument(#copy value, probeEarlierArgument(ref value, false))
    Swag.require(copied == 230 and value.first == 0)
}
#test
{
    var value: Value = Value{first: 233}
    let inlined      = inlineEarlierArgument(value, probeEarlierArgument(ref value, true))
    Swag.require(inlined == 234 and value.first == 233)
    let copied = inlineEarlierArgument(#copy value, probeEarlierArgument(ref value, false))
    Swag.require(copied == 234 and value.first == 0)
}

#test
{
    const computed = #run sumEarlierArgument(Value{241, 0, 0}, 1)
    Swag.require(computed == 242)
}

#[Swag.NoInline]
func floatArgument(value: Value)->f64 => cast(f64, value.first) + 0.5
#test
{
    const computed = #run floatArgument(Value{251, 0, 0})
    Swag.require(computed == 251.5)
    const blockComputed = #run { return sumEarlierArgument(Value{257, 0, 0}, 1) }
    Swag.require(blockComputed == 258)
}

#[Swag.Inline]
func replaceAny(value: any, target: *any)->s32
{
    deref target = 0_s32
    return assume cast(s32, value)
}
#test
{
    var value: any = 283_s32
    mustReject(func|ref value|() { discard replaceAny(value, ref value) })
    let observed = replaceAny(#copy value, ref value)
    Swag.require(observed == 283 and assume cast(s32, value) == 0)
}

#[Swag.NoInline]
func readBesidePublished(value: PublishedValue, other: u64)->u64 => value.first + other
#[Swag.NoInline]
func writePublished()->u64
{
    cast(*PublishedValue, published).first = 0
    return 1
}
#test
{
    var value: PublishedValue = PublishedValue{first: 293}
    mustReject(func|ref value|() { discard readBesidePublished(#copy value, writePublished()) })
    Swag.require(value.first == 293)
    published = 0
}

#[Swag.NoInline]
func readAcrossTask(value: Value, target: *Value)->u64
{
    var caught = false
    var group: Swag.TaskGroup
    group.spawn(func|target, ref caught|() {
        let panic = Swag.catchPanic(func|target|() { target.first = 0 })
        caught = panic.raised and isBorrowReport(panic.message())
    })
    expect group.join()
    Swag.assert(caught)
    return value.first
}

// Joining orders the accesses; the guard observes an existing borrow across task contexts.
#test
{
    var value: Value = Value{first: 307}
    let observed     = readAcrossTask(value, ref value)
    Swag.require(observed == 307 and value.first == 307)
    value.first = 311
    Swag.require(value.first == 311)
}

var defaultValue: Value
#[Swag.NoInline]
func readDefault(value: Value, extra: u64 = 1)->u64
{
    defaultValue.first = 0
    return value.first + extra
}
#[Swag.Inline]
func readInlineDefault(value: Value, extra: u64 = 1)->u64
{
    defaultValue.first = 0
    return value.first + extra
}
#test
{
    defaultValue.first = 313
    mustReject(func() { discard readDefault(defaultValue) })
    Swag.require(defaultValue.first == 313)
    mustReject(func() { discard readInlineDefault(defaultValue) })
    Swag.require(defaultValue.first == 313)
    let observed = readDefault(#copy defaultValue)
    Swag.require(observed == 314 and defaultValue.first == 0)
}

#[Swag.NoInline]
func makePublished()->PublishedValue
{
    var result: #returntype
    result.first = 331
    publish(cast(u64, ref result))
    return result
}
#[Swag.Inline]
func makeInlinePublished()->PublishedValue
{
    var result: #returntype
    result.first = 337
    publish(cast(u64, ref result))
    return result
}

// Publication from construction and return storage must be protected before the next argument.
#test
{
    mustReject(func() { discard readBesidePublished(makePublished(), writePublished()) })
    published = 0
    mustReject(func() { discard readBesidePublished(makeInlinePublished(), writePublished()) })
    published = 0
    mustReject(func() { discard readBesidePublished(347_u64, writePublished()) })
    published = 0
}

// The report starts with the write and the borrow: 'catchPanic' keeps 256 bytes of it.
func isBorrowReport(message: string)->bool
{
    const Prefix = "write of "
    const Middle = " bytes borrowed by "
    if message.count < Prefix.count or Swag.memcmp(message.buffer, Prefix.buffer, Prefix.count) != 0
    {
        return false
    }

    for i in message.count - Middle.count + 1
    {
        if Swag.memcmp(message.buffer + i, Middle.buffer, Middle.count) == 0
        {
            return true
        }
    }

    return false
}
