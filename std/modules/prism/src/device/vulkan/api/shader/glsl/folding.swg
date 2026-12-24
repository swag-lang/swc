#global internal
#global namespace Vulkan.Shader.Glsl

// Every configuration gives the same constants, and an operation can fold to a NaN.
#global #[Swag.StrictFloat, Swag.Safety(.NaN, false)]

using Core

// The components of a constant scalar, vector or matrix while an operator folds it.
//
// Floats of every width are f64 until the constant is written to the SPIR-V, as in glslang: a
// chain of folded operations rounds once. Integers are extended to 64 bits by their sign.
struct Folded
{
    scalar:  Scalar
    rows:    u32 = 1
    columns: u32 = 1
    bits:    [16] u64     // Column by column.
}

impl Folded
{
    #[Swag.Inline]
    {
        mtd const count()->u32 => .rows * .columns
        mtd const f64At(index: u32)->f64 => cast #bit (f64, .bits[index])
        mtd setF64(index: u32, value: f64) { .bits[index] = cast #bit (u64, value); }

        // Returns the place of component `index`; a scalar repeats itself in a vector.
        mtd const wrapped(index: u32)->u32 => .rows * .columns == 1 ? 0 : index
    }
}

// Returns the bits of an integer cut to its width, then extended by its sign.
#[Swag.Inline]
func foldInteger(scalar: Scalar, bits: u64)->u64
{
    let unused = 64 - scalarBits(scalar)
    let top    = bits << unused
    return isSigned(scalar) ? cast #bit (u64, cast #bit (s64, top) >> unused) : top >> unused
}

// Converts one folded component to another scalar type.
func foldConversion(bits: u64, from, target: Scalar)->u64
{
    if target == .Bool
    {
        let isZero = isFloating(from) ? cast #bit (f64, bits) == 0 : bits == 0
        return isZero ? 0 : 1
    }

    if isFloating(from)
    {
        return isFloating(target) ? bits : foldInteger(target, floatToInteger(cast #bit (f64, bits), target))
    }

    if isFloating(target)
    {
        let value = isSigned(from) ? cast(f64, cast #bit (s64, bits)) : cast(f64, bits)
        return cast #bit (u64, value)
    }

    return foldInteger(target, bits)
}

// Truncates a float the way the processor does: what does not fit gives the lowest integer.
private func floatToInteger(value: f64, target: Scalar)->u64
{
    const Limit  = 9223372036854775808.0_f64
    const Lowest = 0x8000_0000_0000_0000_u64

    let isNarrow = scalarBits(target) <= 32 and isSigned(target)
    if isNarrow and not (value > -2147483649.0 and value < 2147483648.0)
    {
        return 0x8000_0000
    }

    if target == .UInt64 and value >= Limit
    {
        return value < Limit * 2 ? cast #bit (u64, cast(s64, value - Limit)) ^ Lowest : 0
    }

    return value >= -Limit and value < Limit ? cast #bit (u64, cast(s64, value)) : Lowest
}

impl ConstantTable
{
    // Returns whether a constant has a value the compiler knows, not one a pipeline can specialize.
    mtd const isKnown(id: Ref)->bool
    {
        return isConstant(id) and .get(id).kind < ConstantKind.Undefined
    }
}

impl Body
{
    // Returns whether an operand is a constant the compiler knows.
    #[Swag.Inline]
    mtd const isKnown(operand: Operand)->bool
    {
        return operand.kind == .Value and .constants.isKnown(operand.id)
    }

    // Returns constituent `index` of a constant composite of `type`.
    mtd constantPart(id: Ref, type: TypeId, index: u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        if .constants.get(id).kind == .Null
        {
            return .constants.zero(.partType(type, index))
        }

        return .constants.part(id, index)
    }

    // Reads the components of a known numeric constant.
    mtd const readConstant(id: Ref, result: *Folded)
    {
        let constant = .constants.get(id)
        let type     = constant.type
        result.scalar  = scalarOf(type)
        result.rows    = rowsOf(type)
        result.columns = columnsOf(type)

        if constant.kind == .Scalar
        {
            result.bits[0] = .readScalar(constant)
            return
        }

        if constant.kind == .Null
        {
            Swag.init(ref result.bits)
            return
        }

        for i in constant.count
        {
            let part = .constants.part(id, i)
            if result.columns == 1
            {
                result.bits[i] = .readScalar(.constants.get(part))
                continue
            }

            // A column is a vector, or null.
            for row in result.rows
            {
                let isNull = .constants.get(part).kind == .Null
                let place  = i * result.rows + row
                result.bits[place] = isNull ? 0 : .readScalar(.constants.get(.constants.part(part, row)))
            }
        }
    }

    private mtd const readScalar(constant: *const Constant)->u64
    {
        if constant.kind == .Null
        {
            return 0
        }

        let bits   = Math.make64(constant.high, constant.low)
        let scalar = scalarOf(constant.type)
        return isFloating(scalar) or scalarBits(scalar) == 64 ? bits : foldInteger(scalar, bits)
    }

    // Returns the constant of `type` with these components.
    mtd writeConstant(type: TypeId, value: Folded)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        if value.count() == 1
        {
            return .writeScalar(type, value.bits[0])
        }

        let component = TypeTable.scalarType(value.scalar)
        let column    = TypeTable.vectorType(value.scalar, value.rows)
        var columns: [4] Ref
        for i in value.columns
        {
            var parts: [4] Ref
            for row in value.rows
            {
                parts[row] = .writeScalar(component, value.bits[i * value.rows + row])
            }

            columns[i] = .constants.composite(column, parts[0 until value.rows])
        }

        return value.columns == 1 ? columns[0] : .constants.composite(type, columns[0 until value.columns])
    }

    // Returns the scalar constant of these bits: an f64 for every float type.
    mtd writeScalar(type: TypeId, bits: u64)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        let low    = cast #wrap (u32, bits)
        let scalar = scalarOf(type)
        let isWide = isFloating(scalar) or scalarBits(scalar) == 64
        return .constants.scalar(type, low, isWide ? cast(u32, bits >> 32) : 0)
    }

    // Applies a binary operator to two known constants whose types were made to agree.
    mtd foldBinary(op: TokenKind, type: TypeId, left, right: Ref)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        var a, b: Folded
        .readConstant(left, ref a)
        .readConstant(right, ref b)

        if op == .Star and (a.columns > 1 or b.columns > 1) and a.count() > 1 and b.count() > 1
        {
            return .writeConstant(type, foldProduct(a, b))
        }

        with var result: Folded
        {
            .scalar  = scalarOf(type)
            .rows    = rowsOf(type)
            .columns = columnsOf(type)
        }

        for i in result.count()
        {
            let x = a.bits[a.wrapped(i)]
            let y = b.bits[b.wrapped(i)]
            result.bits[i] = isFloating(a.scalar)
                             ? foldFloat(op, cast #bit (f64, x), cast #bit (f64, y))
                             : foldIntegers(op, a.scalar, x, y)
        }

        return .writeConstant(type, result)
    }

    // Applies `-`, `~` or `!` to a known constant.
    mtd foldUnary(op: TokenKind, type: TypeId, id: Ref)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        var value: Folded
        .readConstant(id, ref value)
        for i in value.count()
        {
            let bits = value.bits[i]
            switch op
            {
            case .Bang:
                value.bits[i] = bits ^ 1

            case .Tilde:
                value.bits[i] = foldInteger(value.scalar, ~bits)

            default:
                value.bits[i] = isFloating(value.scalar)
                                ? cast #bit (u64, -cast #bit (f64, bits))
                                : foldInteger(value.scalar, 0_u64 - #wrap bits)
            }
        }

        return .writeConstant(type, value)
    }

    // Converts a known constant to `type`, of the same shape.
    mtd foldTo(type: TypeId, id: Ref)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        var value: Folded
        .readConstant(id, ref value)
        let from = value.scalar
        value.scalar = scalarOf(type)
        for i in value.count()
        {
            value.bits[i] = foldConversion(value.bits[i], from, value.scalar)
        }

        return .writeConstant(type, value)
    }

    // Returns whether two known constants of one type are equal, the way `==` compares them.
    mtd constantsEqual(type: TypeId, left, right: Ref)->bool
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        if isNumeric(type)
        {
            var a, b: Folded
            .readConstant(left, ref a)
            .readConstant(right, ref b)
            for i in a.count()
            {
                let isEqual = isFloating(a.scalar) ? a.f64At(i) == b.f64At(i) : a.bits[i] == b.bits[i]
                if not isEqual
                {
                    return false
                }
            }

            return true
        }

        for i in .partCount(type)
        {
            let part = .partType(type, i)
            if not .constantsEqual(part, .constantPart(left, type, i), .constantPart(right, type, i))
            {
                return false
            }
        }

        return true
    }
}

