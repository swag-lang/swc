#global private

interface IValue
{
    mtd value()->s32
}

interface IReset
{
    mtd reset()
}

struct Counter
{
    count: s32
}

impl IValue for Counter
{
    mtd value()->s32 => .count
}

impl IReset for Counter
{
    mtd reset() { .count = 0 }
}

struct Wrapper
{
    prefix:        s64
    using counter: Counter
}

struct Missing {}

alias CounterAlias = Counter
alias ValueAlias   = IValue

func readValue!{T}(value: *T)->s32
    where (T is IValue)
{
    let view = cast(IValue, value)
    return view.value()
}

func readAndReset!{T}(value: *T)->s32
    where (T is IValue) and (T is IReset)
{
    let view     = cast(IValue, value)
    let result   = view.value()
    let resetter = cast(IReset, value)
    resetter.reset()
    return result
}

func classify!{T}(value: T)->s32 where (T is IValue)       => 1
func classify!{T}(value: T)->s32 where not ((T is IValue)) => 2

struct Holder!{T} where (T is IValue)
{
    value: T
}

#test
{
    #assert((Counter is IValue))
    #assert((CounterAlias is ValueAlias))
    #assert((Wrapper is IValue))
    #assert((IValue is IValue))
    #assert(not ((IReset is IValue)))
    #assert(not ((Missing is IValue)))
    #assert(not ((s32 is IValue)))
    #assert((#type *Counter) is IValue)

    var value = Counter{42}
    Swag.require(readValue(ref value) == 42)
    Swag.require(readValue!{Counter}(ref value) == 42)
    Swag.require(classify(value) == 1)
    Swag.require(classify(Missing{}) == 2)

    let direct   = cast(IValue, value)
    let pointer  = cast(IValue, ref value)
    let explicit = cast(IValue, ref value)
    Swag.require(direct.value() == explicit.value())
    Swag.require(pointer.value() == explicit.value())
    #assert(#typeof(pointer) == IValue)

    var wrapper = Wrapper{prefix: 10, counter: Counter{21}}
    let wrapped = cast(ValueAlias, ref wrapper)
    Swag.require(wrapped.value() == 21)
    Swag.require(readValue(ref wrapper) == 21)
    Swag.require(readAndReset(ref wrapper) == 21)
    Swag.require(wrapper.count == 0)

    var holder: Holder!{Counter} = {value: Counter{12}}
    Swag.require(readValue(ref holder.value) == 12)

    let same = cast(IValue, pointer)
    Swag.require(same.value() == 42)
    let concrete = catch cast(maybe *Counter, pointer) orelse null
    Swag.require(concrete!.count == 42)
    Swag.require((pointer is Counter))
}
