#global private

#[Swag.DynCast]
struct EmptyDynamicStorage {}

struct EmptyDynamicChild
{
    using base: EmptyDynamicStorage
    value:      s32 = 23
}

func copyEmptyDynamicStorage(value: EmptyDynamicStorage)->EmptyDynamicStorage => value

#test
{
    var owner: EmptyDynamicChild
    var base = copyEmptyDynamicStorage(owner.base)
    Swag.require(not (ref base is EmptyDynamicChild))
    let embedded = ref owner.base
    Swag.require((catch cast(maybe *EmptyDynamicChild, embedded) orelse null) == ref owner)
}

#[Swag.DynCast, Swag.Pack(1)]
struct PackedDynamicStorage
{
    value: u8 = 7
}

#test
{
    var value: PackedDynamicStorage
    Swag.require(#sizeof(PackedDynamicStorage) == 9)
    Swag.require(#alignof(PackedDynamicStorage) == 1)
    Swag.require(cast(maybe *PackedDynamicStorage, ref value) == ref value)
}

#[Swag.DynCast]
struct StorageBase
{
    value: s32 = 12
}

struct StorageChild
{
    prefix:     u64 = 31
    using base: StorageBase
    extra:      s32 = 45
}

struct StorageContainer
{
    child: StorageChild
}

func checkStorage(value: *void, type: typeinfo)
{
    let info  = cast(*const Swag.TypeInfoStruct, cast(*const void, type))
    let slots = unwrap info.dynamicSlots
    Swag.assert(slots.count == 1)
    let slot   = cast([*] u8, value) + slots[0].offset
    let stored = deref cast(*u64, cast(*void, slot))
    Swag.assert(stored == cast(u64, ref slots[0]))
}

#test
{
    #assert(#sizeof(StorageBase) == 16)
    #assert(#sizeof(StorageChild) == 32)
    var base:      StorageBase
    var child:     StorageChild
    var container: StorageContainer
    checkStorage(ref base, StorageBase)
    checkStorage(ref child, StorageChild)
    checkStorage(ref container.child, StorageChild)
    Swag.require(child.prefix == 31)
    Swag.require(child.value == 12)
    Swag.require(child.extra == 45)
}

// Inlined, the type argument is a constant and its slot table folds to a constant
// slice: that slice must still view the reflected table, not a copy of it.
#[Swag.Inline]
func checkStorageInline(value: *void, type: typeinfo)
{
    let info  = cast(*const Swag.TypeInfoStruct, cast(*const void, type))
    var slots = unwrap info.dynamicSlots
    let slot  = cast([*] u8, value) + slots[0].offset
    Swag.assert(deref cast(*u64, cast(*void, slot)) == cast(u64, ref slots[0]))
}

#test
{
    var child: StorageChild
    checkStorageInline(ref child, StorageChild)
}

#test
{
    var values: [3] StorageChild
    for ref value in values
    {
        checkStorage(value, StorageChild)
    }
}
