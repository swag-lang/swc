#global namespace Memory

using Swag

internal func concreteRuntimeType(type: typeinfo)->typeinfo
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
{
    if not (type.flags & .HasDynamicStorage)
    {
        copy(dst, src, type.sizeof)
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
    let address  = cast([*] u8, dst) + type.dynamicSlots![index].offset
    let slot     = cast(**const DynamicStructInfo, cast(*void, address))
    let identity = deref slot
    resetDynamicSlots(dst, type, index + 1)
    deref slot = identity
}

internal func resetValueStorage(dst: *void, type: typeinfo)
{
    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == .Array and type.flags & TypeInfoFlags.HasDynamicStorage
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, dst)
        for typeArray.count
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
        if not pointedType
        {
            return false
        }

        if not canDefaultInit(pointedType)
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
        for typeArray.count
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
            typeStruct.opInit(data)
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

    clear(data, cast(u64, concreteType.sizeof))
}

internal func dropType(dst: maybe *void, type: typeinfo)
{
    if not dst
    {
        return
    }

    let data = dst

    if not (type.flags & TypeInfoFlags.HasDrop)
    {
        return
    }

    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == TypeInfoKind.Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, data)
        for typeArray.count
        {
            dropType(scan, valueType)
            scan += valueType.sizeof
        }

        return
    }

    if concreteType.kind == TypeInfoKind.Struct
    {
        let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
        if typeStruct.opDrop
        {
            typeStruct.opDrop(data)
            return
        }

        if concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record)
        {
            for field in typeStruct.fields!.reversed()
            {
                let pointedType = field.pointedType()
                if not pointedType
                {
                    return
                }

                dropType(cast([*] u8, data) + field.offset, pointedType)
            }
        }
    }
}

internal func postCopyType(dst: maybe *void, type: typeinfo)
{
    if not dst
    {
        return
    }

    let data = dst

    if not (type.flags & TypeInfoFlags.HasPostCopy)
    {
        return
    }

    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == TypeInfoKind.Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, data)
        for typeArray.count
        {
            postCopyType(scan, valueType)
            scan += valueType.sizeof
        }

        return
    }

    if concreteType.kind == TypeInfoKind.Struct
    {
        let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
        if typeStruct.opPostCopy
        {
            typeStruct.opPostCopy(data)
            return
        }

        if concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record)
        {
            for field in typeStruct.fields
            {
                let pointedType = field.pointedType()
                if not pointedType
                {
                    return
                }

                postCopyType(cast([*] u8, data) + field.offset, pointedType)
            }
        }
    }
}

internal func postMoveType(dst: maybe *void, type: typeinfo)
{
    if not dst
    {
        return
    }

    let data = dst

    if not (type.flags & TypeInfoFlags.HasPostMove)
    {
        return
    }

    let concreteType = concreteRuntimeType(type)
    if concreteType.kind == TypeInfoKind.Array
    {
        let typeArray = assume cast(*const TypeInfoArray, concreteType)
        let valueType = typeArray.pointedType
        var scan      = cast([*] u8, data)
        for typeArray.count
        {
            postMoveType(scan, valueType)
            scan += valueType.sizeof
        }

        return
    }

    if concreteType.kind == TypeInfoKind.Struct
    {
        let typeStruct = assume cast(*const TypeInfoStruct, concreteType)
        if typeStruct.opPostMove
        {
            typeStruct.opPostMove(data)
            return
        }

        if concreteType.flags & (TypeInfoFlags.Tuple | TypeInfoFlags.Record)
        {
            for field in typeStruct.fields
            {
                let pointedType = field.pointedType()
                if not pointedType
                {
                    return
                }

                postMoveType(cast([*] u8, data) + field.offset, pointedType)
            }
        }
    }
}
