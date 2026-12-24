#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// How well an argument of one scalar type suits a parameter of another, best first.
private enum ConversionRank: u8
{
    Exact
    Promotion
    Conversion
}

const ExplicitTypeExtensions = Extensions.ExplicitTypes
                               | .ExplicitTypesInt8
                               | .ExplicitTypesInt16
                               | .ExplicitTypesInt32
                               | .ExplicitTypesInt64
                               | .ExplicitTypesFloat16
                               | .ExplicitTypesFloat32
                               | .ExplicitTypesFloat64

// Returns whether the conversion of `from` to `second` is better than the one to `first`.
//
// The explicit arithmetic types rank conversions; without them the language only prefers `float`
// to `double`. Both conversions exist.
func isBetterConversion(from, first, second: Scalar, ranked: bool)->bool
{
    if first == second or from == first
    {
        return false
    }

    if from == second
    {
        return true
    }

    if ranked
    {
        return conversionRank(from, second) < conversionRank(from, first)
    }

    return from == .Float ? second == .Double : second == .Float and first == .Double
}

private func conversionRank(from, target: Scalar)->ConversionRank
{
    if from == target
    {
        return .Exact
    }

    let isPromotion = target == .Int
                      ? scalarBits(from) < 32
                      : target == .Double and (from == .Float or from == .Float16)
    return isPromotion ? .Promotion : .Conversion
}

// The signature of a built-in function that a call selects.
struct BuiltinCall
{
    late pattern: *const BuiltinPattern
    scalar:       Scalar     // What the generic scalar is.
    rows:         u32        // What the generic size is.
}

impl BuiltinCall
{
    // Returns the type a byte of the pattern stands for.
    #[Swag.Inline]
    mtd const typeOf(code: u8)->TypeId
    {
        let size = codeRows(code)
        return TypeTable.vectorType(.scalarOf(code), size ? size : .rows)
    }

    #[Swag.Inline]
    mtd const parameter(index: u64)->TypeId => .typeOf(.pattern.parameters[index])

    // Returns the type of the result, `TypeVoid` without one.
    #[Swag.Inline]
    mtd const resultType()->TypeId => .typeOf(.pattern.result)

    #[Swag.Inline]
    mtd const isOutput(index: u64)->bool => (.pattern.outputs >> index) & 1 != 0

    private mtd const scalarOf(code: u8)->Scalar
    {
        const Signed: [Scalar.count] Scalar = [
            .Void, .Bool, .Int, .Int, .Int, .Int64, .Int8, .Int8, .Int16, .Int16, .Int16, .Int64, .Int64]

        const Fixed: [GenericScalar] Scalar = [
            .Void, .Bool, .Int, .UInt, .Float, .Double, .Int8, .UInt8, .Int16, .UInt16, .Float16, .Int64, .UInt64]

        switch codeScalar(code)
        {
        case GenericScalar: return .scalar
        case SignedScalar:  return Signed[cast(u32, .scalar)]
        default: return Fixed[codeScalar(code)]
        }
    }
}

// The signatures a call may mean, one by generic scalar.
private struct Candidates
{
    calls: [48] BuiltinCall
    count: u32
}

impl Candidates
{
    // Adds the signatures of `pattern` the arguments convert to.
    mtd add(pattern: *const BuiltinPattern, arguments: [..] const Operand)
    {
        // Sizes never convert, so the first argument of generic size gives it.
        var call = BuiltinCall{pattern, .Void, 1}
        for argument, i in arguments where codeRows(pattern.parameters[i]) == 0
        {
            call.rows = rowsOf(argument.type)
            break
        }

        if call.rows < pattern.minimum
        {
            return
        }

        for scalar in Scalar where (pattern.scalars >> cast(u32, scalar)) & 1 != 0
        {
            call.scalar = scalar
            if isViable(call, arguments) and not .holds(call)
            {
                .calls[.count] = call
                .count         += 1
            }
        }
    }

