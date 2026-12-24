#global private

struct JitConditionalNonNullItem
{
    value: u32
}

struct JitConditionalIndex!{T}
{
    values: [1] T
}

impl JitConditionalIndex
{
    #[Swag.Inline]
    mtd opIndexPtr(index: u64)->*T
    {
        return ref .values[index]
    }
}

func jitConditionalMaybe(p: *JitConditionalNonNullItem)->maybe *JitConditionalNonNullItem => p

func jitConditionalNonNullBranches(flag: bool)->bool
{
    var first   = JitConditionalNonNullItem{value: 11}
    var second  = JitConditionalNonNullItem{value: 22}
    var indexed = JitConditionalIndex!{*JitConditionalNonNullItem}{values: [ref first]}

    let legacy:   *JitConditionalNonNullItem       = ref first
    let nullable: maybe *JitConditionalNonNullItem = jitConditionalMaybe(ref first)
    let required: *JitConditionalNonNullItem       = ref second

    let indexedNullLast       = flag ? indexed[0] : null
    let indexedNullFirst      = flag ? null : indexed[0]
    let requiredNullLast      = flag ? required : null
    let requiredNullFirst     = flag ? null : required
    let legacyRequiredFirst   = flag ? legacy : required
    let legacyRequiredLast    = flag ? required : legacy
    let nullableRequiredFirst = flag ? nullable : required
    let nullableRequiredLast  = flag ? required : nullable
    let requiredOnly          = flag ? required : required

    #assert(#typeof(indexedNullLast) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(indexedNullFirst) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(requiredNullLast) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(requiredNullFirst) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(legacyRequiredFirst) == *JitConditionalNonNullItem)
    #assert(#typeof(legacyRequiredLast) == *JitConditionalNonNullItem)
    #assert(#typeof(nullableRequiredFirst) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(nullableRequiredLast) == maybe *JitConditionalNonNullItem)
    #assert(#typeof(requiredOnly) == *JitConditionalNonNullItem)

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
    Swag.require(jitConditionalNonNullBranches(true))
    Swag.require(jitConditionalNonNullBranches(false))
}
