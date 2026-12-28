#global private

interface ICastValue
{
    mtd value()->s32
}

interface ICastLabel
{
    mtd label()->string
}

struct CastValue
{
    number: s32 = 42
}

struct OtherCastValue {}

impl ICastValue for CastValue
{
    mtd value()->s32 => .number
}

impl ICastLabel for CastValue
{
    mtd label()->string => "value"
}

func readCastValue!{T}(value: *T)->s32
    #when T is ICastValue
{
    let view = cast(ICastValue, value)
    return view.value()
}

#test
{
    var value: CastValue
    let itf      = cast(ICastValue, ref value)
    let concrete = catch cast(maybe *CastValue, itf) orelse null
    Swag.require(concrete == ref value)
    let castResult1 = catch cast(maybe *OtherCastValue, itf) orelse null
    Swag.require(castResult1 == null)
    Swag.require(assume cast (*CastValue, itf) == ref value)
    let label = catch cast(maybe ICastLabel, itf) orelse null
    if label != null
    {
        Swag.require(label.label() == "value")
    }
    Swag.require(label != null)
    let directLabel: ICastLabel = ref value
    Swag.require(label == directLabel)
    Swag.require(readCastValue(ref value) == 42)
}

#test
{
    var value: CastValue
    var boxed: any = ref value
    Swag.require((catch cast(maybe *CastValue, boxed) orelse null) == ref value)
    let castResult2 = catch cast(maybe *OtherCastValue, boxed) orelse null
    Swag.require(castResult2 == null)
    let view = catch cast(maybe ICastValue, boxed) orelse null
    if view != null
    {
        Swag.require(view.value() == 42)
    }
    Swag.require(view != null)
}

#test
{
    var boxed: any = 17_s32
    let value      = catch cast(maybe *s32, boxed) orelse null
    Swag.require(value == null)
    Swag.require((catch cast(maybe *const s32, boxed) orelse null) != null)
    let castResult3 = catch cast(maybe *s64, boxed) orelse null
    Swag.require(castResult3 == null)
    Swag.require(assume cast (s32, boxed) == 17)
}

// Constant-backed any values stay readable and cannot lend mutable storage.
#test
{
    var literalBox: any = 42_s32
    Swag.require(Swag.kindOf(literalBox) == s32)
    Swag.require((catch cast(maybe *s32, literalBox) orelse null) == null)
    Swag.require((catch cast(maybe *const s32, literalBox) orelse null) != null)
    if literalBox is s32 as number
    {
        deref number = 0
    }
    Swag.require(assume cast(s32, literalBox) == 42)

    const value: s32 = 43
    var constantBox: any = value
    Swag.require(Swag.kindOf(constantBox) == s32)
    Swag.require((catch cast(maybe *s32, constantBox) orelse null) == null)
    Swag.require((catch cast(maybe *const s32, constantBox) orelse null) != null)
    Swag.require(assume cast(s32, constantBox) == 43)

    var recordBox: any = CastValue{number: 46}
    Swag.require(Swag.kindOf(recordBox) == CastValue)
    Swag.require((catch cast(maybe *CastValue, recordBox) orelse null) == null)
    let recordValue = catch cast(maybe *const CastValue, recordBox) orelse null
    Swag.require(recordValue != null)
    if recordValue != null
    {
        Swag.require((deref recordValue).number == 46)
    }
    var recordCopy = assume cast(CastValue, recordBox)
    recordCopy.number = 47
    Swag.require(recordCopy.number == 47)
    if recordValue != null
    {
        Swag.require((deref recordValue).number == 46)
    }
}

// A mutable local remains writable through the same dynamic cast.
#test
{
    var value: s32 = 44
    var boxed: any = value
    let pointer    = catch cast(maybe *s32, boxed) orelse null
    Swag.require(pointer != null)
    deref pointer = 45
    Swag.require(value == 45)
}

#assert(CastValue is ICastValue)
#assert(not (OtherCastValue is ICastValue))
#assert(not (s32 is ICastValue))

#test
{
    var value:    CastValue
    let readOnly: *const CastValue = ref value
    let boxed:    const any        = readOnly
    Swag.require((catch cast(maybe *const CastValue, boxed) orelse null) == readOnly)
    let absent: maybe *CastValue = null
    let castResult4 = cast(maybe *CastValue, absent)
    Swag.require(castResult4 == null)
}

#test
{
    var value: CastValue
    let itf        = cast(ICastValue, ref value)
    let boxed: any = itf
    Swag.require((catch cast(maybe *CastValue, boxed) orelse null) == ref value)
    let label = catch cast(maybe ICastLabel, boxed) orelse null
    Swag.require(label != null)
    Swag.require(label.label() == "value")
}

#test
{
    let source = Swag.makeInterface(null, CastValue, ICastValue)
    let target = catch cast(maybe ICastLabel, source) orelse null
    Swag.require(target != null)
    Swag.require(target.label() == "value")
    let castResult5 = catch cast(maybe *CastValue, source) orelse null
    Swag.require(castResult5 == null)
    let absent: maybe *CastValue = null
    let castResult6 = cast(maybe ICastLabel, absent)
    Swag.require(castResult6 == null)
}

#test
{
    let values: [2] const any = [10_s32, 20_s32]
    let one: const any = values[0]
    Swag.require(values[0] is s32)
    var fromArray, fromLocal: s32
    if values[0] is s32 as number
    {
        fromArray = deref number
    }

    if one is s32 as number
    {
        fromLocal = deref number
    }

    Swag.require(fromArray == 10 and fromLocal == 10)

    let slice: [..] const any = values
    var fromSlice: s32
    if slice[1] is s32 as number
    {
        fromSlice = deref number
    }

    Swag.require(fromSlice == 20)

    var sum: s32
    for value in values
    {
        if value is s32 as number
        {
            sum += deref number
        }
    }

    Swag.require(sum == 30)
}

#test
{
    let matrix: [2, 2] const any = [[10_s32, 20_s32], [30_s32, 40_s32]]
    Swag.require(matrix[1, 0] is s32)
    var fromMatrix: s32
    if matrix[1, 0] is s32 as number
    {
        #assert(#typeof(number) == #type *const s32)
        fromMatrix = deref number
    }

    Swag.require(fromMatrix == 30)
}
