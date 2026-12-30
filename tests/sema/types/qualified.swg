#global private

#[Swag.Strict]
alias QualifiedStrictPtr      = *s32

#[Swag.Strict]
alias QualifiedStrictSlice    = [..] s32

#[Swag.Strict]
alias QualifiedStrictString   = string

#[Swag.Strict]
alias QualifiedStrictCString  = cstring

#[Swag.Strict]
alias QualifiedStrictTypeInfo = typeinfo

var D0: maybe *const s32
var D1: maybe [..] const s32
var D2: maybe [*] const s32
var D3: [2] const s32

#assert(#typeof(D3) == #type [2] const s32)
#assert(#fullnameof(#type const QualifiedStrictPtr) == "*const s32")
#assert(#fullnameof(#type const QualifiedStrictSlice) == "[..] const s32")

func acceptConstAny(_: const any) {}
func widenConstAny(value: any)->const any => value

var E0:  maybe *s32
var E1:  maybe [..] s32
var E2:  maybe [*] s32
var E3:  maybe any
var E4:  maybe string
var E5:  maybe cstring
var E6:  maybe typeinfo = null
var E7:  maybe QualifiedStrictPtr
var E8:  maybe QualifiedStrictSlice
var E9:  maybe QualifiedStrictString
var E10: maybe QualifiedStrictCString
var E11: maybe QualifiedStrictTypeInfo = null

#assert(#typeof(E6) == maybe typeinfo)
#assert(#typeof(E7) == maybe *s32)
#assert(#typeof(E8) == maybe [..] s32)
#assert(#typeof(E9) == maybe string)
#assert(#typeof(E10) == maybe cstring)
#assert(#typeof(E11) == maybe typeinfo)

func widenNullablePointer(value: *s32)->maybe *s32          => value
func widenNullableString(value: string)->maybe string       => value
func widenNullableSlice(value: [..] s32)->maybe [..] s32    => value
func widenNullableAny(value: any)->maybe any                => value
func widenNullableCString(value: cstring)->maybe cstring    => value
func widenNullableTypeInfo(value: typeinfo)->maybe typeinfo => value

func acceptNullablePointer(_: maybe *s32) {}
func acceptNullableString(_: maybe string) {}
func acceptNullableSlice(_: maybe [..] s32) {}
func acceptNullableAny(_: maybe any) {}
func acceptNullableCString(_: maybe cstring) {}
func acceptNullableTypeInfo(_: maybe typeinfo) {}

func semaTest001()
{
    var storage:           s32        = 7
    let ptr:               *s32       = ref storage
    var nullablePtr:       maybe *s32 = ptr
    var nullableStrictPtr: maybe QualifiedStrictPtr = cast(QualifiedStrictPtr, ptr)
    let widenedPtr:        maybe *s32 = widenNullablePointer(ptr)
    acceptNullablePointer(ptr)
    acceptNullablePointer(widenedPtr)

    let text:               string       = "abc"
    let nullableText:       maybe string = text
    var nullableStrictText: maybe QualifiedStrictString = cast(QualifiedStrictString, text)
    let widenedText:        maybe string = widenNullableString(text)
    acceptNullableString(text)
    acceptNullableString(widenedText)

    var values:              [3] s32        = [1, 2, 3]
    let slice:               [..] s32       = values
    var nullableSlice:       maybe [..] s32 = slice
    var nullableStrictSlice: maybe QualifiedStrictSlice = cast(QualifiedStrictSlice, slice)
    let widenedSlice:        maybe [..] s32 = widenNullableSlice(slice)
    acceptNullableSlice(slice)
    acceptNullableSlice(widenedSlice)

    let boxed:           any       = 123
    let nullableAny:     maybe any = boxed
    let widenedAny:      maybe any = widenNullableAny(boxed)
    let constAny:        const any = boxed
    let widenedConstAny: const any = widenConstAny(boxed)
    acceptNullableAny(boxed)
    acceptNullableAny(widenedAny)
    acceptConstAny(boxed)
    acceptConstAny(widenedConstAny)
    #assert(#typeof(constAny) == const any)

    var cstrData:           [4] u8        = ['a'_u8, 'b'_u8, 'c'_u8, 0]
    let cstr:               cstring       = cast(cstring, ref cstrData[0])
    var nullableCstr:       maybe cstring = cstr
    var nullableStrictCstr: maybe QualifiedStrictCString = cast(QualifiedStrictCString, cstr)
    let widenedCstr:        maybe cstring = widenNullableCString(cstr)
    acceptNullableCString(cstr)
    acceptNullableCString(widenedCstr)

    let info:               typeinfo       = s32
    let nullableInfo:       maybe typeinfo = info
    var nullableStrictInfo: maybe QualifiedStrictTypeInfo = cast(QualifiedStrictTypeInfo, info)
    let widenedInfo:        maybe typeinfo = widenNullableTypeInfo(info)
    acceptNullableTypeInfo(info)
    acceptNullableTypeInfo(widenedInfo)

    Swag.assert(nullablePtr == ptr)
    Swag.assert(nullableStrictPtr == ptr)
    Swag.assert(nullableText == text)
    Swag.assert(text == nullableText)
    Swag.assert(nullableText != null)
    Swag.assert(nullableStrictText != null)
    Swag.assert(nullableText.count == text.count)
    Swag.assert(nullableSlice.count == 3)
    Swag.assert(nullableStrictSlice.count == 3)
    Swag.assert(nullableAny != null)
    Swag.assert(nullableCstr != null)
    Swag.assert(nullableStrictCstr != null)
    Swag.assert(nullableCstr.count == 3)
    Swag.assert(nullableInfo == s32)
    Swag.assert(nullableStrictInfo == s32)

    // The '?' qualifiers above are real: null flows into every widened local.
    nullablePtr         = null
    nullableStrictPtr   = null
    nullableCstr        = null
    nullableStrictCstr  = null
    nullableStrictText  = null
    nullableSlice       = null
    nullableStrictSlice = null
    nullableStrictInfo  = null
}

namespace NS {}
