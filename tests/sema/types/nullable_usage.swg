#global private

// Nullable VALUES are enforced at the use site: dereferencing, indexing, member
// access and calls through a still-nullable value are compile-time errors. Three
// sanctioned routes discharge the proof:
// - a dominating null test (flow narrowing);
// - an explicit '!' assertion (runtime-checked in safety builds);
// - a '?.' guarded access, optionally closed by an 'orelse' fallback.
// The TYPE boundary is unchanged: a '? T' never converts implicitly to 'T'.

struct NullableUsageItem
{
    value: s32
}

interface INullableUsage
{
    mtd get()->s32
}

var g_nullableUsageStorage: s32

// Narrowing: the null test dominates the dereference.
func nullableUsageLocalDeref(use: bool)->s32
{
    var p: maybe *s32
    if use
    {
        p = ref g_nullableUsageStorage
    }
    if p == null
    {
        return 0
    }
    return deref p
}

func nullableUsageLocalIndex(count: u64)->s32
{
    var block: maybe [*] s32
    if count
    {
        block = cast(maybe [*] s32, ref g_nullableUsageStorage)
    }
    if block == null
    {
        return 0
    }
    return block[0]
}

// Crossing the type boundary requires the same control-flow proof...
func nullableUsageRefined(value: maybe *NullableUsageItem, block: maybe [*] s32, callback: maybe func()->s32)->s32
{
    if value == null or block == null or callback == null
    {
        return 0
    }

    return value.value + block[0] + callback()
}

// ...or an explicit '!' assertion.
func nullableUsageAsserted(value: maybe *NullableUsageItem)->s32
{
    return value!.value
}

// ...or a '?.' guarded access.
func nullableUsageOptional(value: maybe *NullableUsageItem)->s32
{
    return value?.value orelse 0
}

// A conditional branch inherits the matching truth of its condition.
func nullableUsageConditionalDeref(value: maybe *s32)->s32
{
    return value != null ? deref value : 0
}