    // Two patterns can give one signature: `min(vecN, vecN)` and `min(vecN, float)` do for floats.
    private mtd const holds(call: BuiltinCall)->bool
    {
        for known in .count
        {
            let other = ref .calls[known]
            var same  = true
            for i in call.pattern.count where other.parameter(i) != call.parameter(i)
            {
                same = false
            }

            if same
            {
                return true
            }
        }

        return false
    }
}

private func isViable(call: BuiltinCall, arguments: [..] const Operand)->bool
{
    for argument, i in arguments
    {
        let type      = call.parameter(i)
        let isWritten = ((call.pattern.outputs | call.pattern.inouts) >> i) & 1 != 0
        let isRead    = (call.pattern.outputs >> i) & 1 == 0
        if (isRead and not canConvert(argument.type, type)) or (isWritten and not canConvert(type, argument.type))
        {
            return false
        }
    }

    return true
}

// Returns whether `second` converts an argument better than `first`.
private func isBetter(arguments: [..] const Operand, first, second: *const BuiltinCall, ranked: bool)->bool
{
    for argument, i in arguments
    {
        let from = scalarOf(argument.type)
        if isBetterConversion(from, scalarOf(first.parameter(i)), scalarOf(second.parameter(i)), ranked)
        {
            return true
        }
    }

    return false
}

// Finds what the generic scalar and size are when the arguments have the very types of `pattern`.
private func matchExactly(pattern: *const BuiltinPattern, arguments: [..] const Operand, call: *BuiltinCall)->bool
{
    call.pattern = pattern
    call.scalar  = .Void
    call.rows    = 1

    var hasScalar, hasRows = false
    for argument, i in arguments
    {
        let code = pattern.parameters[i]
        if not isScalarOrVector(argument.type)
        {
            return false
        }

        if codeScalar(code) == GenericScalar and not hasScalar
        {
            hasScalar   = true
            call.scalar = scalarOf(argument.type)
        }

        if codeRows(code) == 0 and not hasRows
        {
            hasRows   = true
            call.rows = rowsOf(argument.type)
        }
    }

    if (pattern.scalars >> cast(u32, call.scalar)) & 1 == 0 or call.rows < pattern.minimum
    {
        return false
    }

    for argument, i in arguments where argument.type != call.parameter(i)
    {
        return false
    }

    return true
}

impl Body
{
    // Selects the signature of a built-in function that suits the arguments, the way glslang does:
    // an exact match, else the signature no other is better than.
    mtd selectBuiltin(function: *const BuiltinFunction, word: Word, arguments: [..] const Operand, line: u32)->BuiltinCall fail
    {
        var call: BuiltinCall
        for i in function.count
        {
            let pattern = ref Builtins.patterns[function.first + i]
            if pattern.count == arguments.count and matchExactly(pattern, arguments, ref call)
            {
                return call
            }
        }

        var candidates: Candidates
        for i in function.count
        {
            let pattern = ref Builtins.patterns[function.first + i]
            if pattern.count == arguments.count
            {
                candidates.add(pattern, arguments)
            }
        }

        if not candidates.count
        {
            fail .noOverload(word, arguments, line)
        }

        let ranked = .hasExplicitTypes()
        var best   = 0_u32
        for i in 1_u32 until candidates.count
        {
            let known = ref candidates.calls[best]
            let other = ref candidates.calls[i]
            if isBetter(arguments, known, other, ranked) and not isBetter(arguments, other, known, ranked)
            {
                best = i
            }
        }

        for i in candidates.count where i != best
        {
            let known = ref candidates.calls[best]
            let other = ref candidates.calls[i]
            if isBetter(arguments, known, other, ranked) or not isBetter(arguments, other, known, ranked)
            {
                fail .callError(word, line, "ambiguous best function under implicit type conversion")
            }
        }

        return candidates.calls[best]
    }

    // Returns whether an extension of explicit arithmetic types ranks the conversions of a call.
    #[Swag.Inline]
    mtd const hasExplicitTypes()->bool => cast(u64, .unit.stream.extensions & ExplicitTypeExtensions) != 0

    // Returns the error of a call of the built-in function `word`.
    mtd const callError(word: Word, line: u32, text: string)->CompileError => .nameError(line, cast(NameId, word), text)
}
