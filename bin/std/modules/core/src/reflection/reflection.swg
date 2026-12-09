#global public
#global namespace Reflection

using Swag

#[ConstExpr, Inline]
{
    // Returns whether `t` is a native type, such as an integer, a float, a `bool`, a `string`, or `any`.
    func isNative(t: maybe typeinfo) => t and t.kind == .Native

    // Returns whether `t` is a pointer type.
    func isPointer(t: maybe typeinfo) => t and t.kind == .Pointer

    // Returns whether `t` is an enum type.
    func isEnum(t: maybe typeinfo) => t and t.kind == .Enum

    // Returns whether `t` is a struct type.
    func isStruct(t: maybe typeinfo) => t and t.kind == .Struct

    // Returns whether `t` is a static array type.
    func isStaticArray(t: maybe typeinfo) => t and t.kind == .Array

    // Returns whether `t` is a slice type.
    func isSlice(t: maybe typeinfo) => t and t.kind == .Slice

    // Returns whether `t` is a type alias.
    func isTypeAlias(t: maybe typeinfo) => t and t.kind == .Alias

    // Returns whether `t` is an interface type.
    func isInterface(t: maybe typeinfo) => t and t.kind == .Interface

    // Returns whether `t` is a native integer type.
    func isInteger(t: maybe typeinfo) => t and t.flags & .Integer

    // Returns whether `t` is a native floating-point type.
    func isFloat(t: maybe typeinfo) => t and t.flags & .Float

    // Returns whether `t` is a generic type.
    func isGeneric(t: maybe typeinfo) => t and t.flags & .Generic

    // Returns whether `t` is a positional tuple type.
    func isTuple(t: maybe typeinfo) => t and t.flags & .Tuple

    // Returns whether `t` is an anonymous record type with named fields.
    func isRecord(t: maybe typeinfo) => t and t.flags & .Record

    // Returns whether `t` is a pointer to type information, such as `typeinfo`.
    func isType(t: maybe typeinfo) => t and t.flags & .PointerTypeInfo

    // Returns whether `t` is a reference type.
    func isPointerRef(t: maybe typeinfo) => t and t.flags & .PointerRef

    // Returns whether `t` is a block pointer that supports pointer arithmetic.
    func isPointerArithmetic(t: maybe typeinfo) => t and t.flags & .PointerArithmetic

    // Returns whether `t` is an enum marked with `#[Swag.EnumFlags]`.
    func isFlagsEnum(t: maybe typeinfo)->bool => Reflection.isEnum(t) and Reflection.hasAttribute(t, EnumFlags)

    // Returns whether `t` is a native type other than `any` and `string`.
    func isSimpleNative(t: maybe typeinfo)->bool
    {
        if not Reflection.isNative(t)
        {
            return false
        }

        let tt = assume cast(*const TypeInfoNative, t)
        return tt.nativeKind != .Any and tt.nativeKind != .String
    }

    // Returns whether `t` is the native `rune` type.
    func isRune(t: maybe typeinfo)->bool
    {
        if not Reflection.isNative(t)
        {
            return false
        }

        let tt = assume cast(*const TypeInfoNative, t)
        return tt.nativeKind == .Rune
    }

    // Returns whether `t` is the native `any` type.
    func isAny(t: maybe typeinfo)->bool
    {
        if not Reflection.isNative(t)
        {
            return false
        }

        let tt = assume cast(*const TypeInfoNative, t)
        return tt.nativeKind == .Any
    }

    // Returns whether `t` is the native `bool` type.
    func isBool(t: maybe typeinfo)->bool
    {
        if not Reflection.isNative(t)
        {
            return false
        }

        let tt = assume cast(*const TypeInfoNative, t)
        return tt.nativeKind == .Bool
    }

    // Returns whether `t` is the native `string` type.
    func isString(t: maybe typeinfo)->bool
    {
        if not Reflection.isNative(t)
        {
            return false
        }

        let tt = assume cast(*const TypeInfoNative, t)
        return tt.nativeKind == .String
    }
}

// Returns whether `type` can be initialized to its declared default value.
//
// Returns false when `type` is null. This is a query only; it does not modify a value.
func canDefaultInit(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    return Memory.canDefaultInit(type)
}

