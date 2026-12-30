#global private

const ScalarValue = #run
{
    let base = 20
    return (base + 1) * 2
}

const PowerOfTwo: [4] s32 = #run
{
    var arr: [4] s32
    for i in arr.count
    {
        arr[i] = 1 << cast(u32, i)
    }
    return arr
}

const DeducePowerOfTwo = #run
{
    return [1, 2, 3, 4]
}

const PersistentText: string = #run
{
    var data: [3] u8
    data[0] = 'a'
    data[1] = 'b'
    data[2] = data[1] + 1
    return cast(string, data)
}

const PersistentBytes: [..] const u8 = #run
{
    var data: [4] u8
    data[0] = 1
    data[1] = 2
    data[2] = 3
    data[3] = 4
    return cast([..] const u8, data)
}

struct TextHolder
{
    text: string
}

struct BytesHolder
{
    bytes: [..] const u8
}

struct AnyPair
{
    item:  any
    other: any
}

#[Swag.Strict]
alias RunStrictAny = any

const PersistentTextHolder: TextHolder = #run
{
    var data: [3] u8
    data[0] = 'a'
    data[1] = 'b'
    data[2] = data[1] + 1

    var holder: TextHolder
    holder.text = cast(string, data)
    return holder
}

const PersistentStringArray: [1] string = #run
{
    var data: [3] u8
    data[0] = 'a'
    data[1] = 'b'
    data[2] = data[1] + 1

    return [cast(string, data)]
}

const PersistentAnyPair: AnyPair = #run
{
    var pair: AnyPair
    pair.item  = "abc"
    pair.other = "def"
    return pair
}

const PersistentAnyArray: [2] any = #run
{
    return [cast(any, "first"), cast(any, "second")]
}

const PersistentStrictAny: RunStrictAny = #run
{
    let value = cast(RunStrictAny, "strict")
    return value
}

const PersistentStrictAnyArray: [2] RunStrictAny = #run
{
    return [cast(RunStrictAny, "left"), cast(RunStrictAny, "right")]
}

const PersistentBytesHolder: BytesHolder = #run
{
    var data: [4] u8
    data[0] = 1
    data[1] = 2
    data[2] = 3
    data[3] = 4

    var holder: BytesHolder
    holder.bytes = cast([..] const u8, data)
    return holder
}

#[Swag.Compiler]
func assertCompilerOnlyRunCall(value: string)
{
    Swag.assert(value == "inside compiler-only run call")
}

func functionScopedRunBlock()
{
    #run
    {
        #assert(#curlocation.funcName == "functionScopedRunBlock")
    }
}

func functionScopedCompilerOnlyRunCall()
{
    #run
    {
        let value = "inside compiler-only run call"
        assertCompilerOnlyRunCall(value)
    }
}

func functionScopedShortCompilerOnlyRunCall()
{
    #run assertCompilerOnlyRunCall("inside compiler-only run call")
}

#assert(#typeof(ScalarValue) == s32)
#assert(ScalarValue == 42)
#assert(#typeof(PowerOfTwo) == #type [4] s32)
#assert(PowerOfTwo[0] == 1)
#assert(PowerOfTwo[1] == 2)
#assert(PowerOfTwo[2] == 4)
#assert(PowerOfTwo[3] == 8)
#assert(#typeof(DeducePowerOfTwo) == #type [4] s32)
#assert(DeducePowerOfTwo[0] == 1)
#assert(DeducePowerOfTwo[3] == 4)
#assert(PersistentText == "abc")
#assert(PersistentTextHolder.text == "abc")
#assert(PersistentStringArray[0] == "abc")
#assert(assume cast(string, PersistentAnyPair.item) == "abc")
#assert(assume cast(string, PersistentAnyPair.other) == "def")
#assert(assume cast(string, PersistentAnyArray[0]) == "first")
#assert(assume cast(string, PersistentAnyArray[1]) == "second")
#assert(assume cast(string, PersistentStrictAny) == "strict")
#assert(assume cast(string, PersistentStrictAnyArray[0]) == "left")
#assert(assume cast(string, PersistentStrictAnyArray[1]) == "right")
#assert(PersistentBytes.count == 4)
#assert(PersistentBytes[0] == 1)
#assert(PersistentBytes[3] == 4)
#assert(PersistentBytesHolder.bytes.count == 4)
#assert(PersistentBytesHolder.bytes[0] == 1)
#assert(PersistentBytesHolder.bytes[3] == 4)

// #run blocks in function scope and any persistence
#test
{
    functionScopedRunBlock()
    functionScopedCompilerOnlyRunCall()
    functionScopedShortCompilerOnlyRunCall()

    let value = #run
    {
        var pair: AnyPair
        pair.item  = "abc"
        pair.other = "def"
        return pair
    }

    let values = #run
    {
        return [cast(any, "first"), cast(any, "second")]
    }

    Swag.require(assume cast(string, value.item) == "abc")
    Swag.require(assume cast(string, value.other) == "def")
    Swag.require(assume cast(string, values[0]) == "first")
    Swag.require(assume cast(string, values[1]) == "second")
}