private func foldFloat(op: TokenKind, x, y: f64)->u64
{
    #[Swag.Inline]
    func number(value: f64)->u64 => cast #bit (u64, value)

    #[Swag.Inline]
    func truth(value: bool)->u64 => value ? 1 : 0

    const Infinity = 0x7FF0_0000_0000_0000_u64
    const Quiet    = 0x7FF8_0000_0000_0000_u64
    const Sign     = 0x8000_0000_0000_0000_u64

    switch op
    {
    case .Plus:
        return number(x + y)

    case .Minus:
        return number(x - y)

    case .Star:
        return number(x * y)

    case .Less:
        return truth(x < y)

    case .Greater:
        return truth(x > y)

    case .LessEqual:
        return truth(x <= y)

    case .GreaterEqual:
        return truth(x >= y)

    case .EqualEqual:
        return truth(x == y)

    case .BangEqual:
        return truth(x != y)

    default:
        if y != 0
        {
            return number(x / y)
        }

        return x > 0 ? Infinity : x < 0 ? Infinity | Sign : Quiet
    }
}

private func foldIntegers(op: TokenKind, scalar: Scalar, x, y: u64)->u64
{
    #[Swag.Inline]
    func truth(value: bool)->u64 => value ? 1 : 0

    let sx         = cast #bit (s64, x)
    let sy         = cast #bit (s64, y)
    let isSigned   = isSigned(scalar)
    let bits       = scalarBits(scalar)
    let shiftCount = cast(u32, y & (bits - 1))

    switch op
    {
    case .Plus:
        return foldInteger(scalar, x + #wrap y)

    case .Minus:
        return foldInteger(scalar, x - #wrap y)

    case .Star:
        return foldInteger(scalar, x * #wrap y)

    case .LeftShift:
        return foldInteger(scalar, x << shiftCount)

    case .RightShift:
        return isSigned ? cast #bit (u64, sx >> shiftCount) : x >> shiftCount

    case .Ampersand:
        return x & y

    case .Pipe:
        return x | y

    case .Caret:
        return x ^ y

    case .AndAnd:
        return x & y

    case .OrOr:
        return x | y

    case .XorXor:
        return x ^ y

    case .Less:
        return truth(isSigned ? sx < sy : x < y)

    case .Greater:
        return truth(isSigned ? sx > sy : x > y)

    case .LessEqual:
        return truth(isSigned ? sx <= sy : x <= y)

    case .GreaterEqual:
        return truth(isSigned ? sx >= sy : x >= y)

    case .EqualEqual:
        return truth(x == y)

    case .BangEqual:
        return truth(x != y)

    // A division by zero gives the largest integer, and its remainder the dividend.
    case .Slash:
        if y == 0
        {
            return isSigned ? ~0_u64 >> (65 - bits) : ~0_u64 >> (64 - bits)
        }

        if isSigned
        {
            return sy == -1 ? foldInteger(scalar, 0_u64 - #wrap x) : cast #bit (u64, sx / sy)
        }

        return x / y

    default:
        if y == 0
        {
            return x
        }

        if isSigned
        {
            return sy == -1 ? 0 : cast #bit (u64, sx % sy)
        }

        return x % y
    }
}

// Multiplies two matrices, or a matrix and a vector.
private func foldProduct(a, b: Folded)->Folded
{
    // A vector on the left is a row.
    let isRow  = a.columns == 1
    let rows   = isRow ? 1_u32 : a.rows
    let inner  = isRow ? a.rows : a.columns
    let stride = isRow ? 1_u32 : a.rows

    var result: Folded
    result.scalar  = a.scalar
    result.rows    = isRow ? b.columns : rows
    result.columns = isRow ? 1 : b.columns

    for column in b.columns
    {
        for row in rows
        {
            var sum = 0.0_f64
            for i in inner
            {
                sum += a.f64At(i * stride + row) * b.f64At(column * b.rows + i)
            }

            result.setF64(column * rows + row, sum)
        }
    }

    return result
}