#[ConstExpr]
{
    // Resolves nested aliases and returns their underlying type.
    func resolveAliases(type: typeinfo)->typeinfo
    {
        var result = type
        while isTypeAlias(result)
        {
            let typeAlias = assume cast(*const TypeInfoAlias, result)
            result = typeAlias.rawType
        }

        return result
    }

    // Returns the largest size among the supplied types.
    func maximumSize(types: [..] const typeinfo)->u64
    {
        var result = 0_u64
        for type in types
        {
            result = Swag.max(result, cast(u64, type.sizeof))
        }

        return result
    }

    // Returns the union of the flags carried by the supplied types.
    func combinedFlags(types: [..] const typeinfo)->Swag.TypeInfoFlags
    {
        var result: Swag.TypeInfoFlags = .Zero
        for type in types
        {
            result |= type.flags
        }

        return result
    }

    // Copies the value of runtime type `type` at `source` over the value at `destination`.
    //
    // The previous destination value is dropped first, and the copy then runs its post-copy
    // hook. Nothing happens when a pointer or `type` is null, or when `destination` and
    // `source` are the same address. Panics when values of `type` cannot be copied.
    func assign(destination: maybe *void, source: maybe *const void, type: maybe typeinfo)
    {
        if not destination or not source or not type or destination == source
        {
            return
        }

        if not canCopy(type)
        {
            Swag.panic("Reflection.assign cannot copy this type", #curlocation)
        }

        Memory.dropType(destination, type)
        Memory.copyValueStorage(destination, source, type)
        Memory.postCopyType(destination, type)
    }

    // Resets the value of runtime type `type` at `destination` to its declared default value.
    //
    // Panics when `destination` or `type` is null, or when `type` has no default initialization.
    func reset(destination: maybe *void, type: maybe typeinfo)
    {
        if not destination or not type
        {
            Swag.panic("Reflection.reset cannot reset a null type", #curlocation)
        }

        if not Memory.canDefaultInit(type)
        {
            Swag.panic("Reflection.reset cannot default-initialize this type", #curlocation)
        }

        Memory.resetValueStorage(destination, type)
    }
}

private var g_HashCrcToType:  HashTable!{u32, typeinfo}
private var g_HashNameToType: HashTable!{string, typeinfo}
private var g_AmbiguousCrcs:  HashSet!{u32}
private var g_HashKeyToType:  HashTable!{string, maybe typeinfo}
private var g_HashLock:       Swag.RWLock

private func addCrcTypeIdentity(crc: u32, type: maybe typeinfo)
{
    if not crc or not type
    {
        return
    }

    let existing = g_HashCrcToType.tryFind(crc)
    if existing
    {
        // A type holding the crc only through its bare name gives it up to the type whose full
        // name it is.
        let other = existing.value
        if other.fullname != type.fullname and (other.fullname == null or Hash.Crc32.compute(other.fullname) != crc)
        {
            g_HashCrcToType.add(crc, type)
            return
        }

        // The same logical type registers again from another module; anything else is
        // two types colliding on one crc, which would resolve unpredictably.
        Swag.assert(other.fullname == type.fullname, "type crc collision")
        return
    }

    g_HashCrcToType.add(crc, type)
}

// Registers the crc of the bare name of `type`, such as `View` for `Gui.Lens.View`.
//
// A bare name is not unique: two namespaces can each declare a `View`, and one program can hold
// both. The first type keeps the identity until another type claims the same bare name; the crc
// then resolves to no type rather than to whichever registered first, and stays so. A crc that
// already names a type through its full name keeps it.
private func addBareNameCrcTypeIdentity(crc: u32, type: maybe typeinfo)
{
    if not crc or not type or g_AmbiguousCrcs.contains(crc)
    {
        return
    }

    let existing = g_HashCrcToType.tryFind(crc)
    if not existing
    {
        g_HashCrcToType.add(crc, type)
        return
    }

    let other = existing.value
    if other.fullname == type.fullname
    {
        return
    }

    if other.fullname != null and Hash.Crc32.compute(other.fullname) == crc
    {
        return
    }

    g_HashCrcToType.remove(crc)
    g_AmbiguousCrcs.add(crc)
}

private func registerTypeNoLock(type: maybe typeinfo)->bool
{
    func registerStableTypeKeyNoLock(type: typeinfo)
    {
        if type.kind != .Struct
        {
            return
        }

        let key = attributeValue(type, Serialization.TypeKey, "name")
        if key == null
        {
            return
        }

        let stableKey = assume cast (string, key)
        let existing  = g_HashKeyToType.tryFind(stableKey)
        if not existing
        {
            g_HashKeyToType.add(stableKey, type)
            return
        }

        // Reflection can expose the same logical type through distinct module-local
        // descriptors. Prefer the descriptor registered most recently so an interface's
        // runtime itable and the serialization registry agree by pointer identity.
        if existing.value and existing.value.fullname == type.fullname
        {
            g_HashKeyToType.add(stableKey, type)
            return
        }

        // Null is sticky: it records that two distinct logical types declared this key.
        g_HashKeyToType.add(stableKey, null)
    }

    if not type
    {
        return false
    }

    // Do this before the graph's visited check. A type can first be reached through an
    // imported descriptor without attributes, then explicitly registered through its
    // defining module where TypeKey is available.
    registerStableTypeKeyNoLock(type)

    if type.crc and g_HashCrcToType.contains(type.crc)
    {
        return false
    }

    if not type.crc
    {
        if type.fullname != null and type.fullname != "" and g_HashNameToType.contains(type.fullname)
        {
            return false
        }

        if (type.fullname == null or type.fullname == "") and
           type.name != null and
           type.name != "" and
           g_HashNameToType.contains(type.name)
        {
            return false
        }
    }

    if type.crc
    {
        g_HashCrcToType.add(type.crc, type)
    }

    if type.fullname != null and type.fullname != "" and not g_HashNameToType.contains(type.fullname)
    {
        g_HashNameToType.add(type.fullname, type)
    }
    else if (type.fullname == null or type.fullname == "") and
            type.name != null and
            type.name != "" and
            not g_HashNameToType.contains(type.name)
    {
        g_HashNameToType.add(type.name, type)
    }

    if type.fullname != null and type.fullname != ""
    {
        addCrcTypeIdentity(Hash.Crc32.compute(type.fullname), type)
    }

    if type.name != null and type.name != ""
    {
        addBareNameCrcTypeIdentity(Hash.Crc32.compute(type.name), type)
    }

    return true
}

private func registerTypeGraphNoLock(type: maybe typeinfo)
{
    if not registerTypeNoLock(type)
    {
        return
    }

    let nnType = unwrap type
    switch nnType.kind
    {
    case .Alias:
        let typeAlias = assume cast(*const TypeInfoAlias, nnType)
        registerTypeGraphNoLock(typeAlias.rawType)

    case .Array:
        let typeArray = assume cast(*const TypeInfoArray, nnType)
        registerTypeGraphNoLock(typeArray.pointedType)

    case .Enum:
        let typeEnum = assume cast(*const TypeInfoEnum, nnType)
        registerTypeGraphNoLock(typeEnum.rawType)

    case .Pointer:
        let typePointer = assume cast(*const TypeInfoPointer, nnType)
        registerTypeGraphNoLock(typePointer.pointedType)

    case .Slice:
        let typeSlice = assume cast(*const TypeInfoSlice, nnType)
        registerTypeGraphNoLock(typeSlice.pointedType)

    case .Struct:
        let typeStruct = assume cast(*const TypeInfoStruct, nnType)
        for ref field in typeStruct.fields
        {
            registerTypeGraphNoLock(field.pointedType())
        }

        for ref generic in typeStruct.generics
        {
            registerTypeGraphNoLock(generic.pointedType)
        }

    default:
        break
    }
}

// Registers `type` and every type reachable from its reflected graph.
//
// Registered types can then be found by [[Core.Reflection.typeFromCrc]] and [[Core.Reflection.typeFromName]].
// Types exported by loaded modules are registered automatically at startup.
func registerType(type: typeinfo)
{
    Sync.scopedLock(ref g_HashLock)
    registerTypeGraphNoLock(type)
}

// #premain can run more than once when several modules using Core are compiled or run at
// the same time, so registration takes the lock.
#premain
{
    Sync.scopedLock(ref g_HashLock)

    registerTypeGraphNoLock(#typeof(bool))
    registerTypeGraphNoLock(#typeof(u8))
    registerTypeGraphNoLock(#typeof(u16))
    registerTypeGraphNoLock(#typeof(u32))
    registerTypeGraphNoLock(#typeof(u64))
    registerTypeGraphNoLock(#typeof(s8))
    registerTypeGraphNoLock(#typeof(s16))
    registerTypeGraphNoLock(#typeof(s32))
    registerTypeGraphNoLock(#typeof(s64))
    registerTypeGraphNoLock(#typeof(f32))
    registerTypeGraphNoLock(#typeof(f64))
    registerTypeGraphNoLock(#typeof(rune))

    for m in Swag.processInfo().modules
    {
        for t in m.types
        {
            registerTypeGraphNoLock(t)
        }
    }
}

// Returns the registered type whose CRC is `crc`, or null when none is registered.
func typeFromCrc(crc: u32)->maybe typeinfo
{
    Sync.sharedLock(ref g_HashLock)
    return g_HashCrcToType.tryFind(crc)?.value
}

// Returns the registered type named `name`, or null when none is registered.
//
// `name` is the type's full name; a type without a full name is registered under its bare name.
func typeFromName(name: string)->maybe typeinfo
{
    Sync.sharedLock(ref g_HashLock)
    return g_HashNameToType.tryFind(name)?.value
}

// Returns the registered struct associated with a stable serialization key.
//
// Returns null when the key is unknown or declared by more than one struct.
internal func typeFromKey(key: string)->maybe typeinfo
{
    Sync.sharedLock(ref g_HashLock)
    return g_HashKeyToType.tryFind(key)?.value
}
