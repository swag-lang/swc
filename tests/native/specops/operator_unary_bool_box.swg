#global private

// ============================================================================
// Generic bool box with ! unary op
// ============================================================================

struct BoolUnaryBox!{T}
{
    value: T
}

impl BoolUnaryBox
{
    func opUnary!{op: Swag.Operator}(const me)->BoolUnaryBox!{T}
        where op == .Not
    {
        return {value: not me.value}
    }
}

// Test: unary ! on BoolUnaryBox!{bool} (false -> true)
#test
{
    var value: BoolUnaryBox!{bool} = {value: false}
    let flipped = not value

    Swag.require(flipped.value)
}

// Test: unary ! on BoolUnaryBox!{bool} (true -> false)
#test
{
    var value: BoolUnaryBox!{bool} = {value: true}
    let flipped = not value

    Swag.require(not flipped.value)
}

// Test: double negation on BoolUnaryBox!{bool}
#test
{
    var value: BoolUnaryBox!{bool} = {value: true}
    let double_flip = not (not value)

    Swag.require(double_flip.value)
}
