#global private

struct JitNonNullItem
{
    value: s32
}

// Materialize the array type before its element declaration is semantically complete.
const JIT_NONULL_FORWARD_ARRAY_REQUIRES_INIT =
    (#typeof(#type [2] JitNonNullForwardHolder).flags & Swag.TypeInfoFlags.RequiresExplicitInit) != 0

struct JitNonNullForwardHolder
{
    required: *JitNonNullItem
}

alias JitNonNullPointerAlias = *JitNonNullItem
alias JitConstPointerAlias   = *const JitNonNullItem

const JIT_NONULL_POINTER_DEFAULT_TEXT = "fallback"

struct JitNonNullStringDefault
{
    value: string = "fallback"
}

struct JitNonNullGenericBox!{T}
{
    value: T
}

alias JitNonNullStringDefaultAlias = JitNonNullStringDefault

struct JitNonNullDefaultContainer
{
    direct:  JitNonNullStringDefault
    array:   [2] JitNonNullStringDefault
    aliased: JitNonNullStringDefaultAlias
}

const JIT_NONULL_DEFAULT_CONTAINER: JitNonNullDefaultContainer  = JitNonNullDefaultContainer{}
const JIT_NONULL_PARTIAL_ARRAY:     [2] JitNonNullStringDefault = [JitNonNullStringDefault{value: "explicit"}]

#assert(JIT_NONULL_DEFAULT_CONTAINER.direct.value == "fallback")
#assert(JIT_NONULL_DEFAULT_CONTAINER.array[0].value == "fallback")
#assert(JIT_NONULL_DEFAULT_CONTAINER.array[1].value == "fallback")
#assert(JIT_NONULL_DEFAULT_CONTAINER.aliased.value == "fallback")
#assert(JIT_NONULL_PARTIAL_ARRAY[0].value == "explicit")
#assert(JIT_NONULL_PARTIAL_ARRAY[1].value == "fallback")

struct JitNonNullHolder
{
    required: *JitNonNullItem
    optional: maybe *JitNonNullItem
    legacy:   maybe *JitNonNullItem
    count:    s32 = 7
}

alias JitNonNullHolderAlias = JitNonNullHolder

struct JitNonNullPointerDefault
{
    required: [*] const u8 = JIT_NONULL_POINTER_DEFAULT_TEXT.buffer
}

struct JitNonNullMoveDefault
{
    required: string = "move-default"
}

impl JitNonNullMoveDefault
{
    mtd opDrop() {}
}

struct JitNonNullRequiredHolder
{
    required: *JitNonNullItem
}

struct JitNonNullBlockHolder
{
    required: [*] JitNonNullItem
}

struct JitNonNullFamilies
{
    valuePointer:  *JitNonNullItem
    blockPointer:  [*] JitNonNullItem
    slice:         [..] JitNonNullItem
    text:          string
    ctext:         cstring
    boxed:         any
    reflectedType: typeinfo
}

struct JitNonNullNested
{
    holder: JitNonNullHolder
}

func jitHasNonNullFlags(type: typeinfo)->bool
{
    if not (type.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    return not (type.flags & Swag.TypeInfoFlags.Nullable)
}

func migrateJitLegacyPointer(value: *JitNonNullItem)->*JitNonNullItem => value

func jitNonNullConstruction()->bool
{
    var first  = JitNonNullItem{value: 11}
    var second = JitNonNullItem{value: 22}
    var blockStorage:   [2] JitNonNullItem = [JitNonNullItem{value: 31}, JitNonNullItem{value: 32}]
    var cstringStorage: [4] u8 = ['a'_u8, 'b'_u8, 'c'_u8, 0]

    let direct:                    *JitNonNullItem              = ref first
    let block:                     [*] JitNonNullItem           = cast([*] JitNonNullItem, ref blockStorage[0])
    let slice:                     [..] JitNonNullItem          = blockStorage
    let text:                      string                       = "nonull"
    let ctext:                     cstring                      = cast(cstring, ref cstringStorage[0])
    let boxed:                     any                          = 123
    let reflectedType:             typeinfo                     = JitNonNullItem
    var nullableValuePointer:      maybe *JitNonNullItem        = null
    var nullableBlockPointer:      maybe [*] JitNonNullItem     = null
    var nullableSlice:             maybe [..] JitNonNullItem    = null
    var nullableString:            maybe string                 = null
    var nullableCString:           maybe cstring                = null
    var nullableTypeInfo:          maybe typeinfo               = null
    let boxedNullableValuePointer: any                          = nullableValuePointer
    let boxedNullableBlockPointer: any                          = nullableBlockPointer
    let boxedNullableSlice:        any                          = nullableSlice
    let boxedNullableString:       any                          = nullableString
    let boxedNullableCString:      any                          = nullableCString
    let boxedNullableTypeInfo:     any                          = nullableTypeInfo
    let aliasReadOnly:             const JitNonNullPointerAlias = ref first
    let aliasRequired:             JitConstPointerAlias         = ref first
    let legacySource:              *JitNonNullItem              = ref first
    let migrated:                  *JitNonNullItem              = migrateJitLegacyPointer(legacySource)
    var widened:                   maybe *JitNonNullItem        = migrated
    widened = null     // the qualifier is real: null flows into it
    widened = migrated

    #assert(#typeof(aliasReadOnly) == *const JitNonNullItem)
    #assert(#typeof(aliasRequired) == *const JitNonNullItem)
    #assert(#typeof(direct) == *JitNonNullItem)
    #assert(#typeof(block) == #type [*] JitNonNullItem)
    #assert(#typeof(slice) == #type [..] JitNonNullItem)
    #assert(#typeof(text) == string)
    #assert(#typeof(ctext) == cstring)
    #assert(#typeof(boxed) == any)
    #assert(#typeof(reflectedType) == typeinfo)

    if not jitHasNonNullFlags(#typeof(direct)) or
       not jitHasNonNullFlags(#typeof(block)) or
       not jitHasNonNullFlags(#typeof(slice)) or
       not jitHasNonNullFlags(#typeof(text)) or
       not jitHasNonNullFlags(#typeof(ctext)) or
       not jitHasNonNullFlags(#typeof(boxed)) or
       not jitHasNonNullFlags(#typeof(reflectedType))
    {
        return false
    }

    let aliasReadOnlyType = #typeof(aliasReadOnly)
    let aliasRequiredType = #typeof(aliasRequired)
    Swag.assert(aliasReadOnlyType.flags & Swag.TypeInfoFlags.Const)
    Swag.assert(aliasReadOnlyType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    Swag.assert(aliasRequiredType.flags & Swag.TypeInfoFlags.Const)
    Swag.assert(aliasRequiredType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)

    let holderType           = cast(*const Swag.TypeInfoStruct, #typeof(JitNonNullHolder))
    let nestedType           = #typeof(JitNonNullNested)
    let holderArrayType      = #typeof(#type [2] JitNonNullHolder)
    let pointerArrayType     = #typeof(#type [2] *JitNonNullItem)
    let defaultContainerType = #typeof(JitNonNullDefaultContainer)
    let genericRequiredType  = cast(*const Swag.TypeInfoStruct, #typeof(JitNonNullGenericBox!{*JitNonNullItem}))
    let genericDefaultType   = cast(*const Swag.TypeInfoStruct, #typeof(JitNonNullGenericBox!{JitNonNullStringDefault}))
    if holderType.opInit != null or not (holderType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    if not (nestedType.flags & Swag.TypeInfoFlags.RequiresExplicitInit) or
       not (holderArrayType.flags & Swag.TypeInfoFlags.RequiresExplicitInit) or
       not (pointerArrayType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    if not JIT_NONULL_FORWARD_ARRAY_REQUIRES_INIT
    {
        return false
    }
    if defaultContainerType.flags & Swag.TypeInfoFlags.RequiresExplicitInit
    {
        return false
    }
    if genericRequiredType.opInit != null or not (genericRequiredType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    if genericDefaultType.opInit == null or genericDefaultType.flags & Swag.TypeInfoFlags.RequiresExplicitInit
    {
        return false
    }

    let holder                           = JitNonNullHolder{required: direct}
    var moveSource                       = JitNonNullHolder{required: ref first}
    let moveTarget                       = #move moveSource
    let blockHolder                      = JitNonNullBlockHolder{required: block}
    let contextual: JitNonNullHolder     = JitNonNullHolder{required: ref second, count: 9}
    let nested                           = JitNonNullNested{holder: JitNonNullHolder{required: ref first}}
    let array:      [2] JitNonNullHolder = [
        JitNonNullHolder{required: ref first},
        JitNonNullHolder{required: ref second, count: 8}
        ]
    let genericRequired: JitNonNullGenericBox!{*JitNonNullItem} = {value: ref first}
    var genericDefault:  JitNonNullGenericBox!{JitNonNullStringDefault}
    let pointerArray:    [2] *JitNonNullItem   = [ref first, ref second]
    let aliasedHolder:   JitNonNullHolderAlias = {required: ref first}
    let pointerDefault                         = JitNonNullPointerDefault{}
    var moveDefaultSource                      = JitNonNullMoveDefault{required: "explicit"}
    let moveDefaultTarget                      = #move moveDefaultSource
    let families                               = JitNonNullFamilies{
        valuePointer: direct,
        blockPointer: block,
        slice: slice,
        text: text,
        ctext: ctext,
        boxed: boxed,
        reflectedType: reflectedType
        }

    #assert(#typeof(families.valuePointer) == *JitNonNullItem)
    #assert(#typeof(families.blockPointer) == #type [*] JitNonNullItem)
    #assert(#typeof(families.slice) == #type [..] JitNonNullItem)
    #assert(#typeof(families.text) == string)
    #assert(#typeof(families.ctext) == cstring)
    #assert(#typeof(families.boxed) == any)
    #assert(#typeof(families.reflectedType) == typeinfo)
    #assert(#typeof(pointerArray[0]) == *JitNonNullItem)
    #assert(#typeof(aliasedHolder) == JitNonNullHolder)
    #assert(#typeof(aliasedHolder.required) == *JitNonNullItem)
    #assert(#typeof(pointerDefault.required) == #type [*] const u8)
    #assert(#typeof(moveDefaultSource.required) == string)
    #assert(#typeof(moveDefaultTarget.required) == string)

    if holder.required != ref first or holder.required.value != 11
    {
        return false
    }
    if moveTarget.required != ref first
    {
        return false
    }
    if holder.optional != null or holder.legacy != null or holder.count != 7
    {
        return false
    }
    if blockHolder.required[0].value != 31 or blockHolder.required[1].value != 32
    {
        return false
    }
    if contextual.required != ref second or contextual.count != 9
    {
        return false
    }
    if nested.holder.required != ref first or
       nested.holder.optional != null or
       nested.holder.count != 7
    {
        return false
    }
    if array[0].required != ref first or array[0].count != 7
    {
        return false
    }
    if array[1].required != ref second or array[1].count != 8
    {
        return false
    }
    if migrated != ref first or widened != ref first
    {
        return false
    }
    if genericRequired.value != ref first or genericDefault.value.value != "fallback"
    {
        return false
    }
    if families.valuePointer != ref first or families.blockPointer[1].value != 32
    {
        return false
    }
    if families.slice.count != 2 or families.slice[0].value != 31
    {
        return false
    }
    if families.text != "nonull" or families.ctext[0] != 'a'_u8
    {
        return false
    }
    if assume cast(s32, families.boxed) != 123 or families.reflectedType.name != "JitNonNullItem"
    {
        return false
    }
    if boxedNullableValuePointer == null or
       boxedNullableBlockPointer == null or
       boxedNullableSlice == null or
       boxedNullableString == null or
       boxedNullableCString == null or
       boxedNullableTypeInfo == null
    {
        return false
    }
    if pointerArray[0] != ref first or
       pointerArray[1] != ref second or
       aliasedHolder.required != ref first
    {
        return false
    }
    if pointerDefault.required != JIT_NONULL_POINTER_DEFAULT_TEXT.buffer or pointerDefault.required[0] != 'f'_u8
    {
        return false
    }
    if moveDefaultTarget.required != "explicit" or moveDefaultSource.required != "move-default"
    {
        return false
    }
    var defaultItem:     JitNonNullStringDefault
    var defaultArray:    [2] JitNonNullStringDefault
    let omittedDefaults = JitNonNullDefaultContainer{}
    let partialDefaults: [2] JitNonNullStringDefault = [JitNonNullStringDefault{value: "explicit"}]

    Swag.assert(defaultItem.value == "fallback")
    Swag.assert(defaultArray[0].value == "fallback")
    Swag.assert(defaultArray[1].value == "fallback")
    Swag.assert(omittedDefaults.direct.value == "fallback")
    Swag.assert(omittedDefaults.array[0].value == "fallback")
    Swag.assert(omittedDefaults.array[1].value == "fallback")
    Swag.assert(omittedDefaults.aliased.value == "fallback")
    Swag.assert(partialDefaults[0].value == "explicit")
    Swag.assert(partialDefaults[1].value == "fallback")
    Swag.assert(JIT_NONULL_DEFAULT_CONTAINER.array[1].value == "fallback")
    Swag.assert(JIT_NONULL_PARTIAL_ARRAY[0].value == "explicit")
    Swag.assert(JIT_NONULL_PARTIAL_ARRAY[1].value == "fallback")

    var mutable = holder
    Swag.init(mutable)(ref second)
    if mutable.required != ref second or
       mutable.optional != null or
       mutable.legacy != null or
       mutable.count != 7
    {
        return false
    }

    // Non-null values are initialized explicitly; no uninitialized escape exists.
    var initializedPointer: *JitNonNullItem = ref second
    var initializedHolder = JitNonNullRequiredHolder{required: ref second}
    #assert(#typeof(initializedPointer) == *JitNonNullItem)
    #assert(#typeof(initializedHolder.required) == *JitNonNullItem)

    // Only explicitly nullable pointers keep a null default; bare pointers have no implicit default.
    var nullablePointer: maybe *JitNonNullItem
    var legacyHolder:    struct {ptr: maybe *JitNonNullItem}
    if nullablePointer != null or legacyHolder.ptr != null
    {
        return false
    }

    return true
}

#test
{
    Swag.require(jitNonNullConstruction())
}
