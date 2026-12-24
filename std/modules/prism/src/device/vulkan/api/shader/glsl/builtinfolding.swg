#global internal
#global namespace Vulkan.Shader.Glsl

// Every configuration gives the same constants. A shader can call a function outside its domain, and
// compute with the NaN it gives.
#global #[Swag.StrictFloat, Swag.Safety(.NaN | .Math, false)]

using Core

// Folds the built-in functions glslang folds. Floats are computed as f64 whatever their type is, with
// the operations IEEE 754 defines and the functions of the runtime, so that every host gives the same
// constants. Outside its domain, a function gives a NaN.

impl Body
{
    // Returns the constant a call of the built-in function `word` gives for known constants, of the
    // types of its parameters, and [[NoRef]] when the function does not fold.
    mtd foldBuiltin(word: Word, resultType: TypeId, arguments: [..] const Ref)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        // No function with more arguments folds.
        const MaxArguments = 3
        if arguments.count > MaxArguments
        {
            return NoRef
        }

        var values: [MaxArguments] Folded
        for id, i in arguments
        {
            .readConstant(id, ref values[i])
        }

        with var result: Folded
        {
            .scalar  = scalarOf(resultType)
            .rows    = rowsOf(resultType)
            .columns = columnsOf(resultType)
        }

        if not foldWhole(word, ref result, values.buffer)
        {
            for i in result.count()
            {
                let a = values[0].bits[values[0].wrapped(i)]
                let b = values[1].bits[values[1].wrapped(i)]
                let c = values[2].bits[values[2].wrapped(i)]

                var isFolded = false
                result.bits[i] = isFloating(values[0].scalar)
                                 ? foldFloatCall(word, cast #bit (f64, a), cast #bit (f64, b), c, values[2].scalar == .Bool, arguments.count, ref isFolded)
                                 : foldIntegerCall(word, values[0].scalar, a, b, c, ref isFolded)
                if not isFolded
                {
                    return NoRef
                }
            }
        }

        return .writeConstant(resultType, result)
    }
}

// Folds the functions whose components mix those of an argument.
private func foldWhole(word: Word, result: *Folded, values: [*] const Folded)->bool
{
    #[Swag.Inline]
    func product(a, b: *const Folded)->f64
    {
        var sum = 0.0_f64
        for i in a.rows
        {
            sum += a.f64At(i) * b.f64At(i)
        }

        return sum
    }

    let a     = ref values[0]
    let b     = ref values[1]
    let count = a.rows
    switch word
    {
    case .F_any, .F_all:
        var set = 0_u32
        for i in count
        {
            set += a.bits[i] ? 1 : 0
        }

        result.bits[0] = (word == .F_any ? set != 0 : set == count) ? 1 : 0

    case .F_length:
        result.setF64(0, Swag.sqrt(product(a, a)))

    case .F_normalize:
        let length = Swag.sqrt(product(a, a))
        for i in count
        {
            result.setF64(i, a.f64At(i) / length)
        }

    case .F_distance:
        var sum = 0.0_f64
        for i in count
        {
            let difference = b.f64At(i) - a.f64At(i)
            sum += difference * difference
        }

        result.setF64(0, Swag.sqrt(sum))

    case .F_dot:
        result.setF64(0, product(a, b))

    case .F_cross:
        for i in 3_u32
        {
            let j = (i + 1) % 3
            let k = (i + 2) % 3
            result.setF64(i, a.f64At(j) * b.f64At(k) - a.f64At(k) * b.f64At(j))
        }

    case .F_faceforward:
        let isBehind = product(b, ref values[2]) < 0
        for i in count
        {
            result.setF64(i, isBehind ? a.f64At(i) : -a.f64At(i))
        }

    case .F_reflect:
        let twice = product(a, b) * 2
        for i in count
        {
            result.setF64(i, a.f64At(i) - twice * b.f64At(i))
        }

    case .F_refract:
        let cosine = product(a, b)
        let eta    = values[2].f64At(0)
        let k      = 1 - eta * eta * (1 - cosine * cosine)
        for i in count
        {
            result.setF64(i, k < 0 ? 0 : eta * a.f64At(i) - (eta * cosine + Swag.sqrt(k)) * b.f64At(i))
        }

    case .F_outerProduct:
        for column in b.rows
        {
            for row in count
            {
                result.setF64(column * count + row, a.f64At(row) * b.f64At(column))
            }
        }

    default:
        return false
    }

    return true
}

