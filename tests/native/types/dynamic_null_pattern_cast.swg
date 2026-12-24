#global private

interface INullPatternCast {}
struct NullPatternCast {}
impl INullPatternCast for NullPatternCast {}

#test
{
    let missing: maybe INullPatternCast = null
    let castResult1 = catch cast(maybe *NullPatternCast, missing) orelse null
    Swag.require(castResult1 == null)
    let castResult2 = cast(maybe INullPatternCast, missing)
    Swag.require(castResult2 == null)
    let boxed: maybe any = null
    let castResult3      = catch cast(maybe *s32, boxed) orelse null
    Swag.require(castResult3 == null)
}
