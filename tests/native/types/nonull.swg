#global private

struct NativeNonNullItem
{
    value: s32
}

// Materialize the array type before its element declaration is semantically complete.
const NATIVE_NONULL_FORWARD_ARRAY_REQUIRES_INIT =
    (#typeof(#type [2] NativeNonNullForwardHolder).flags & Swag.TypeInfoFlags.RequiresExplicitInit) != 0

struct NativeNonNullForwardHolder
{
    required: *NativeNonNullItem
}

alias NativeNonNullPointerAlias = *NativeNonNullItem
alias NativeConstPointerAlias   = *const NativeNonNullItem

const NATIVE_NONULL_POINTER_DEFAULT_TEXT = "fallback"

struct NativeNonNullStringDefault
{
    value: string = "fallback"
}

struct NativeNonNullGenericBox!{T}
{
    value: T
}

alias NativeNonNullStringDefaultAlias = NativeNonNullStringDefault

struct NativeNonNullDefaultContainer
{
    direct:  NativeNonNullStringDefault
    array:   [2] NativeNonNullStringDefault
    aliased: NativeNonNullStringDefaultAlias
}

const NATIVE_NONULL_DEFAULT_CONTAINER: NativeNonNullDefaultContainer  = NativeNonNullDefaultContainer{}
const NATIVE_NONULL_PARTIAL_ARRAY:     [2] NativeNonNullStringDefault = [NativeNonNullStringDefault{value: "explicit"}]

#assert(NATIVE_NONULL_DEFAULT_CONTAINER.direct.value == "fallback")
#assert(NATIVE_NONULL_DEFAULT_CONTAINER.array[0].value == "fallback")
#assert(NATIVE_NONULL_DEFAULT_CONTAINER.array[1].value == "fallback")
#assert(NATIVE_NONULL_DEFAULT_CONTAINER.aliased.value == "fallback")
#assert(NATIVE_NONULL_PARTIAL_ARRAY[0].value == "explicit")
#assert(NATIVE_NONULL_PARTIAL_ARRAY[1].value == "fallback")

struct NativeNonNullHolder
{
    required: *NativeNonNullItem
    optional: maybe *NativeNonNullItem
    legacy:   maybe *NativeNonNullItem
    count:    s32 = 7
}

alias NativeNonNullHolderAlias = NativeNonNullHolder

struct NativeNonNullPointerDefault
{
    required: [*] const u8 = NATIVE_NONULL_POINTER_DEFAULT_TEXT.buffer
}

struct NativeNonNullMoveDefault
{
    required: string = "move-default"
}

impl NativeNonNullMoveDefault
{
    mtd opDrop() {}
}

struct NativeNonNullRequiredHolder
{
    required: *NativeNonNullItem
}

struct NativeNonNullBlockHolder
{
    required: [*] NativeNonNullItem
}

struct NativeNonNullFamilies
{
    valuePointer:  *NativeNonNullItem
    blockPointer:  [*] NativeNonNullItem
    slice:         [..] NativeNonNullItem
    text:          string
    ctext:         cstring
    boxed:         any
    reflectedType: typeinfo
}

struct NativeNonNullNested
{
    holder: NativeNonNullHolder
}

func nativeHasNonNullFlags(type: typeinfo)->bool
{
    if not (type.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    return not (type.flags & Swag.TypeInfoFlags.Nullable)
}

func migrateNativeLegacyPointer(value: *NativeNonNullItem)->*NativeNonNullItem => value

func nativeNonNullConstruction()->bool
{
    var first  = NativeNonNullItem{value: 11}
    var second = NativeNonNullItem{value: 22}
    var blockStorage:   [2] NativeNonNullItem = [NativeNonNullItem{value: 31}, NativeNonNullItem{value: 32}]
    var cstringStorage: [4] u8 = ['a'_u8, 'b'_u8, 'c'_u8, 0]

    let direct:                    *NativeNonNullItem              = ref first
    let block:                     [*] NativeNonNullItem           = cast([*] NativeNonNullItem, ref blockStorage[0])
    let slice:                     [..] NativeNonNullItem          = blockStorage
    let text:                      string                          = "nonull"
    let ctext:                     cstring                         = cast(cstring, ref cstringStorage[0])
    let boxed:                     any                             = 123
    let reflectedType:             typeinfo                        = NativeNonNullItem
    var nullableValuePointer:      maybe *NativeNonNullItem        = null
    var nullableBlockPointer:      maybe [*] NativeNonNullItem     = null
    var nullableSlice:             maybe [..] NativeNonNullItem    = null
    var nullableString:            maybe string                    = null
    var nullableCString:           maybe cstring                   = null
    var nullableTypeInfo:          maybe typeinfo                  = null
    let boxedNullableValuePointer: any                             = nullableValuePointer
    let boxedNullableBlockPointer: any                             = nullableBlockPointer
    let boxedNullableSlice:        any                             = nullableSlice
    let boxedNullableString:       any                             = nullableString
    let boxedNullableCString:      any                             = nullableCString
    let boxedNullableTypeInfo:     any                             = nullableTypeInfo
    let aliasReadOnly:             const NativeNonNullPointerAlias = ref first
    let aliasRequired:             NativeConstPointerAlias         = ref first
    let legacySource:              *NativeNonNullItem              = ref first
    let migrated:                  *NativeNonNullItem              = migrateNativeLegacyPointer(legacySource)
    var widened:                   maybe *NativeNonNullItem        = migrated
    widened = null     // the qualifier is real: null flows into it
    widened = migrated

    #assert(#typeof(aliasReadOnly) == *const NativeNonNullItem)
    #assert(#typeof(aliasRequired) == *const NativeNonNullItem)
    #assert(#typeof(direct) == *NativeNonNullItem)
    #assert(#typeof(block) == #type [*] NativeNonNullItem)
    #assert(#typeof(slice) == #type [..] NativeNonNullItem)
    #assert(#typeof(text) == string)
    #assert(#typeof(ctext) == cstring)
    #assert(#typeof(boxed) == any)
    #assert(#typeof(reflectedType) == typeinfo)

    if not nativeHasNonNullFlags(#typeof(direct)) or
       not nativeHasNonNullFlags(#typeof(block)) or
       not nativeHasNonNullFlags(#typeof(slice)) or
       not nativeHasNonNullFlags(#typeof(text)) or
       not nativeHasNonNullFlags(#typeof(ctext)) or
       not nativeHasNonNullFlags(#typeof(boxed)) or
       not nativeHasNonNullFlags(#typeof(reflectedType))
    {
        return false
    }

    let aliasReadOnlyType = #typeof(aliasReadOnly)
    let aliasRequiredType = #typeof(aliasRequired)
    if not (aliasReadOnlyType.flags & Swag.TypeInfoFlags.Const) or not (aliasReadOnlyType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }
    if not (aliasRequiredType.flags & Swag.TypeInfoFlags.Const) or not (aliasRequiredType.flags & Swag.TypeInfoFlags.RequiresExplicitInit)
    {
        return false
    }

    let holderType           = cast(*const Swag.TypeInfoStruct, #typeof(NativeNonNullHolder))
    let nestedType           = #typeof(NativeNonNullNested)
    let holderArrayType      = #typeof(#type [2] NativeNonNullHolder)
    let pointerArrayType     = #typeof(#type [2] *NativeNonNullItem)
    let defaultContainerType = #typeof(NativeNonNullDefaultContainer)
    let genericRequiredType  = cast(*const Swag.TypeInfoStruct, #typeof(NativeNonNullGenericBox!{*NativeNonNullItem}))
    let genericDefaultType   = cast(*const Swag.TypeInfoStruct, #typeof(NativeNonNullGenericBox!{NativeNonNullStringDefault}))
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
    if not NATIVE_NONULL_FORWARD_ARRAY_REQUIRES_INIT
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

    let holder                              = NativeNonNullHolder{required: direct}
    var moveSource                          = NativeNonNullHolder{required: ref first}
    let moveTarget                          = #move moveSource
    let blockHolder                         = NativeNonNullBlockHolder{required: block}
    let contextual: NativeNonNullHolder     = NativeNonNullHolder{required: ref second, count: 9}
    let nested                              = NativeNonNullNested{holder: NativeNonNullHolder{required: ref first}}
    let array:      [2] NativeNonNullHolder = [
        NativeNonNullHolder{required: ref first},
        NativeNonNullHolder{required: ref second, count: 8}
        ]
    let genericRequired: NativeNonNullGenericBox!{*NativeNonNullItem} = {value: ref first}
    var genericDefault:  NativeNonNullGenericBox!{NativeNonNullStringDefault}
    let pointerArray:    [2] *NativeNonNullItem   = [ref first, ref second]
    let aliasedHolder:   NativeNonNullHolderAlias = {required: ref first}
    let pointerDefault                            = NativeNonNullPointerDefault{}
    var moveDefaultSource                         = NativeNonNullMoveDefault{required: "explicit"}
    let moveDefaultTarget                         = #move moveDefaultSource
    let families                                  = NativeNonNullFamilies{
        valuePointer: direct,
        blockPointer: block,
        slice: slice,
        text: text,
        ctext: ctext,
        boxed: boxed,
        reflectedType: reflectedType
        }

    #assert(#typeof(families.valuePointer) == *NativeNonNullItem)
    #assert(#typeof(families.blockPointer) == #type [*] NativeNonNullItem)
    #assert(#typeof(families.slice) == #type [..] NativeNonNullItem)
    #assert(#typeof(families.text) == string)
    #assert(#typeof(families.ctext) == cstring)
    #assert(#typeof(families.boxed) == any)
    #assert(#typeof(families.reflectedType) == typeinfo)
    #assert(#typeof(pointerArray[0]) == *NativeNonNullItem)
    #assert(#typeof(aliasedHolder) == NativeNonNullHolder)
    #assert(#typeof(aliasedHolder.required) == *NativeNonNullItem)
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
    if nested.holder.required != ref first or nested.holder.optional != null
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
    if assume cast(s32, families.boxed) != 123 or families.reflectedType.name != "NativeNonNullItem"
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
    if pointerDefault.required != NATIVE_NONULL_POINTER_DEFAULT_TEXT.buffer or pointerDefault.required[0] != 'f'_u8
    {
        return false
    }
    if moveDefaultTarget.required != "explicit" or moveDefaultSource.required != "move-default"
    {
        return false
    }
    var defaultItem:     NativeNonNullStringDefault
    var defaultArray:    [2] NativeNonNullStringDefault
    let omittedDefaults = NativeNonNullDefaultContainer{}
    let partialDefaults: [2] NativeNonNullStringDefault = [NativeNonNullStringDefault{value: "explicit"}]

    if defaultItem.value != "fallback"
    {
        return false
    }
    if defaultArray[0].value != "fallback" or defaultArray[1].value != "fallback"
    {
        return false
    }
    if omittedDefaults.direct.value != "fallback" or omittedDefaults.array[0].value != "fallback"
    {
        return false
    }
    if omittedDefaults.array[1].value != "fallback" or omittedDefaults.aliased.value != "fallback"
    {
        return false
    }
    if partialDefaults[0].value != "explicit" or partialDefaults[1].value != "fallback"
    {
        return false
    }
    if NATIVE_NONULL_DEFAULT_CONTAINER.array[1].value != "fallback"
    {
        return false
    }
    if NATIVE_NONULL_PARTIAL_ARRAY[0].value != "explicit" or NATIVE_NONULL_PARTIAL_ARRAY[1].value != "fallback"
    {
        return false
    }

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
    var initializedPointer: *NativeNonNullItem = ref second
    var initializedHolder = NativeNonNullRequiredHolder{required: ref second}
    #assert(#typeof(initializedPointer) == *NativeNonNullItem)
    #assert(#typeof(initializedHolder.required) == *NativeNonNullItem)

    // Explicitly nullable pointers keep their null default during migration.
    var nullablePointer: maybe *NativeNonNullItem
    var legacyPointer:   maybe *NativeNonNullItem
    var legacyHolder:    struct {ptr: maybe *NativeNonNullItem}
    if nullablePointer != null or legacyPointer != null or legacyHolder.ptr != null
    {
        return false
    }

    return true
}

#test
{
    Swag.require(nativeNonNullConstruction())
}
