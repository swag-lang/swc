using Swag

// Special attribute that cannot be defined in the boostrap, because
// we need typeinfo to be defined
namespace Swag
{
    #[AttrUsage(AttributeUsage.All)]
    attr Using(what: typeinfo...)
}

////////////////////////////////////////////////////////////

func __concreteAlias(type1: typeinfo)->typeinfo
{
    if type1.kind != TypeInfoKind.Alias or type1.flags & TypeInfoFlags.Strict
    {
        return type1
    }

    let typeAlias = cast(*const TypeInfoAlias, cast(*const void, type1))
    return __concreteAlias(typeAlias.rawType)
}

func __typeCompatible(toType, fromType: maybe typeinfo)->bool => __runtimeTypeCast(toType, fromType) != null

func __borrowAnyValue(toType, fromType: maybe typeinfo, ptr: maybe *void)->maybe *void
{
    if toType == null or fromType == null or ptr == null
    {
        return null
    }

    if fromType.flags & .ReadOnlyStorage and not __isCompilerType(fromType)
    {
        return null
    }

    let target         = toType
    let targetConst    = (target.flags & .Const) != 0
    let sourceReadOnly = (fromType.flags & .Const) != 0 or (fromType.flags & .ReadOnlyStorage) != 0
    if sourceReadOnly and not targetConst
    {
        return null
    }

    var matchSourceType: typeinfo = fromType
    var matchTargetType: typeinfo = target
    if sourceReadOnly and fromType.unqualified != null
    {
        matchSourceType = fromType.unqualified
    }

    if targetConst and target.unqualified != null
    {
        matchTargetType = target.unqualified
    }

    return __findDynamicView(matchTargetType, matchSourceType, ptr, null, targetConst)
}

struct DynamicViewVisit
{
    type:     typeinfo
    address:  maybe *void
    previous: maybe *const DynamicViewVisit
}

#[Swag.Inline]
func __findDynamicView(toType, fromType: typeinfo, ptr: maybe *void, view: maybe *Interface, readOnly: bool)->maybe *void => __findDynamicViewImpl(toType, fromType, ptr, view, readOnly, null)

func __findDynamicViewImpl(toType, fromType: typeinfo, ptr: maybe *void, view: maybe *Interface, readOnly: bool, previous: maybe *const DynamicViewVisit)->maybe *void
{
    if Swag.typeCmp(toType, fromType, .Strict)
    {
        return ptr
    }

    if fromType.kind != .Struct
    {
        return null
    }

    let fromStruct = cast(*const TypeInfoStruct, cast(*const void, fromType))
    if toType.kind == .Interface
    {
        // The object's metadata carries its own tables, including across modules.
        // A dynamic lookup does not need to enumerate unrelated implementations.
        for entry in fromStruct.interfaces where Swag.typeCmp(entry.pointedType, toType, .Strict)
        {
            if let table = entry.value
            {
                if view != null
                {
                    view.itable = cast([*] const maybe [*] void, table)
                }

                return ptr
            }
        }
    }

    if ptr == null
    {
        return null
    }

    var visit = previous
    while visit
    {
        if visit.address == ptr and cast(*const void, visit.type) == cast(*const void, fromType)
        {
            return null
        }

        visit = visit.previous
    }

    let current = DynamicViewVisit{fromType, ptr, previous}
    for field in fromStruct.usingFields
    {
        var fieldType = __concreteAlias(unwrap field.pointedType())
        if fieldType.flags & .Const and not readOnly
        {
            continue
        }

        var fieldPtr = cast(maybe *void, (cast([*] u8, ptr) + field.offset))
        if fieldType.kind == .Pointer
        {
            let pointerType = cast(*const TypeInfoPointer, cast(*const void, fieldType))
            fieldType = __concreteAlias(pointerType.pointedType)
            fieldPtr  = deref cast(*maybe *void, unwrap fieldPtr)
        }

        if fieldPtr == null
        {
            continue
        }

        if let found = __findDynamicViewImpl(toType, fieldType, fieldPtr, view, readOnly, ref current)
        {
            return found
        }
    }

    return null
}

