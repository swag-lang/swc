#global #[Swag.StrictSafety]
#global private

using Swag

tls var CoreTupleLifecycleDropOrder:     s32
tls var CoreTupleLifecyclePostCopyOrder: s32
tls var CoreTupleLifecyclePostMoveOrder: s32

struct CoreTupleLifecycleProbe
{
    id:    s32    = 7
    value: string = "tuple-default"
}

impl CoreTupleLifecycleProbe
{
    mtd opDrop()
    {
        CoreTupleLifecycleDropOrder = CoreTupleLifecycleDropOrder * 10 + .id
    }

    mtd opPostCopy()
    {
        CoreTupleLifecyclePostCopyOrder = CoreTupleLifecyclePostCopyOrder * 10 + .id
    }

    mtd opPostMove()
    {
        CoreTupleLifecyclePostMoveOrder = CoreTupleLifecyclePostMoveOrder * 10 + .id
    }
}

#[Swag.Strict]
alias CoreTupleLifecycleStrict = #decltype({first: CoreTupleLifecycleProbe{}, second: CoreTupleLifecycleProbe{}})

#[Swag.Trusted("The caller gives the storage of a value of this type, whose description gives the offset of each field")]
func coreTupleLifecycleProbeAt(base: [*] u8, type: *const TypeInfoStruct, index: u64)->*CoreTupleLifecycleProbe
{
    let fields = unwrap type.fields
    return cast(*CoreTupleLifecycleProbe, (base + fields[index].offset))
}

#[Swag.Trusted("The function works on storage that it allocates with the size of the described type, and frees before it returns")]
func testCoreTupleRuntimeLifecycle(tupleType: typeinfo, flag: TypeInfoFlags)->bool
{
    if tupleType.kind != TypeInfoKind.Struct or not (tupleType.flags & flag)
    {
        return false
    }

    let tupleStruct = assume cast(*const TypeInfoStruct, tupleType)
    if tupleStruct.opInit or tupleStruct.opDrop or tupleStruct.opPostCopy or tupleStruct.opPostMove
    {
        return false
    }

    let source = Memory.new(tupleType)
    let target = Memory.new(tupleType)
    defer Memory.free(cast(maybe [*] void, source), cast(u64, tupleType.sizeof))
    defer Memory.free(cast(maybe [*] void, target), cast(u64, tupleType.sizeof))

    let sourceFirst  = coreTupleLifecycleProbeAt(cast([*] u8, (source)), tupleStruct, 0)
    let sourceSecond = coreTupleLifecycleProbeAt(cast([*] u8, (source)), tupleStruct, 1)
    let targetFirst  = coreTupleLifecycleProbeAt(cast([*] u8, (target)), tupleStruct, 0)
    let targetSecond = coreTupleLifecycleProbeAt(cast([*] u8, (target)), tupleStruct, 1)
    if sourceFirst.id != 7 or
       sourceSecond.id != 7 or
       sourceFirst.value != "tuple-default" or
       sourceSecond.value != "tuple-default"
    {
        return false
    }

    sourceFirst.id  = 1
    sourceSecond.id = 2
    CoreTupleLifecyclePostCopyOrder = 0
    Reflection.assign(target, source, tupleType)
    if CoreTupleLifecyclePostCopyOrder != 12 or targetFirst.id != 1 or targetSecond.id != 2
    {
        return false
    }

    CoreTupleLifecyclePostMoveOrder = 0
    Memory.postMoveType(target, tupleType)
    if CoreTupleLifecyclePostMoveOrder != 12
    {
        return false
    }

    CoreTupleLifecycleDropOrder = 0
    Reflection.reset(target, tupleType)
    if CoreTupleLifecycleDropOrder != 21 or
       targetFirst.id != 7 or
       targetSecond.id != 7 or
       targetFirst.value != "tuple-default" or
       targetSecond.value != "tuple-default"
    {
        return false
    }

    CoreTupleLifecycleDropOrder = 0
    Memory.dropType(source, tupleType)
    if CoreTupleLifecycleDropOrder != 21
    {
        return false
    }

    CoreTupleLifecycleDropOrder = 0
    Memory.dropType(target, tupleType)
    return CoreTupleLifecycleDropOrder == 77
}

