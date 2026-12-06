#global private

// Operator hooks receive a 'Swag.Operator' value, not a string. One hook covers a whole
// family, each spelling has its own member, and a misspelled member cannot compile.

struct Vec
{
    x, y: s32
}

impl Vec
{
    mtd const opBinary!{op: Swag.Operator}(other: Vec)->Vec
        where op == .Add or op == .Sub or op == .Mul or op == .BitXor or op == .Shl
    {
        #static switch op
        {
        case .Add:
            return Vec{.x + other.x, .y + other.y}
        case .Sub:
            return Vec{.x - other.x, .y - other.y}
        case .Mul:
            return Vec{.x * other.x, .y * other.y}
        case .BitXor:
            return Vec{.x ^ other.x, .y ^ other.y}
        case .Shl:
            return Vec{.x << other.x, .y << other.y}
        }
    }

    // Unary '-' arrives as 'Neg' and unary '+' as 'Pos', so neither collides with the
    // binary 'Sub' and 'Add' handled above.
    mtd const opUnary!{op: Swag.Operator}()->Vec
        where op == .Neg or op == .Pos or op == .BitNot
    {
        #static switch op
        {
        case .Neg:
            return Vec{-.x, -.y}
        case .Pos:
            return Vec{.x, .y}
        case .BitNot:
            return Vec{~.x, ~.y}
        }
    }

    mtd opAssign!{op: Swag.Operator}(other: Vec)
        where op == .AddAssign or op == .SubAssign or op == .ShrAssign
    {
        #static switch op
        {
        case .AddAssign:
            .x += other.x
            .y += other.y
        case .SubAssign:
            .x -= other.x
            .y -= other.y
        case .ShrAssign:
            .x >>= other.x
            .y >>= other.y
        }
    }
}

#test
{
    let a = Vec{6, 8}
    let b = Vec{2, 3}

    Swag.require((a + b).x == 8 and (a + b).y == 11)
    Swag.require((a - b).x == 4 and (a - b).y == 5)
    Swag.require((a * b).x == 12 and (a * b).y == 24)
    Swag.require((a ^ b).x == 4)
    Swag.require((a << b).x == 24)
}

// The same distinction holds at compile time.
#test
{
    const A = #run
    {
        let a = Vec{6, 8}
        let b = Vec{2, 3}
        return (a + b).x
    }

    #assert(A == 8)
}

#test
{
    let a = Vec{6, 8}

    // Unary minus is 'Neg', not 'Sub'.
    Swag.require((-a).x == -6 and (-a).y == -8)
    Swag.require((+a).x == 6)
    Swag.require((~a).x == ~6)
}

#test
{
    var v = Vec{10, 20}

    v += Vec{1, 2}
    Swag.require(v.x == 11 and v.y == 22)

    v -= Vec{1, 2}
    Swag.require(v.x == 10 and v.y == 20)

    v >>= Vec{1, 1}
    Swag.require(v.x == 5 and v.y == 10)
}

// 'op.symbol()' gives back the source spelling, and it folds at compile time.
#test
{
    #assert(Swag.Operator.Add.symbol() == "+")
    #assert(Swag.Operator.Sub.symbol() == "-")
    #assert(Swag.Operator.Neg.symbol() == "-")
    #assert(Swag.Operator.Pos.symbol() == "+")
    #assert(Swag.Operator.AddAssign.symbol() == "+=")
    #assert(Swag.Operator.ShlAssign.symbol() == "<<=")
    #assert(Swag.Operator.BitNot.symbol() == "~")
    #assert(Swag.Operator.Not.symbol() == "not")
}

// A commutative overload restricted to selected operators, using the enum shorthand for
// every argument of the variadic attribute.
struct Scaled
{
    value: s32
}

impl Scaled
{
    #[Swag.Commutative(.Add, .Mul)]
    mtd const opBinary!{op: Swag.Operator}(scalar: s32)->Scaled
        where op == .Add or op == .Mul or op == .Sub
    {
        #static switch op
        {
        case .Add:
            return Scaled{.value + scalar}
        case .Mul:
            return Scaled{.value * scalar}
        case .Sub:
            return Scaled{.value - scalar}
        }
    }
}

#test
{
    let s = Scaled{10}

    // Receiver on the left works for every implemented operator.
    Swag.require((s + 5).value == 15)
    Swag.require((s * 5).value == 50)
    Swag.require((s - 5).value == 5)

    // Receiver on the right only for the operators listed in 'Commutative'.
    Swag.require((5 + s).value == 15)
    Swag.require((5 * s).value == 50)
}