func __hasDynamicBase(toType, fromType: typeinfo)->bool
{
    if Swag.typeCmp(toType, fromType, .Strict)
    {
        return true
    }

    if fromType.kind != .Struct
    {
        return false
    }

    let info = cast(*const TypeInfoStruct, cast(*const void, fromType))
    for field in info.usingFields
    {
        let fieldType = __concreteAlias(unwrap field.pointedType())
        if fieldType.kind == .Struct and __hasDynamicBase(toType, fieldType)
        {
            return true
        }
    }

    return false
}

func __containsDynamicSubobject(toType, fromType: typeinfo, ptr, expected: *void)->bool
{
    if ptr == expected and Swag.typeCmp(toType, fromType, .Strict)
    {
        return true
    }

    if fromType.kind != .Struct
    {
        return false
    }

    let info = cast(*const TypeInfoStruct, cast(*const void, fromType))
    for field in info.usingFields
    {
        let fieldType = __concreteAlias(unwrap field.pointedType())
        if fieldType.kind != .Struct
        {
            continue
        }

        let fieldPtr = cast(*void, (cast([*] u8, ptr) + field.offset))
        if __containsDynamicSubobject(toType, fieldType, fieldPtr, expected)
        {
            return true
        }
    }

    return false
}

func __findDynamicOwner(toType, fromType: typeinfo, ptr: *void, sourceType: typeinfo, sourcePtr: *void)->maybe *void
{
    if Swag.typeCmp(toType, fromType, .Strict) and __containsDynamicSubobject(sourceType, fromType, ptr, sourcePtr)
    {
        return ptr
    }

    if fromType.kind != .Struct
    {
        return null
    }

    let info = cast(*const TypeInfoStruct, cast(*const void, fromType))
    for field in info.usingFields
    {
        let fieldType = __concreteAlias(unwrap field.pointedType())
        if fieldType.kind != .Struct
        {
            continue
        }

        let fieldPtr = cast(*void, (cast([*] u8, ptr) + field.offset))
        if let found = __findDynamicOwner(toType, fieldType, fieldPtr, sourceType, sourcePtr)
        {
            return found
        }
    }

    return null
}

#[Swag.Inline]
func __dynamicCast(toType, fromType: maybe typeinfo, ptr: maybe *void, view: maybe *Interface, allowNullObject: bool, matchedNull: maybe *bool)->maybe *void => __dynamicCastImpl(toType, fromType, ptr, view, allowNullObject, matchedNull, false, false)

