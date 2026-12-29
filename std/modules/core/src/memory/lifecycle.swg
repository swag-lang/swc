#global #[Swag.StrictSafety]
#global namespace Memory

using Swag

internal func concreteRuntimeType(type: typeinfo)->typeinfo
    where never locks
{
    var result = type
    while result.kind == TypeInfoKind.Alias
    {
        let typeAlias = assume cast(*const TypeInfoAlias, result)
        result = typeAlias.rawType
    }

    return result
}

// Assignments retain the destination's identity, including identities nested in
// ordinary fields and arrays. Lifecycle hooks surround this storage copy.
internal func copyValueStorage(dst: *void, src: *const void, type: typeinfo)
    where never locks
{
    if not (type.flags & .HasDynamicStorage)
    {
        #[Trusted("The caller gives two values of this type")]
        {
            copy(dst, src, type.sizeof)
        }

        return
    }

    let concreteType = concreteRuntimeType(type)
    let target       = cast([*] u8, dst)
    let source       = cast([*] const u8, src)
    if concreteType.kind == .Array
    {
        let info = assume cast(*const TypeInfoArray, concreteType)
        for i in info.count
        {
            let offset = i * info.pointedType.sizeof
            copyValueStorage(target + offset, source + offset, info.pointedType)
        }

        return
    }

    let info = assume cast(*const TypeInfoStruct, concreteType)
    for field in info.fields
    {
        copyValueStorage(target + field.offset, source + field.offset, unwrap field.pointedType())
    }
}

private func resetDynamicSlots(dst: *void, type: *const TypeInfoStruct, index: u64)
{
    if index == type.dynamicSlots.count
    {
        dropType(dst, type)
        defaultInit(dst, type)
        return
    }

    // Keep each descriptor in the call frame; resetting needs no allocation.
    let address = cast([*] u8, dst) + type.dynamicSlots![index].offset
    #[Trusted("The type has the address of a descriptor there: its bytes come back as they were")]
    {
        let slot     = cast(*u64, cast(*void, address))
        let identity = deref slot
        resetDynamicSlots(dst, type, index + 1)
        deref slot = identity
    }
}

internal func resetValueStorage(dst: *void, type: typeinfo)
{
    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == .Array and type.flags & TypeInfoFlags.HasDynamicStorage
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, dst)
        for _ in typeArray.count
        {
            resetValueStorage(scan, valueType)
            scan += valueType.sizeof
        }

        return
    }

    if concreteType.kind == .Struct
    {
        let info = assume cast(*const TypeInfoStruct, concreteType)
        if info.dynamicSlots.count
        {
            resetDynamicSlots(dst, info, 0)
            return
        }
    }

    dropType(dst, type)
    defaultInit(dst, type)
}

internal func canDefaultInit(type: typeinfo)->bool
    where never locks
{
    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == TypeInfoKind.Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        if not typeArray.count
        {
            return true
        }

        if type.flags & TypeInfoFlags.RequiresExplicitInit
        {
            return false
        }

        return canDefaultInit(typeArray.pointedType)
    }

    if type.flags & TypeInfoFlags.RequiresExplicitInit
    {
        return false
    }

    if concreteType.kind != TypeInfoKind.Struct
    {
        return true
    }

    let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
    if typeStruct.opInit
    {
        return true
    }

    if not (concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record))
    {
        return false
    }

    for field in typeStruct.fields
    {
        let pointedType = field.pointedType()
        if not pointedType or not canDefaultInit(pointedType)
        {
            return false
        }
    }

    return true
}

internal func defaultInit(dst: maybe *void, type: typeinfo)
{
    if not dst
    {
        return
    }

    let data = dst

    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == TypeInfoKind.Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, data)
        for _ in typeArray.count
        {
            defaultInit(scan, valueType)
            scan += valueType.sizeof
        }

        return
    }

    if concreteType.kind == TypeInfoKind.Struct
    {
        let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
        if typeStruct.opInit
        {
            #[Swag.Trusted("The function comes from the description of the type that the caller gives for this storage")]
            {
                typeStruct.opInit(data)
            }

            return
        }

        // Every struct gets a generated 'opInit' except one that requires explicit initialization,
        // which has no default value to write.
        if not (concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record))
        {
            Swag.assert(false, "the type requires explicit initialization and has no default value")
            return
        }

        for field in typeStruct.fields
        {
            let pointedType = field.pointedType()
            if not pointedType
            {
                return
            }

            defaultInit(cast([*] u8, data) + field.offset, pointedType)
        }

        return
    }

    #[Trusted("The caller gives the storage of a value of this type")]
    {
        clear(data, cast(u64, concreteType.sizeof))
    }

    // A closed enum holds only the values of its members: without one worth zero, its default value is the first one.
    if concreteType.kind == TypeInfoKind.Enum and
       not Reflection.hasAttribute(concreteType, EnumFlags) and
       not Reflection.hasAttribute(concreteType, Incomplete)
    {
        let values = (assume cast(*const TypeInfoEnum, concreteType)).values
        if values and values.count and values[0].value
        {
            #[Trusted("The caller gives the storage of a value of this type, and the value of a member has its size")]
            {
                if not Reflection.hasDeclaredValue(concreteType, data)
                {
                    copy(data, unwrap values[0].value, cast(u64, concreteType.sizeof))
                }
            }
        }
    }
}

// The step of a value's lifecycle a type can take part in.
private enum LifecycleHook
{
    Drop
    PostCopy
    PostMove
}

internal func dropType(dst: maybe *void, type: typeinfo)
{
    runHook!{LifecycleHook.Drop}(dst, type)
}

internal func postCopyType(dst: maybe *void, type: typeinfo)
{
    runHook!{LifecycleHook.PostCopy}(dst, type)
}

internal func postMoveType(dst: maybe *void, type: typeinfo)
{
    runHook!{LifecycleHook.PostMove}(dst, type)
}

// Runs one lifecycle hook on a value, and on the elements and fields that have no hook of their
// own to do it for them. Fields are dropped in the reverse of their order.
private func runHook!{Hook: LifecycleHook}(dst: maybe *void, type: typeinfo)
{
    const Flag = Hook == LifecycleHook.Drop ? TypeInfoFlags.HasDrop :
                 Hook == LifecycleHook.PostCopy ? TypeInfoFlags.HasPostCopy :
                 TypeInfoFlags.HasPostMove
    if not dst or not (type.flags & Flag)
    {
        return
    }

    let data         = cast([*] u8, dst)
    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == .Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        for i in typeArray.count
        {
            runHook!{Hook}(data + i * valueType.sizeof, valueType)
        }

        return
    }

    if concreteType.kind != .Struct
    {
        return
    }

    let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
    let hook       = Hook == LifecycleHook.Drop ? typeStruct.opDrop :
                     Hook == LifecycleHook.PostCopy ? typeStruct.opPostCopy :
                     typeStruct.opPostMove
    if hook
    {
        hook(data)
        return
    }

    if not (concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record))
    {
        return
    }

    let fieldCount = typeStruct.fields.count
    for i in fieldCount
    {
        let field       = ref typeStruct.fields![Hook == LifecycleHook.Drop ? fieldCount - 1 - i : i]
        let pointedType = field.pointedType()
        if not pointedType
        {
            return
        }

        runHook!{Hook}(data + field.offset, pointedType)
    }
}
