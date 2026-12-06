#global private

var InlineContextualTypeSize: u64

func recordInlineContextualType!{T}(value: T)
{
    InlineContextualTypeSize += #sizeof(T)
}

#[Swag.Inline]
func forwardInlineByte(value: u8)
{
    recordInlineContextualType(value)
}

#test
{
    InlineContextualTypeSize = 0
    forwardInlineByte(0)
    Swag.require(InlineContextualTypeSize == 1)
}
