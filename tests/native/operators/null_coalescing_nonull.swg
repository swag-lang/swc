#global private

struct NativeOrelseNonNullItem
{
    value: u32
}

#[Swag.Strict]
alias NativeOrelseNullablePointerAlias = maybe *NativeOrelseNonNullItem

func nativeOrelseMaybe(p: *NativeOrelseNonNullItem)->maybe *NativeOrelseNonNullItem => p

func nativeOrelseNonNullBranches()->bool
{
    var primaryItem                                     = NativeOrelseNonNullItem{value: 11}
    var fallbackItem                                    = NativeOrelseNonNullItem{value: 22}
    var nullPointer:     maybe *NativeOrelseNonNullItem = null
    var presentPointer:  maybe *NativeOrelseNonNullItem = nativeOrelseMaybe(ref primaryItem)
    let fallbackPointer: *NativeOrelseNonNullItem       = ref fallbackItem
    let selectedPointerFallback                         = nullPointer orelse fallbackPointer
    let selectedPointerPrimary                          = presentPointer orelse fallbackPointer
    let aliasNullPointer                                = cast(NativeOrelseNullablePointerAlias, nullPointer)
    let aliasPresentPointer                             = cast(NativeOrelseNullablePointerAlias, presentPointer)
    let selectedAliasFallback                           = aliasNullPointer orelse fallbackPointer
    let selectedAliasPrimary                            = aliasPresentPointer orelse fallbackPointer

    #assert(#typeof(selectedPointerFallback) == *NativeOrelseNonNullItem)
    #assert(#typeof(selectedPointerPrimary) == *NativeOrelseNonNullItem)
    #assert(#typeof(selectedAliasFallback) == *NativeOrelseNonNullItem)
    #assert(#typeof(selectedAliasPrimary) == *NativeOrelseNonNullItem)
    if selectedPointerFallback != ref fallbackItem or selectedPointerPrimary != ref primaryItem
    {
        return false
    }
    if selectedAliasFallback != ref fallbackItem or selectedAliasPrimary != ref primaryItem
    {
        return false
    }

    var primaryValues:  [2] u32        = [31, 32]
    var fallbackValues: [2] u32        = [41, 42]
    var nullSlice:      maybe [..] u32 = null
    var presentSlice:   maybe [..] u32 = primaryValues
    let fallbackSlice:  [..] u32       = fallbackValues
    let selectedSliceFallback          = nullSlice orelse fallbackSlice
    let selectedSlicePrimary           = presentSlice orelse fallbackSlice

    #assert(#typeof(selectedSliceFallback) == #type [..] u32)
    #assert(#typeof(selectedSlicePrimary) == #type [..] u32)
    if selectedSliceFallback.count != 2 or
       selectedSliceFallback[0] != 41 or
       selectedSliceFallback[1] != 42
    {
        return false
    }
    if selectedSlicePrimary.count != 2 or
       selectedSlicePrimary[0] != 31 or
       selectedSlicePrimary[1] != 32
    {
        return false
    }

    var nullAny:     maybe any = null
    var presentAny:  maybe any = 51_u32
    let fallbackAny: any       = 61_u32
    let selectedAnyFallback    = nullAny orelse fallbackAny
    let selectedAnyPrimary     = presentAny orelse fallbackAny

    #assert(#typeof(selectedAnyFallback) == any)
    #assert(#typeof(selectedAnyPrimary) == any)
    if assume cast(u32, selectedAnyFallback) != 61 or assume cast(u32, selectedAnyPrimary) != 51
    {
        return false
    }

    var nullType:     maybe typeinfo = null
    var presentType:  maybe typeinfo = s32
    let fallbackType: typeinfo       = u64
    let selectedTypeFallback         = nullType orelse fallbackType
    let selectedTypePrimary          = presentType orelse fallbackType

    #assert(#typeof(selectedTypeFallback) == typeinfo)
    #assert(#typeof(selectedTypePrimary) == typeinfo)
    return selectedTypeFallback == u64 and selectedTypePrimary == s32
}

#test
{
    Swag.require(nativeOrelseNonNullBranches())
}
