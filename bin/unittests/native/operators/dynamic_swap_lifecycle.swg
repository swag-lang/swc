#global private

struct DynamicSwapStorage
{
    buffer: maybe *s32
    value:  s32
}

impl DynamicSwapStorage
{
    mtd opPostMove()
    {
        if .buffer != null
        {
            .buffer = ref .value
        }
    }

    mtd opDrop()
    {
        Swag.assert(.buffer == null or .buffer == ref .value)
    }
}

#[Swag.Inline]
func dynamicSwapStorage!{T}(left, right: *T)
{
    var temporary: T
    temporary = #relocate deref left
    deref left    = #relocate deref right
    deref right   = #relocate temporary
}

#test
{
    var left  = DynamicSwapStorage{value: 17}
    var right = DynamicSwapStorage{value: 42}
    left.buffer  = ref left.value
    right.buffer = ref right.value
    dynamicSwapStorage(ref left, ref right)
    Swag.require(left.value == 42)
    Swag.require(right.value == 17)
    Swag.require(left.buffer == ref left.value)
    Swag.require(right.buffer == ref right.value)
}
