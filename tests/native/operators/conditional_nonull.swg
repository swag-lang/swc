#global private

struct NativeConditionalNonNullItem
{
    value: u32
}

struct NativeConditionalIndex!{T}
{
    values: [1] T
}

impl NativeConditionalIndex
{
    #[Swag.Inline]
    mtd opIndexPtr(index: u64)->*T
    {
        return ref .values[index]
    }
}

func nativeConditionalMaybe(p: *NativeConditionalNonNullItem)->maybe *NativeConditionalNonNullItem => p

func nativeConditionalNonNullBranches(flag: bool)->bool
{
    var first   = NativeConditionalNonNullItem{value: 11}
    var second  = NativeConditionalNonNullItem{value: 22}
    var indexed = NativeConditionalIndex!{*NativeConditionalNonNullItem}{values: [ref first]}

    let legacy:   *NativeConditionalNonNullItem       = ref first
    let nullable: maybe *NativeConditionalNonNullItem = nativeConditionalMaybe(ref first)
    let required: *NativeConditionalNonNullItem       = ref second

    let indexedNullLast       = flag ? indexed[0] : null
    let indexedNullFirst      = flag ? null : indexed[0]
    let requiredNullLast      = flag ? required : null
    let requiredNullFirst     = flag ? null : required
    let legacyRequiredFirst   = flag ? legacy : required
    let legacyRequiredLast    = flag ? required : legacy
    let nullableRequiredFirst = flag ? nullable : required
    let nullableRequiredLast  = flag ? required : nullable
    let requiredOnly          = flag ? required : required

    #assert(#typeof(indexedNullLast) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(indexedNullFirst) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(requiredNullLast) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(requiredNullFirst) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(legacyRequiredFirst) == *NativeConditionalNonNullItem)
    #assert(#typeof(legacyRequiredLast) == *NativeConditionalNonNullItem)
    #assert(#typeof(nullableRequiredFirst) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(nullableRequiredLast) == maybe *NativeConditionalNonNullItem)
    #assert(#typeof(requiredOnly) == *NativeConditionalNonNullItem)

    if flag
    {
        return indexedNullLast == ref first and
               indexedNullFirst == null and
               requiredNullLast == ref second and
               requiredNullFirst == null and
               legacyRequiredFirst == ref first and
               legacyRequiredLast == ref second and
               nullableRequiredFirst == ref first and
               nullableRequiredLast == ref second and
               requiredOnly == ref second
    }

    return indexedNullLast == null and
           indexedNullFirst == ref first and
           requiredNullLast == null and
           requiredNullFirst == ref second and
           legacyRequiredFirst == ref second and
           legacyRequiredLast == ref first and
           nullableRequiredFirst == ref second and
           nullableRequiredLast == ref first and
           requiredOnly == ref second
}

#test
{
    Swag.require(nativeConditionalNonNullBranches(true))
    Swag.require(nativeConditionalNonNullBranches(false))
}