// Folds one component of a function of floats. The third argument can be a bool.
private func foldFloatCall(word: Word, x, y: f64, third: u64, isChoice: bool, count: u64, isFolded: *bool)->u64
{
    #[Swag.Inline]
    func number(value: f64)->u64 => cast #bit (u64, value)

    #[Swag.Inline]
    func truth(value: bool)->u64 => value ? 1 : 0

    const Pi = 3.14159265358979323846_f64
    let z = cast #bit (f64, third)

    deref isFolded = true
    switch word
    {
    case .F_radians:
        return number(x * Pi / 180)

    case .F_degrees:
        return number(x * 180 / Pi)

    case .F_sin:
        return number(Swag.sin(x))

    case .F_cos:
        return number(Swag.cos(x))

    case .F_tan:
        return number(Swag.tan(x))

    case .F_asin:
        return number(Swag.asin(x))

    case .F_acos:
        return number(Swag.acos(x))

    case .F_atan:
        return number(count == 2 ? Swag.atan2(x, y) : Swag.atan(x))

    case .F_exp:
        return number(Swag.exp(x))

    case .F_log:
        return number(Swag.log(x))

    case .F_exp2:
        return number(Swag.exp2(x))

    case .F_log2:
        return number(Swag.log2(x))

    case .F_sqrt:
        return number(Swag.sqrt(x))

    case .F_inversesqrt:
        return number(1 / Swag.sqrt(x))

    case .F_abs:
        return number(Swag.abs(x))

    case .F_sign:
        return number(x == 0 ? 0.0 : x < 0 ? -1.0 : 1.0)

    case .F_floor:
        return number(Swag.floor(x))

    case .F_ceil:
        return number(Swag.ceil(x))

    case .F_trunc:
        return number(x > 0 ? Swag.floor(x) : Swag.ceil(x))

    case .F_round:
        return number(x - Swag.floor(x) < 0.5 ? Swag.floor(x) : Swag.ceil(x))

    case .F_fract:
        return number(x - Swag.floor(x))

    case .F_isnan:
        return truth(x != x)

    case .F_isinf:
        return truth(Swag.abs(x) == Swag.F64.Inf)

    case .F_roundEven:
        let below = Swag.floor(x)
        let rest  = x - below
        let isLow = rest < 0.5 or (rest == 0.5 and below / 2 == Swag.floor(below / 2))
        return number(isLow ? below : Swag.ceil(x))

    case .F_dFdx, .F_dFdy, .F_fwidth, .F_dFdxFine, .F_dFdyFine,
         .F_fwidthFine, .F_dFdxCoarse, .F_dFdyCoarse, .F_fwidthCoarse:
        return number(0)

    case .F_pow:
        return number(Swag.pow(x, y))

    case .F_mod:
        return number(x - y * Swag.floor(x / y))

    case .F_min:
        return number(y < x ? y : x)

    case .F_max:
        return number(x < y ? y : x)

    case .F_step:
        return number(y < x ? 0 : 1)

    case .F_lessThan:
        return truth(x < y)

    case .F_lessThanEqual:
        return truth(not (x > y))

    case .F_greaterThan:
        return truth(x > y)

    case .F_greaterThanEqual:
        return truth(not (x < y))

    case .F_equal:
        return truth(x == y)

    case .F_notEqual:
        return truth(x != y)

    case .F_clamp:
        let raised = x < y ? y : x
        return number(z < raised ? z : raised)

    case .F_mix:
        return number(isChoice ? (third ? y : x) : x * (1 - z) + y * z)

    case .F_smoothstep:
        let t = (z - x) / (y - x)
        let s = t < 0 ? 0 : t > 1 ? 1 : t
        return number(s * s * (3 - 2 * s))

    default:
        deref isFolded = false
        return 0
    }
}

// Folds one component of a function of integers or bools, whose bits are extended by their sign.
private func foldIntegerCall(word: Word, scalar: Scalar, x, y, z: u64, isFolded: *bool)->u64
{
    #[Swag.Inline]
    func truth(value: bool)->u64 => value ? 1 : 0

    // Moves the order of signed values to that of unsigned ones.
    let flip       = isSigned(scalar) ? 1_u64 << 63 : 0
    let isLess     = (x ^ flip) < (y ^ flip)
    let isNegative = isSigned(scalar) and (x >> 63) != 0

    deref isFolded = true
    switch word
    {
    case .F_abs:
        return foldInteger(scalar, isNegative ? 0_u64 - #wrap x : x)

    case .F_sign:
        return isNegative ? Swag.U64.Max : truth(x != 0)

    case .F_min:
        return x == y or isLess ? x : y

    case .F_max:
        return isLess ? y : x

    case .F_lessThan:
        return truth(isLess)

    case .F_lessThanEqual:
        return truth(isLess or x == y)

    case .F_greaterThan:
        return truth(not isLess and x != y)

    case .F_greaterThanEqual:
        return truth(not isLess)

    case .F_equal:
        return truth(x == y)

    case .F_notEqual:
        return truth(x != y)

    case .F_not:
        return x ^ 1

    case .F_clamp:
        let raised = isLess ? y : x
        return (z ^ flip) < (raised ^ flip) ? z : raised

    default:
        deref isFolded = false
        return 0
    }
}
