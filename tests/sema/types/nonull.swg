#global private

struct SemaNonNullItem
{
    value: s32
}

struct SemaNonNullLegacyOpCastBox {}

impl SemaNonNullLegacyOpCastBox
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd const opCast()->string => "legacy-op-cast"
}

struct SemaNonNullRequiredOpCastBox {}

impl SemaNonNullRequiredOpCastBox
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd const opCast()->string => "required-op-cast"
}

alias SemaNonNullPointerAlias = *SemaNonNullItem
alias SemaConstPointerAlias   = *const SemaNonNullItem

const SEMA_NONULL_POINTER_DEFAULT_TEXT = "fallback"

const SEMA_NONULL_NULL_VALUE_POINTER: maybe *void    = null
const SEMA_NONULL_PRESENT_VALUE_POINTER              = cast(*void, 1_u64)
const SEMA_NONULL_NULL_BLOCK_POINTER: maybe [*] void = null
const SEMA_NONULL_PRESENT_BLOCK_POINTER              = cast([*] void, 1_u64)

#assert(SEMA_NONULL_NULL_VALUE_POINTER < SEMA_NONULL_PRESENT_VALUE_POINTER)
#assert(SEMA_NONULL_NULL_VALUE_POINTER <= SEMA_NONULL_PRESENT_VALUE_POINTER)
#assert(SEMA_NONULL_PRESENT_VALUE_POINTER > SEMA_NONULL_NULL_VALUE_POINTER)
#assert(SEMA_NONULL_PRESENT_VALUE_POINTER >= SEMA_NONULL_NULL_VALUE_POINTER)
#assert((SEMA_NONULL_NULL_VALUE_POINTER <=> SEMA_NONULL_PRESENT_VALUE_POINTER) == -1)
#assert((SEMA_NONULL_PRESENT_VALUE_POINTER <=> SEMA_NONULL_NULL_VALUE_POINTER) == 1)
#assert(SEMA_NONULL_NULL_BLOCK_POINTER < SEMA_NONULL_PRESENT_BLOCK_POINTER)
#assert((SEMA_NONULL_NULL_BLOCK_POINTER <=> SEMA_NONULL_PRESENT_BLOCK_POINTER) == -1)

struct SemaNonNullStringDefault
{
    value: string = "fallback"
}

struct SemaNonNullGenericBox!{T}
{
    value: T
}

alias SemaNonNullStringDefaultAlias = SemaNonNullStringDefault

struct SemaNonNullDefaultContainer
{
    direct:  SemaNonNullStringDefault
    array:   [2] SemaNonNullStringDefault
    aliased: SemaNonNullStringDefaultAlias
}

const SEMA_NONULL_DEFAULT_CONTAINER: SemaNonNullDefaultContainer  = SemaNonNullDefaultContainer{}
const SEMA_NONULL_PARTIAL_ARRAY:     [2] SemaNonNullStringDefault = [SemaNonNullStringDefault{value: "explicit"}]

#assert(SEMA_NONULL_DEFAULT_CONTAINER.direct.value == "fallback")
#assert(SEMA_NONULL_DEFAULT_CONTAINER.array[0].value == "fallback")
#assert(SEMA_NONULL_DEFAULT_CONTAINER.array[1].value == "fallback")
#assert(SEMA_NONULL_DEFAULT_CONTAINER.aliased.value == "fallback")
#assert(SEMA_NONULL_PARTIAL_ARRAY[0].value == "explicit")
#assert(SEMA_NONULL_PARTIAL_ARRAY[1].value == "fallback")

struct SemaNonNullHolder
{
    required: *SemaNonNullItem
    optional: maybe *SemaNonNullItem
    legacy:   maybe *SemaNonNullItem
    count:    s32 = 7
}

alias SemaNonNullHolderAlias = SemaNonNullHolder

struct SemaNonNullPointerDefault
{
    required: [*] const u8 = SEMA_NONULL_POINTER_DEFAULT_TEXT.buffer
}

struct SemaNonNullMoveDefault
{
    required: string = "move-default"
}

impl SemaNonNullMoveDefault
{
    mtd opDrop() {}
}

struct SemaNonNullRequiredHolder
{
    required: *SemaNonNullItem
}

struct SemaNonNullBlockHolder
{
    required: [*] SemaNonNullItem
}