#[Swag.Trusted("The function works on storage that it allocates with the size of the described type, and frees before it returns")]
func testCoreTupleArrayRuntimeLifecycle()->bool
{
    let arrayType = #typeof([
        {first: CoreTupleLifecycleProbe{}, second: CoreTupleLifecycleProbe{}},
        {first: CoreTupleLifecycleProbe{}, second: CoreTupleLifecycleProbe{}}])
    if arrayType.kind != TypeInfoKind.Array
    {
        return false
    }

    let arrayStruct = assume cast(*const TypeInfoArray, arrayType)
    if not (arrayStruct.pointedType.flags & TypeInfoFlags.Record)
    {
        return false
    }

    let tupleStruct = assume cast(*const TypeInfoStruct, arrayStruct.pointedType)
    let values      = Memory.new(arrayType)
    defer Memory.free(cast(maybe [*] void, values), cast(u64, arrayType.sizeof))

    let tuple0  = cast([*] u8, (values))
    let tuple1  = tuple0 + arrayStruct.pointedType.sizeof
    let first0  = coreTupleLifecycleProbeAt(tuple0, tupleStruct, 0)
    let second0 = coreTupleLifecycleProbeAt(tuple0, tupleStruct, 1)
    let first1  = coreTupleLifecycleProbeAt(tuple1, tupleStruct, 0)
    let second1 = coreTupleLifecycleProbeAt(tuple1, tupleStruct, 1)
    if first0.value != "tuple-default" or
       second0.value != "tuple-default" or
       first1.value != "tuple-default" or
       second1.value != "tuple-default"
    {
        return false
    }

    first0.id  = 1
    second0.id = 2
    first1.id  = 3
    second1.id = 4

    CoreTupleLifecyclePostCopyOrder = 0
    Memory.postCopyType(values, arrayType)
    if CoreTupleLifecyclePostCopyOrder != 1234
    {
        return false
    }

    CoreTupleLifecyclePostMoveOrder = 0
    Memory.postMoveType(values, arrayType)
    if CoreTupleLifecyclePostMoveOrder != 1234
    {
        return false
    }

    CoreTupleLifecycleDropOrder = 0
    Memory.dropType(values, arrayType)
    return CoreTupleLifecycleDropOrder == 2143
}

#[Swag.Trusted("The function works on storage that it allocates with the size of the described type, and frees before it returns")]
func testCoreTupleAliasRuntimeLifecycle()->bool
{
    let aliasType = #typeof(CoreTupleLifecycleStrict)
    if aliasType.kind != TypeInfoKind.Alias or
       not (aliasType.flags & TypeInfoFlags.HasDrop) or
       not (aliasType.flags & TypeInfoFlags.HasPostCopy) or
       not (aliasType.flags & TypeInfoFlags.HasPostMove)
    {
        return false
    }

    let rawType = assume cast(*const TypeInfoAlias, aliasType).rawType
    if not (rawType.flags & TypeInfoFlags.Record)
    {
        return false
    }

    let tupleStruct = assume cast(*const TypeInfoStruct, rawType)
    let value       = Memory.new(aliasType)
    defer Memory.free(cast(maybe [*] void, value), cast(u64, aliasType.sizeof))

    let first  = coreTupleLifecycleProbeAt(cast([*] u8, (value)), tupleStruct, 0)
    let second = coreTupleLifecycleProbeAt(cast([*] u8, (value)), tupleStruct, 1)
    if first.id != 7 or
       second.id != 7 or
       first.value != "tuple-default" or
       second.value != "tuple-default"
    {
        return false
    }

    first.id  = 1
    second.id = 2
    CoreTupleLifecyclePostCopyOrder = 0
    Memory.postCopyType(value, aliasType)
    if CoreTupleLifecyclePostCopyOrder != 12
    {
        return false
    }

    CoreTupleLifecyclePostMoveOrder = 0
    Memory.postMoveType(value, aliasType)
    if CoreTupleLifecyclePostMoveOrder != 12
    {
        return false
    }

    CoreTupleLifecycleDropOrder = 0
    Memory.dropType(value, aliasType)
    return CoreTupleLifecycleDropOrder == 21
}

#test
{
    let recordType = #typeof({first: CoreTupleLifecycleProbe{}, second: CoreTupleLifecycleProbe{}})
    let tupleType  = #typeof((CoreTupleLifecycleProbe{}, CoreTupleLifecycleProbe{}))
    Swag.require(Reflection.isRecord(recordType) and not Reflection.isTuple(recordType))
    Swag.require(Reflection.isTuple(tupleType) and not Reflection.isRecord(tupleType))
    Swag.require(testCoreTupleRuntimeLifecycle(recordType, .Record))
    Swag.require(testCoreTupleRuntimeLifecycle(tupleType, .Tuple))
    Swag.require(testCoreTupleArrayRuntimeLifecycle())
    Swag.require(testCoreTupleAliasRuntimeLifecycle())
}
