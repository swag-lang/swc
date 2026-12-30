#global #[Swag.StrictSafety]
#global private

struct CoreNonNullDynamicItem
{
    value: s32
}

union CoreNonNullZeroUnion
{
    bits: u64

    // The pointer view of the same bits: it starts null so the union keeps a valid zero
    // default, which is exactly what the reflection guards below are written against.
    #[Swag.View]
    late pointer: *CoreNonNullDynamicItem
}

#[Swag.Strict]
alias CoreNonNullZeroUnionAlias = CoreNonNullZeroUnion

struct CoreNonNullRuntimeDefault
{
    value: string = "fallback"
}

alias CoreNonNullRuntimeDefaultPair  = [2] CoreNonNullRuntimeDefault

#[Swag.Strict]
alias CoreNonNullRuntimeDefaultAlias = CoreNonNullRuntimeDefault

// Each guard panics before it touches its target, so the target is checked after the catch.
#[Swag.Trusted("Each address that the function gives with a type description shows a value of that type, which the function owns")]
func testCoreNonNullDynamicInitialization()->bool
{
    var item         = CoreNonNullDynamicItem{value: 71}
    let requiredType = #typeof(*CoreNonNullDynamicItem)
    if Reflection.canDefaultInit(null) or Reflection.canDefaultInit(requiredType)
    {
        return false
    }

    let rejectedNew = Swag.catchPanic(func|requiredType|() { discard Memory.new(requiredType) }).raised

    var resetSentinel: *CoreNonNullDynamicItem = ref item
    let rejectedReset  = Swag.catchPanic(func|ref resetSentinel, requiredType|() { Reflection.reset(ref resetSentinel, requiredType) }).raised
    let preservedReset = rejectedReset and resetSentinel == ref item

    var rejectedArray: Array!{*CoreNonNullDynamicItem}
    let rejectedAppend = Swag.catchPanic(func|ref rejectedArray, requiredType|() { discard Reflection.appendDynamicArrayElement(ref rejectedArray, requiredType) }).raised
    let preservedArray = rejectedAppend and
                         rejectedArray.buffer == null and
                         not rejectedArray.count and
                         not rejectedArray.capacity

    let zeroType       = #typeof(CoreNonNullZeroUnion)
    let zeroStructType = assume cast(*const Swag.TypeInfoStruct, zeroType)
    if zeroStructType.opInit != null or zeroType.flags & Swag.TypeInfoFlags.RequiresExplicitInit
    {
        return false
    }

    let zeroAliasType = #typeof(CoreNonNullZeroUnionAlias)
    let zeroArrayType = #typeof(#type [2] CoreNonNullZeroUnion)
    let zeroTupleType = #typeof({value: CoreNonNullZeroUnion{bits: 0}})
    if Reflection.canDefaultInit(zeroType) or
       Reflection.canDefaultInit(zeroAliasType) or
       Reflection.canDefaultInit(zeroArrayType) or
       Reflection.canDefaultInit(zeroTupleType)
    {
        return false
    }

    let rejectedZeroNew = Swag.catchPanic(func|zeroType|() { discard Memory.new(zeroType) }).raised

    var resetZero          = CoreNonNullZeroUnion{bits: 0xFFFF}
    let rejectedZeroReset  = Swag.catchPanic(func|ref resetZero, zeroType|() { Reflection.reset(ref resetZero, zeroType) }).raised
    let preservedZeroReset = rejectedZeroReset and resetZero.bits == 0xFFFF

    var zeroArray: Array!{CoreNonNullZeroUnion}
    let rejectedZeroAppend = Swag.catchPanic(func|ref zeroArray, zeroType|() { discard Reflection.appendDynamicArrayElement(ref zeroArray, zeroType) }).raised and
                             zeroArray.buffer == null and
                             not zeroArray.count and
                             not zeroArray.capacity

    let defaultArrayType = #typeof(#type [2] CoreNonNullRuntimeDefault)
    let defaultAliasType = #typeof(CoreNonNullRuntimeDefaultAlias)
    if defaultArrayType.kind != Swag.TypeInfoKind.Array or defaultAliasType.kind != Swag.TypeInfoKind.Alias
    {
        return false
    }

    if defaultArrayType.flags & Swag.TypeInfoFlags.RequiresExplicitInit or defaultAliasType.flags & Swag.TypeInfoFlags.RequiresExplicitInit
    {
        return false
    }

    if not Reflection.canDefaultInit(defaultArrayType) or
       not Reflection.canDefaultInit(defaultAliasType) or
       not Reflection.canDefaultInit(#typeof(s32))
    {
        return false
    }

    let allocatedDefaults      = Memory.new(defaultArrayType)
    let allocatedDefaultValues = cast(maybe *[2] CoreNonNullRuntimeDefault, allocatedDefaults)
    let initializedNewArray    = allocatedDefaultValues != null and
                                 (deref allocatedDefaultValues)[0].value == "fallback" and
                                 (deref allocatedDefaultValues)[1].value == "fallback"
    Memory.free(cast(maybe [*] void, allocatedDefaults), cast(u64, defaultArrayType.sizeof))

    let allocatedAlias      = Memory.new(defaultAliasType)
    let allocatedAliasValue = cast(maybe *CoreNonNullRuntimeDefault, allocatedAlias)
    let initializedNewAlias = allocatedAliasValue != null and allocatedAliasValue.value == "fallback"
    Memory.free(cast(maybe [*] void, allocatedAlias), cast(u64, defaultAliasType.sizeof))

    let nestedAliasArrayType = #typeof(#type [3] CoreNonNullRuntimeDefaultPair)
    if not Reflection.canDefaultInit(nestedAliasArrayType)
    {
        return false
    }

    let allocatedNestedAliasArray   = Memory.new(nestedAliasArrayType)
    let nestedAliasValues           = cast(maybe [*] CoreNonNullRuntimeDefault, allocatedNestedAliasArray)
    let initializedNestedAliasArray = nestedAliasValues != null and
                                      nestedAliasValues[0].value == "fallback" and
                                      nestedAliasValues[5].value == "fallback"
    Memory.free(cast(maybe [*] void, allocatedNestedAliasArray), cast(u64, nestedAliasArrayType.sizeof))

    let nestedArrayType = #typeof(#type [3][2] CoreNonNullRuntimeDefault)
    if not Reflection.canDefaultInit(nestedArrayType)
    {
        return false
    }

    let allocatedNestedArray   = Memory.new(nestedArrayType)
    let nestedValues           = cast(maybe [*] CoreNonNullRuntimeDefault, allocatedNestedArray)
    let initializedNestedArray = nestedValues != null and
                                 nestedValues[0].value == "fallback" and
                                 nestedValues[5].value == "fallback"
    Memory.free(cast(maybe [*] void, allocatedNestedArray), cast(u64, nestedArrayType.sizeof))

    var resetDefaults: [2] CoreNonNullRuntimeDefault
    resetDefaults[0].value = "changed-0"
    resetDefaults[1].value = "changed-1"
    Reflection.reset(ref resetDefaults, defaultArrayType)
    let initializedResetArray = resetDefaults[0].value == "fallback" and resetDefaults[1].value == "fallback"

    var resetAlias = CoreNonNullRuntimeDefault{value: "changed"}
    Reflection.reset(ref resetAlias, defaultAliasType)
    let initializedResetAlias = resetAlias.value == "fallback"

    var appendedDefaults: Array!{CoreNonNullRuntimeDefaultPair}
    let appendedDefaultsPtr    = Reflection.appendDynamicArrayElement(ref appendedDefaults, defaultArrayType)
    let appendedDefaultValues  = cast(maybe *[2] CoreNonNullRuntimeDefault, appendedDefaultsPtr)
    let initializedAppendArray = appendedDefaultValues != null and
                                 (deref appendedDefaultValues)[0].value == "fallback" and
                                 (deref appendedDefaultValues)[1].value == "fallback"

    var appendedAliases: Array!{CoreNonNullRuntimeDefaultAlias}
    let appendedAliasPtr       = Reflection.appendDynamicArrayElement(ref appendedAliases, defaultAliasType)
    let appendedAliasValue     = cast(maybe *CoreNonNullRuntimeDefault, appendedAliasPtr)
    let initializedAppendAlias = appendedAliasValue != null and appendedAliasValue.value == "fallback"

    Swag.require(rejectedNew)
    Swag.require(preservedReset)
    Swag.require(preservedArray)
    Swag.require(rejectedZeroNew)
    Swag.require(preservedZeroReset)
    Swag.require(rejectedZeroAppend)
    Swag.require(initializedNewArray)
    Swag.require(initializedNewAlias)
    Swag.require(initializedNestedAliasArray)
    Swag.require(initializedNestedArray)
    Swag.require(initializedResetArray)
    Swag.require(initializedResetAlias)
    Swag.require(initializedAppendArray)
    Swag.require(initializedAppendAlias)
    return true
}

#test
{
    Swag.require(testCoreNonNullDynamicInitialization())
}
