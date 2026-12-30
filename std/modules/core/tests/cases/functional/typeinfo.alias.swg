#global #[Swag.StrictSafety]
#global private

using Swag

tls var CoreAliasLifecycleDropCount:     s32
tls var CoreAliasLifecyclePostCopyCount: s32
tls var CoreAliasLifecyclePostMoveCount: s32

struct CoreAliasLifecycleProbe
{
    value: s32
}

impl CoreAliasLifecycleProbe
{
    mtd opDrop()
    {
        CoreAliasLifecycleDropCount += 1
    }

    mtd opPostCopy()
    {
        CoreAliasLifecyclePostCopyCount += 1
    }

    mtd opPostMove()
    {
        CoreAliasLifecyclePostMoveCount += 1
    }
}

#[Swag.Strict]
alias CoreAliasLifecycleStrict = CoreAliasLifecycleProbe

func resetCoreAliasLifecycleCounters()
{
    CoreAliasLifecycleDropCount     = 0
    CoreAliasLifecyclePostCopyCount = 0
    CoreAliasLifecyclePostMoveCount = 0
}

func hasCoreAliasLifecycleFlags(type: typeinfo)->bool
{
    return (type.flags & TypeInfoFlags.HasDrop) and
           (type.flags & TypeInfoFlags.HasPostCopy) and
           (type.flags & TypeInfoFlags.HasPostMove)
}

#[Swag.Trusted("The function works on storage that it allocates with the size of the described type, and frees before it returns")]
func testCoreAliasLifecycleRuntimeFlags()->bool
{
    let aliasType = #typeof(CoreAliasLifecycleStrict)
    let arrayType = #typeof(#type [2] CoreAliasLifecycleStrict)
    if aliasType.kind != TypeInfoKind.Alias or arrayType.kind != TypeInfoKind.Array
    {
        return false
    }

    if not Reflection.isTypeAlias(aliasType)
    {
        return false
    }

    if not hasCoreAliasLifecycleFlags(aliasType) or not hasCoreAliasLifecycleFlags(arrayType)
    {
        return false
    }

    let directRaw = Memory.alloc(#sizeof(CoreAliasLifecycleProbe))
    defer Memory.free(directRaw, #sizeof(CoreAliasLifecycleProbe))
    let direct = cast(*CoreAliasLifecycleProbe, directRaw)
    direct.value = 7

    resetCoreAliasLifecycleCounters()
    Memory.postCopyType(directRaw, aliasType)
    Memory.postMoveType(directRaw, aliasType)
    Memory.dropType(directRaw, aliasType)
    if CoreAliasLifecyclePostCopyCount != 1 or
       CoreAliasLifecyclePostMoveCount != 1 or
       CoreAliasLifecycleDropCount != 1
    {
        return false
    }

    let arrayRaw = Memory.alloc(#sizeof(#type [2] CoreAliasLifecycleProbe))
    defer Memory.free(arrayRaw, #sizeof(#type [2] CoreAliasLifecycleProbe))
    let values = cast([*] CoreAliasLifecycleProbe, arrayRaw)
    values[0].value = 11
    values[1].value = 22

    resetCoreAliasLifecycleCounters()
    Memory.postCopyType(arrayRaw, arrayType)
    Memory.postMoveType(arrayRaw, arrayType)
    Memory.dropType(arrayRaw, arrayType)
    if CoreAliasLifecyclePostCopyCount != 2 or
       CoreAliasLifecyclePostMoveCount != 2 or
       CoreAliasLifecycleDropCount != 2
    {
        return false
    }

    let nestedArrayType = #typeof(#type [3][2] CoreAliasLifecycleStrict)
    if nestedArrayType.kind != TypeInfoKind.Array or not hasCoreAliasLifecycleFlags(nestedArrayType)
    {
        return false
    }

    let nestedArrayRaw = Memory.alloc(#sizeof(#type [3][2] CoreAliasLifecycleProbe))
    defer Memory.free(nestedArrayRaw, #sizeof(#type [3][2] CoreAliasLifecycleProbe))

    resetCoreAliasLifecycleCounters()
    Memory.postCopyType(nestedArrayRaw, nestedArrayType)
    Memory.postMoveType(nestedArrayRaw, nestedArrayType)
    Memory.dropType(nestedArrayRaw, nestedArrayType)
    return CoreAliasLifecyclePostCopyCount == 6 and
           CoreAliasLifecyclePostMoveCount == 6 and
           CoreAliasLifecycleDropCount == 6
}

#test
{
    Swag.require(testCoreAliasLifecycleRuntimeFlags())
}