struct SemaNonNullFamilies
{
    valuePointer:  *SemaNonNullItem
    blockPointer:  [*] SemaNonNullItem
    slice:         [..] SemaNonNullItem
    text:          string
    ctext:         cstring
    boxed:         any
    reflectedType: typeinfo
}

struct SemaNonNullNested
{
    holder: SemaNonNullHolder
}

struct SemaNonNullCompleteSet
{
    required: *SemaNonNullItem
}

impl SemaNonNullCompleteSet
{
    mtd opSet(value: *SemaNonNullItem)
    {
        .required = value
    }
}

func acceptSemaNonNullHolder(_: SemaNonNullHolder) {}

func migrateSemaLegacyPointer(value: *SemaNonNullItem)->*SemaNonNullItem => value

func semaNonNullConstruction()
{
    var first  = SemaNonNullItem{value: 11}
    var second = SemaNonNullItem{value: 22}
    var blockStorage:   [2] SemaNonNullItem = [SemaNonNullItem{value: 31}, SemaNonNullItem{value: 32}]
    var cstringStorage: [4] u8 = ['a'_u8, 'b'_u8, 'c'_u8, 0]

    let direct:                *SemaNonNullItem              = ref first
    let readOnly:              *const SemaNonNullItem        = ref first
    let block:                 [*] SemaNonNullItem           = cast([*] SemaNonNullItem, ref blockStorage[0])
    let slice:                 [..] SemaNonNullItem          = blockStorage
    let text:                  string                        = "nonull"
    let ctext:                 cstring                       = cast(cstring, ref cstringStorage[0])
    let boxed:                 any                           = 123
    let reflectedType:         typeinfo                      = SemaNonNullItem
    let legacyOpCast:          string                        = SemaNonNullLegacyOpCastBox{}
    let widenedRequiredOpCast: maybe string                  = SemaNonNullRequiredOpCastBox{}
    let aliasReadOnly:         const SemaNonNullPointerAlias = ref first
    let aliasRequired:         SemaConstPointerAlias         = ref first
    #assert(#typeof(direct) == *SemaNonNullItem)
    #assert(#typeof(readOnly) == *const SemaNonNullItem)
    #assert(#typeof(block) == #type [*] SemaNonNullItem)
    #assert(#typeof(slice) == #type [..] SemaNonNullItem)
    #assert(#typeof(text) == string)
    #assert(#typeof(ctext) == cstring)
    #assert(#typeof(boxed) == any)
    #assert(#typeof(reflectedType) == typeinfo)
    #assert(#typeof(legacyOpCast) == string)
    #assert(#typeof(widenedRequiredOpCast) == maybe string)
    #assert(#typeof(aliasReadOnly) == *const SemaNonNullItem)
    #assert(#typeof(aliasRequired) == *const SemaNonNullItem)

    var defaultItem: SemaNonNullStringDefault
    discard defaultItem
    var defaultArray: [2] SemaNonNullStringDefault
    discard defaultArray
    let omittedDefaults = SemaNonNullDefaultContainer{}
    discard omittedDefaults
    let partialDefaults: [2] SemaNonNullStringDefault = [SemaNonNullStringDefault{value: "explicit"}]
    discard partialDefaults

    // A bare (non-null) pointer can widen to '?'.
    let legacySource: *SemaNonNullItem       = ref first
    let migrated:     *SemaNonNullItem       = migrateSemaLegacyPointer(legacySource)
    var widened:      maybe *SemaNonNullItem = migrated
    widened = null     // the qualifier is real: null flows into it below
    widened = migrated
    let completeSet = cast(SemaNonNullCompleteSet, ref first)
    let genericRequired: SemaNonNullGenericBox!{*SemaNonNullItem} = {value: ref first}
    var genericDefault:  SemaNonNullGenericBox!{SemaNonNullStringDefault}
    #assert(#typeof(migrated) == *SemaNonNullItem)
    #assert(#typeof(widened) == maybe *SemaNonNullItem)
    #assert(#typeof(completeSet.required) == *SemaNonNullItem)
    #assert(#typeof(genericRequired.value) == *SemaNonNullItem)
    #assert(#typeof(genericDefault.value) == SemaNonNullStringDefault)

    let holder                            = SemaNonNullHolder{required: ref first}
    var moveSource                        = SemaNonNullHolder{required: ref first}
    let moveTarget                        = #move moveSource
    let blockHolder                       = SemaNonNullBlockHolder{required: block}
    let contextual: SemaNonNullHolder     = SemaNonNullHolder{required: ref second, count: 9}
    let nested                            = SemaNonNullNested{holder: SemaNonNullHolder{required: ref first}}
    let array:      [2] SemaNonNullHolder = [
        SemaNonNullHolder{required: ref first},
        SemaNonNullHolder{required: ref second, count: 8}
        ]
    let pointerArray:  [2] *SemaNonNullItem   = [ref first, ref second]
    let aliasedHolder: SemaNonNullHolderAlias = {required: ref first}
    let pointerDefault                        = SemaNonNullPointerDefault{}
    var moveDefaultSource                     = SemaNonNullMoveDefault{required: "explicit"}
    let moveDefaultTarget                     = #move moveDefaultSource
    let families                              = SemaNonNullFamilies{
        valuePointer: direct,
        blockPointer: block,
        slice: slice,
        text: text,
        ctext: ctext,
        boxed: boxed,
        reflectedType: reflectedType
        }

    let nullableValuePointer:      maybe *SemaNonNullItem     = null
    let nullableBlockPointer:      maybe [*] SemaNonNullItem  = null
    let nullableSlice:             maybe [..] SemaNonNullItem = null
    let nullableString:            maybe string               = null
    let nullableCString:           maybe cstring              = null
    let nullableTypeInfo:          maybe typeinfo             = null
    let boxedNullableValuePointer: any                        = nullableValuePointer
    let boxedNullableBlockPointer: any                        = nullableBlockPointer
    let boxedNullableSlice:        any                        = nullableSlice
    let boxedNullableString:       any                        = nullableString
    let boxedNullableCString:      any                        = nullableCString
    let boxedNullableTypeInfo:     any                        = nullableTypeInfo

    #assert(boxedNullableValuePointer != null)
    #assert(boxedNullableBlockPointer != null)
    #assert(boxedNullableSlice != null)
    #assert(boxedNullableString != null)
    #assert(boxedNullableCString != null)
    #assert(boxedNullableTypeInfo != null)

    acceptSemaNonNullHolder({required: ref first})

    var mutable = holder
    Swag.init(mutable)(ref second)

    // Non-null values are initialized explicitly; no uninitialized escape exists.
    var initializedPointer: *SemaNonNullItem = ref second
    discard initializedPointer
    var initializedHolder = SemaNonNullRequiredHolder{required: ref second}
    discard initializedHolder

    // Explicitly nullable pointers retain their default.
    var nullableDefault: maybe *SemaNonNullItem
    var legacyDefault:   maybe *SemaNonNullItem
    var legacyHolder:    struct {ptr: maybe *SemaNonNullItem}

    #assert(#typeof(holder.required) == *SemaNonNullItem)
    #assert(#typeof(moveTarget.required) == *SemaNonNullItem)
    #assert(#typeof(blockHolder.required) == #type [*] SemaNonNullItem)
    #assert(#typeof(holder.optional) == maybe *SemaNonNullItem)
    #assert(#typeof(holder.legacy) == maybe *SemaNonNullItem)
    #assert(#typeof(contextual.required) == *SemaNonNullItem)
    #assert(#typeof(nested.holder.required) == *SemaNonNullItem)
    #assert(#typeof(array[0].required) == *SemaNonNullItem)
    #assert(#typeof(pointerArray[0]) == *SemaNonNullItem)
    #assert(#typeof(aliasedHolder) == SemaNonNullHolder)
    #assert(#typeof(aliasedHolder.required) == *SemaNonNullItem)
    #assert(#typeof(pointerDefault.required) == #type [*] const u8)
    #assert(#typeof(moveDefaultSource.required) == string)
    #assert(#typeof(moveDefaultTarget.required) == string)
    #assert(#typeof(families.valuePointer) == *SemaNonNullItem)
    #assert(#typeof(families.blockPointer) == #type [*] SemaNonNullItem)
    #assert(#typeof(families.slice) == #type [..] SemaNonNullItem)
    #assert(#typeof(families.text) == string)
    #assert(#typeof(families.ctext) == cstring)
    #assert(#typeof(families.boxed) == any)
    #assert(#typeof(families.reflectedType) == typeinfo)
    #assert(#typeof(mutable.required) == *SemaNonNullItem)
    #assert(#typeof(nullableDefault) == maybe *SemaNonNullItem)
    #assert(#typeof(legacyDefault) == maybe *SemaNonNullItem)
    #assert(#typeof(legacyHolder.ptr) == maybe *SemaNonNullItem)
}
