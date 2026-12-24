#global private

func typedNullString()->bool
{
    let value = cast(maybe string, null)
    return value == null and value.count == 0
}

func typedNullSlice()->bool
{
    let value = cast(maybe [..] s32, null)
    return value == null and value.count == 0
}

func typedNullAny()->bool
{
    let value = cast(maybe any, null)
    return value == null
}

func typedNullCString()->bool
{
    let value = cast(maybe cstring, null)
    return value == null and value.count == 0
}

func typedNullConstBytes()->bool
{
    let value = cast(maybe [..] const u8, null)
    return value == null and value.count == 0
}

func typedNullPointerOrelse()->bool
{
    let value         = cast(maybe *s32, null)
    var fallback: s32 = 19
    let resolved      = value orelse ref fallback
    return value == null and resolved == ref fallback and deref resolved == 19
}

func typedNullConditional(flag: bool)->bool
{
    let left          = cast(maybe string, null)
    let right: string = "ok"
    let resolved      = flag ? left : right
    if flag
    {
        return resolved == null
    }
    return resolved == "ok"
}

func typedNullSliceConditional(flag: bool)->bool
{
    let left = cast(maybe [..] const s32, null)
    const storage: [2] s32 = [7, 8]
    let right: [..] const s32 = storage
    let resolved = flag ? left : right
    if flag
    {
        return resolved == null and resolved.count == 0
    }
    let vals = unwrap resolved
    return vals.count == 2 and vals[0] == 7 and vals[1] == 8
}

func typedNullDataOf()->bool
{
    let str = cast(maybe string, null)
    let slc = cast(maybe [..] s32, null)
    return str.buffer == null and slc.buffer == null
}

#test
{
    Swag.require(typedNullString())
    Swag.require(typedNullSlice())
    Swag.require(typedNullAny())
    Swag.require(typedNullCString())
    Swag.require(typedNullConstBytes())
    Swag.require(typedNullPointerOrelse())
    Swag.require(typedNullConditional(true))
    Swag.require(typedNullConditional(false))
    Swag.require(typedNullSliceConditional(true))
    Swag.require(typedNullSliceConditional(false))
    Swag.require(typedNullDataOf())
}