func __dynamicCastImpl(toType, fromType: maybe typeinfo, ptr: maybe *void, view: maybe *Interface, allowNullObject: bool, matchedNull: maybe *bool, borrowValue, readOnly: bool)->maybe *void
{
    if matchedNull != null
    {
        deref matchedNull = false
    }

    if view != null
    {
        view.itable = null
    }

    if toType == null or fromType == null
    {
        return null
    }

    let requestedType = __concreteAlias(toType)
    let targetIsConst = readOnly or (requestedType.flags & .Const) != 0
    if fromType.flags & .ReadOnlyStorage
    {
        if not __isCompilerType(fromType) or (not targetIsConst and not borrowValue)
        {
            return null
        }
    }

    var targetType = requestedType
    if not borrowValue and requestedType.kind == .Pointer
    {
        targetType = __concreteAlias(cast(*const TypeInfoPointer, cast(*const void, requestedType)).pointedType)
    }

    if borrowValue
    {
        targetType = unwrap targetType.unqualified
    }

    var sourceType = __concreteAlias(fromType)
    if sourceType.kind != .Pointer and sourceType.kind != .Interface and sourceType.flags & .Const
    {
        if not targetIsConst
        {
            return null
        }

        sourceType = unwrap sourceType.unqualified
    }

    var sourcePtr         = ptr
    var acceptsNullObject = allowNullObject

    // A boxed null literal has no object address, but is a valid nullable pointer value.
    if matchedNull != null and
       requestedType.kind == .Pointer and
       Swag.typeCmp(sourceType, #typeof(null), .Strict)
    {
        deref matchedNull = true
        return null
    }

    if ptr == null and not allowNullObject
    {
        return null
    }

    // 'any' can hold either an object or a pointer to it. An exact pointer-type
    // request still borrows the stored pointer value instead of dereferencing it.
    if sourceType.kind == .Pointer and not Swag.typeCmp(targetType, sourceType, .Strict)
    {
        if sourceType.flags & .Const and not targetIsConst
        {
            return null
        }

        if sourcePtr == null
        {
            return null
        }

        let pointerType = cast(*const TypeInfoPointer, cast(*const void, sourceType))
        sourceType = __concreteAlias(pointerType.pointedType)
        sourcePtr  = deref cast(*maybe *void, sourcePtr)
        if sourcePtr == null and matchedNull != null
        {
            deref matchedNull = Swag.typeCmp(targetType, sourceType, .Strict) or
                                __hasDynamicBase(targetType, sourceType) or
                                __hasDynamicBase(sourceType, targetType)
        }

        acceptsNullObject = false
    }

    if sourcePtr == null and not acceptsNullObject
    {
        return null
    }

    // Boxing an interface retains its interface representation in 'any'. Open
    // that representation before inspecting the concrete object's metadata.
    if sourceType.kind == .Interface and (view != null or not Swag.typeCmp(targetType, sourceType, .Strict))
    {
        if sourceType.flags & .Const and not targetIsConst
        {
            return null
        }

        if sourcePtr == null
        {
            return null
        }

        let sourceView = cast(*Interface, sourcePtr)
        if sourceView.itable == null
        {
            return null
        }

        sourceType        = cast(*const TypeInfo, unwrap sourceView.itable[0])
        sourcePtr         = sourceView.obj
        acceptsNullObject = true
    }

    if sourcePtr == null
    {
        if acceptsNullObject and view != null
        {
            return __findDynamicView(targetType, sourceType, null, view, targetIsConst)
        }

        return null
    }

    let originType = sourceType
    let originPtr  = sourcePtr
    let needsOwner = targetType.kind == .Struct and __hasDynamicBase(originType, targetType)
    if not needsOwner and targetType.kind != .Interface
    {
        if let found = __findDynamicView(targetType, sourceType, sourcePtr, view, targetIsConst)
        {
            return found
        }
    }

    if sourceType.kind == .Struct
    {
        let structType = cast(*const TypeInfoStruct, cast(*const void, sourceType))
        if let slots = structType.dynamicSlots
        {
            let slotAddress = cast([*] u8, sourcePtr) + slots[0].offset
            let descriptor  = deref cast(**const DynamicStructInfo, cast(*void, slotAddress))
            sourcePtr  = cast(*void, (slotAddress - descriptor.offset))
            sourceType = descriptor.type
        }
    }

    // Match the actual source subobject, not the first base with the same type.
    // This also makes a checked inverse cast agree with its fixed-offset form.
    if needsOwner
    {
        return __findDynamicOwner(targetType, sourceType, sourcePtr, originType, originPtr)
    }

    return __findDynamicView(targetType, sourceType, sourcePtr, view, targetIsConst)
}

// A descriptor's public fields describe a type; only the hidden self reference proves
// that this descriptor was issued by the compiler. Copying the fields cannot forge it.
func __isCompilerType(type: maybe typeinfo)->bool
{
    if type == null
    {
        return false
    }

    const identityOffset = #sizeof(TypeInfo) - #sizeof(*void)
    let address  = cast([*] const u8, cast(*const void, type)) + identityOffset
    let identity = deref cast(*const (*const DynamicStructInfo), address)
    return cast(maybe *const void, identity.runtimeType) == cast(*const void, type)
}

struct RuntimeTypeCastVisit
{
    type:     typeinfo
    target:   typeinfo
    previous: maybe *const RuntimeTypeCastVisit
}

func __runtimeTypeCompatible(toType, fromType: typeinfo, previous: maybe *const RuntimeTypeCastVisit, readOnly = false)->bool
{
    let target = __concreteAlias(toType)
    let source = __concreteAlias(fromType)
    if source.flags & .Nullable and not (target.flags & .Nullable)
    {
        return false
    }

    if (source.kind == .Pointer or source.kind == .Interface) and
       source.flags & .Const and
       not (target.flags & .Const)
    {
        return false
    }

    let plainTarget = unwrap target.unqualified
    let plainSource = unwrap source.unqualified
    if Swag.typeCmp(plainTarget, plainSource, .Strict)
    {
        return true
    }

    var visit = previous
    while visit
    {
        if cast(*const void, visit.type) == cast(*const void, source) and cast(*const void, visit.target) == cast(*const void, target)
        {
            return false
        }

        visit = visit.previous
    }

    let current = RuntimeTypeCastVisit{source, target, previous}
    if source.kind == .Pointer
    {
        let pointer = cast(*const TypeInfoPointer, cast(*const void, source))
        if target.kind == .Interface
        {
            return __runtimeTypeCompatible(target, pointer.pointedType, ref current, (target.flags & .Const) != 0)
        }

        if target.kind != .Pointer
        {
            return false
        }

        let targetPointer = cast(*const TypeInfoPointer, cast(*const void, target))
        if Swag.typeCmp(targetPointer.pointedType, pointer.pointedType, .Strict)
        {
            return true
        }

        return __runtimeTypeCompatible(targetPointer.pointedType, pointer.pointedType, ref current, (target.flags & .Const) != 0)
    }

    if source.kind != .Struct
    {
        return false
    }

    let info = cast(*const TypeInfoStruct, cast(*const void, source))
    if target.kind == .Interface
    {
        for entry in info.interfaces where entry.value != null
        {
            if Swag.typeCmp(entry.pointedType, plainTarget, .Strict)
            {
                return true
            }
        }
    }

    for field in info.usingFields
    {
        var fieldType = __concreteAlias(unwrap field.pointedType())
        if fieldType.flags & .Const and not readOnly and not (target.flags & .Const)
        {
            continue
        }

        if fieldType.kind == .Pointer
        {
            fieldType = cast(*const TypeInfoPointer, cast(*const void, fieldType)).pointedType
        }

        if __runtimeTypeCompatible(target, fieldType, ref current, readOnly or (target.flags & .Const) != 0)
        {
            return true
        }
    }

    return false
}

func __runtimeCopyIgnoresConst(target: typeinfo)->bool
{
    var valueType = target
    while valueType.kind == .Alias
    {
        let aliasInfo = cast(*const TypeInfoAlias, cast(*const void, valueType))
        valueType = aliasInfo.rawType
    }

    if valueType.kind == .Enum
    {
        return true
    }

    if valueType.kind == .Native
    {
        let native = cast(*const TypeInfoNative, cast(*const void, valueType))
        return native.nativeKind == .S8 or
               native.nativeKind == .S16 or
               native.nativeKind == .S32 or
               native.nativeKind == .S64 or
               native.nativeKind == .U8 or
               native.nativeKind == .U16 or
               native.nativeKind == .U32 or
               native.nativeKind == .U64 or
               native.nativeKind == .F32 or
               native.nativeKind == .F64 or
               native.nativeKind == .Bool or
               native.nativeKind == .Rune or
               native.nativeKind == .String
    }

    return false
}

func __runtimeTypeIsPointer(type: typeinfo)->bool
{
    var valueType = type
    while valueType.kind == .Alias
    {
        let aliasInfo = cast(*const TypeInfoAlias, cast(*const void, valueType))
        valueType = aliasInfo.rawType
    }

    return valueType.kind == .Pointer
}

func __runtimeCopiesValue(type: typeinfo)->bool
{
    var valueType = type
    while valueType.kind == .Alias
    {
        let aliasInfo = cast(*const TypeInfoAlias, cast(*const void, valueType))
        valueType = aliasInfo.rawType
    }

    return valueType.kind == .Struct or
           valueType.kind == .Array or
           valueType.kind == .TypeListTuple or
           valueType.kind == .TypeListArray or
           valueType.kind == .Simd or
           __runtimeCopyIgnoresConst(valueType)
}

func __runtimeTypeCast(toType, fromType: maybe typeinfo)->maybe typeinfo
{
    if not __isCompilerType(toType) or not __isCompilerType(fromType)
    {
        return null
    }

    var target         = unwrap toType
    var source         = unwrap fromType
    let sourceReadOnly = (source.flags & .Const) != 0
    let copyValue      = __runtimeCopiesValue(target)
    if sourceReadOnly and not copyValue and (target.flags & .Const) == 0
    {
        return null
    }

    if sourceReadOnly and source.unqualified != null
    {
        source = source.unqualified
    }

    if copyValue and (target.flags & .Const) != 0 and target.unqualified != null
    {
        target = target.unqualified
    }

    if __runtimeTypeCompatible(target, source, null)
    {
        return fromType
    }

    return null
}

struct RuntimeValueCastStorage
{
    value: maybe const any
    view:  Interface
}

#assert(#sizeof(RuntimeValueCastStorage) == 4 * #sizeof(u64))

struct RuntimeAnyHeader
{
    value: maybe *void
    type:  maybe typeinfo
}

#assert(#sizeof(RuntimeAnyHeader) == #sizeof(any))

func __runtimeValueCast(toType: maybe typeinfo, source: *const maybe any, storage: *void, readOnly: bool)->bool
{
    let result = cast(*RuntimeValueCastStorage, storage)
    result.value       = null
    result.view.obj    = null
    result.view.itable = null
    if not __isCompilerType(toType) or deref source == null
    {
        return false
    }

    let sourceHeader = cast(*const RuntimeAnyHeader, cast(*const void, source))
    if not __isCompilerType(sourceHeader.type)
    {
        return false
    }

    var sourceType             = unwrap sourceHeader.type
    var target                 = unwrap toType
    let sourceStorageOnlyConst = (sourceType.flags & .ReadOnlyStorage) != 0
    let sourceReadOnly         = (sourceType.flags & .Const) != 0 or sourceStorageOnlyConst
    let copyReadOnly           = sourceReadOnly and
                                 (__runtimeCopiesValue(target) or
                                  (sourceStorageOnlyConst and __runtimeTypeIsPointer(sourceType)))
    if sourceReadOnly and not copyReadOnly and not readOnly
    {
        return false
    }

    // A value copy can read a read-only source without exposing its storage.
    if sourceStorageOnlyConst and sourceType.unqualified == null and not copyReadOnly
    {
        return false
    }

    if (copyReadOnly or sourceStorageOnlyConst) and sourceType.unqualified != null
    {
        sourceType = sourceType.unqualified
    }

    if copyReadOnly and (target.flags & .Const) != 0 and target.unqualified != null
    {
        target = target.unqualified
    }

    if Swag.typeCmp(target, sourceType, .Strict)
    {
        result.value = deref source
        return true
    }

    // Borrowing a pointer value cannot change its pointee type or constness in place.
    if target.kind == .Pointer
    {
        return false
    }

    let view: maybe *Interface = target.kind == .Interface ? ref result.view : null

    // The result's constness is carried by the cast expression; lookup only reads this address.
    let sourceData = cast #unconst(maybe *void, cast(maybe *const void, (deref source).buffer))
    let found      = __dynamicCastImpl(target, sourceType, sourceData, view, false, null, true, readOnly or copyReadOnly)
    if target.kind == .Interface
    {
        if result.view.itable == null
        {
            return false
        }

        result.view.obj = found
        result.value    = Swag.makeAny(ref result.view, target)
        return true
    }

    if found == null
    {
        return false
    }

    result.value = Swag.makeAny(found, target)
    return true
}

func typeCmp(typeA, typeB: maybe typeinfo, cmpFlags: TypeCmpFlags)->bool
{
    if not typeA and not typeB
    {
        return true
    }

    if not typeA or not typeB
    {
        return false
    }

    let type1 = __concreteAlias(typeA)
    let type2 = __concreteAlias(typeB)

    // Cast from any. Fine to cast from a struct or array to a reference
    if cmpFlags & .CastAny and
       type1.kind == TypeInfoKind.Pointer and
       type1.flags & .PointerRef and
       type1.flags & .Const
    {
        let typePointer = cast(*const Swag.TypeInfoPointer, cast(*const void, type1))
        return Swag.typeCmp(typePointer.pointedType, type2, cmpFlags)
    }

    if (type1.kind != type2.kind) or (type1.sizeof != type2.sizeof)
    {
        return false
    }

    // These qualifiers do not change the identity of the represented value type.
    let identityIgnoredFlags = TypeInfoFlags.Nullable | TypeInfoFlags.RequiresExplicitInit | TypeInfoFlags.ReadOnlyStorage
    let flags1 = type1.flags & ~identityIgnoredFlags
    let flags2 = type2.flags & ~identityIgnoredFlags
    if flags1 != flags2
    {
        return false
    }

    if type1.kind == TypeInfoKind.Native
    {
        let native1 = cast(*const TypeInfoNative, cast(*const void, type1))
        let native2 = cast(*const TypeInfoNative, cast(*const void, type2))
        if native1.nativeKind != native2.nativeKind
        {
            return false
        }

        if native1.nativeKind == TypeInfoNativeKind.String or
           native1.nativeKind == TypeInfoNativeKind.CString or
           native1.nativeKind == TypeInfoNativeKind.Any
        {
            return true
        }
    }

    // Tuples and records compare their reflected layouts field by field.
    if type1.flags & (.Tuple | .Record)
    {
        let type1S  = cast(*const TypeInfoStruct, cast(*const void, type1))
        let type2S  = cast(*const TypeInfoStruct, cast(*const void, type2))
        let fields1 = type1S.fields
        let fields2 = type2S.fields
        if fields1.count != fields2.count
        {
            return false
        }

        if fields1 == null or fields2 == null
        {
            return true
        }

        for i in fields1.count
        {
            let field1 = ref fields1[i]
            let field2 = ref fields2[i]

            var namesAreEqual = false
            if field1.flags & .AutoName
            {
                namesAreEqual = true
            }

            if field2.flags & .AutoName
            {
                namesAreEqual = true
            }

            if not namesAreEqual and field1.name() != field2.name()
            {
                return false
            }

            if not Swag.typeCmp(unwrap field1.pointedType(), unwrap field2.pointedType(), cmpFlags)
            {
                return false
            }
        }

        return true
    }

    if cmpFlags & .Unscoped
    {
        return Swag.stringCmp(type1.name, type2.name)
    }

    return Swag.stringCmp(type1.fullname, type2.fullname)
}

////////////////////////////////////////////////////////////

func tableOf(structType, itfType: maybe typeinfo)->maybe *const void
{
    if not structType or not itfType or itfType.kind != .Interface
    {
        return null
    }

    if structType is TypeInfoStruct as info
    {
        let itfs = info.interfaces
        if itfs == null
        {
            return null
        }

        for i in itfs.count
        {
            if Swag.typeCmp(itfs[i].pointedType, itfType, .Strict)
            {
                return itfs[i].value
            }
        }
    }

    return null
}

////////////////////////////////////////////////////////////

const __MAX_ARGUMENTS = 512

// Keep the public `args` slice non-null. The unused capacity holds valid empty strings rather
// than raw string storage; command-line conversion overwrites the prefix it exposes.
var __argv: [__MAX_ARGUMENTS] string = ""
var __argc = 0_u32

func __convertArgcArgv(args: maybe [*] const u8)
{
    if args == null
    {
        return
    }

    var cmdLine = args
    __argc = 0
    while deref cmdLine
    {
        while deref cmdLine == ' '
        {
            cmdLine += 1
        }

        if deref cmdLine == 0
        {
            break
        }

        if deref cmdLine == '"'
        {
            cmdLine += 1
            let start = cmdLine
            while deref cmdLine and deref cmdLine != '"'
            {
                cmdLine += 1
            }

            __argv[__argc] = cast(string, Swag.makeSlice(start, cast(u64, (cmdLine - start))))
            if deref cmdLine
            {
                cmdLine += 1
            }
        }
        else
        {
            let start = cmdLine
            while deref cmdLine and deref cmdLine != ' '
            {
                cmdLine += 1
            }

            __argv[__argc] = cast(string, Swag.makeSlice(start, cast(u64, (cmdLine - start))))
        }

        __argc += 1
        if __argc == __MAX_ARGUMENTS
        {
            return
        }

        while deref cmdLine and deref cmdLine == ' '
        {
            cmdLine += 1
        }
    }
}

func args()->[..] const string
{
    if Swag.processInfo().arguments
    {
        return unwrap Swag.processInfo().arguments
    }

    if __argc == 0
    {
        __convertArgcArgv((Swag.processInfo().args).buffer)
    }

    return Swag.makeSlice(ref __argv[0], cast(u64, __argc))
}

////////////////////////////////////////////////////////////

// Make a build configuration copy
const __buildCfg = #run deref unwrap Swag.compiler().getBuildCfg()

func runtimeFlags() => Swag.getContext().runtimeFlags
func jit()->bool    => Swag.getContext().runtimeFlags & .FromCompiler ? true : false

func __runtimeAllocator()->IAllocator
{
    let cxt = Swag.getContext()
    if not cxt.allocator
    {
        // Under the compiler (JIT) the host installs a process-stable runtime allocator into the
        // context. Building a swag Swag.makeInterface allocator here would place its interface table in
        // per-run JIT memory that is released between workspace modules; if that interface is then
        // cached in a process-persistent imported-DLL global (e.g. a reflection hash table) it
        // dangles and crashes on a later module's allocation. So only build it for native runs.
        if not Swag.jit()
        {
            let allocator = defaultAllocator()
            if not allocator.installed()
            {
                allocator.setup()
            }

            cxt.allocator        = Swag.makeInterface(allocator, #typeof(deref allocator), IAllocator)
            cxt.defaultAllocator = cxt.allocator
        }
    }

    return unwrap cxt.allocator
}

func __ensureRuntimeAllocator()
{
    discard __runtimeAllocator()
}

func __resetRuntimeContext()
{
    let cxt           = Swag.getContext()
    let allocator     = __runtimeAllocator()
    let tlsIdPlusOne  = cxt.runtimeTlsIdPlusOne
    let compilerRaise = cxt.compilerRaise

    cxt.tempAllocator.release()
    __releaseErrContext(cxt)

    // Module hooks adopt this slot; clearing it would split the process's runtime contexts.
    Swag.memset(cxt, 0, #sizeof(Swag.Context))
    cxt.allocator           = allocator
    cxt.defaultAllocator    = allocator
    cxt.runtimeTlsIdPlusOne = tlsIdPlusOne
    cxt.compilerRaise       = compilerRaise
}

// Every artifact is x86-64-v3 code: the backend emits VEX-encoded forms unconditionally, so a
// host without AVX2 faults on an illegal instruction somewhere inside the program instead of
// saying why. This runs first in the startup path and touches nothing but the operating system,
// so it stays reachable on the very CPU that cannot execute the rest.
//
// Only a standalone program reaches an unchecked host. Under the compiler the answer is already
// known -- 'swc' refused to start below the baseline before it could run any of this -- and the
// compiler is reached three ways: JIT code, the JIT-run test entry (which carries no flag of its
// own), and the native modules the compiler loads. Ending the process in any of them would kill
// the compiler instead of reporting.
#[Swag.Optimize(false)]
func __checkCpuBaseline(flags: RuntimeFlags)
{
    if Swag.jit() or (flags & .FromCompiler)
    {
        return
    }

    if __hostHasAvx2()
    {
        return
    }

    __printString("fatal error: this program needs a CPU with AVX2 (x86-64-v3)\n")
    __exitError()
}

func __setupRuntime(flags: RuntimeFlags)
{
    __checkCpuBaseline(flags)
    __resetRuntimeContext()

    let cxt = Swag.getContext()
    cxt.runtimeFlags = flags

    // A native run owns its command line, and every artifact keeps its own 'Swag.processInfo()', so the
    // executable seeds its copy here and hands it down the hook chain to the modules it imports.
    // Under the compiler the real command line belongs to 'swc' itself; the host has already
    // filled the slot with the one the program is effectively launched with, so leave it alone.
    if not (flags & .FromCompiler) and not __hostSetupProcessArguments()
    {
        __printString("cannot initialize process arguments\n")
        __exitError()
    }

    #static if #hastag("Swag.AllocatorDiagnostics")
    {
        discard installAllocator(electricMode: __buildCfg.allocatorElectricMode,
                                 detectLeaks: __buildCfg.allocatorLeaks,
                                 captureStack: __buildCfg.allocatorCaptureStack,
                                 trackAllocations: __buildCfg.allocatorTrackAllocations,
                                 fillMemory: __buildCfg.allocatorFillMemory,
                                 installInContext: not (flags & .FromCompiler))
    }
    else
    {
        discard installAllocator(installInContext: not (flags & .FromCompiler))
    }

    let allocator = __runtimeAllocator()

    cxt.tempAllocator.setCapacity(__buildCfg.tempAllocatorCapacity, allocator)
    cxt.errorAllocator.setCapacity(__buildCfg.errorAllocatorCapacity, allocator)
}

func __releaseRuntime()
{
    // The worker threads run code from this artifact and allocate through its context, so they
    // must be joined before anything they use is released.
    __shutdownScheduler()

    let cxt = Swag.getContext()

    cxt.tempAllocator.release()
    __releaseErrContext(cxt)

    releaseAllocatorThreadCache()

    let allocator = defaultAllocator()
    allocator.release()

    Swag.memset(cxt, 0, #sizeof(Swag.Context))
}

func __closeRuntime()
{
    __exit()
}

func __dropGlobalVariables()
{
    for g in Swag.globalsToDrop()
    {
        var ptr = cast([*] u8, g.ptr)
        for x in g.count
        {
            g.opDrop(ptr)
            ptr += g.sizeOf
        }
    }
}
