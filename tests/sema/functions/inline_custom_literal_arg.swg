#global private

// A suffixed literal passed to an inlined function converts through the parameter type's
// 'opSetLiteral', as it does for an ordinary call.
struct InlineLiteralDuration { milliseconds: s32 }

impl InlineLiteralDuration
{
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSetLiteral!{suffix: string}(value: s32)
    {
        #assert(suffix == "ms")
        .milliseconds = value
    }
}

#[Swag.Inline]
func inlineLiteralMilliseconds(duration: InlineLiteralDuration)->s32 => duration.milliseconds

#[Swag.Inline]
func inlineLiteralCheck(duration: InlineLiteralDuration) => Swag.require(duration.milliseconds == 30)

#test
{
    Swag.require(inlineLiteralMilliseconds(30_ms) == 30)
    inlineLiteralCheck(30_ms)
}
