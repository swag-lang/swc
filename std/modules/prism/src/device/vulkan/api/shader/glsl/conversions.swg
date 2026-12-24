#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// The numeric types have fixed ids, so their shape is a table read by the index of the type.
private const NumericCount = TypeTable.FirstMatrix + 27

private const NumericScalars: [NumericCount] Scalar = #run
{
    const Scalars = [
        Scalar.Bool, .Int, .UInt, .Float, .Double, .Int8, .UInt8, .Int16, .UInt16, .Float16, .Int64, .UInt64]

    var result: [NumericCount] Scalar
    for i in 48
    {
        result[1 + i] = Scalars[i / 4]
    }

    for i in 27
    {
        result[TypeTable.FirstMatrix + i] = i < 9 ? Scalar.Float : i < 18 ? Scalar.Double : Scalar.Float16
    }

    return result
}

#[Swag.Inline]
{
    // Returns whether `type` is a scalar, a vector or a matrix.
    func isNumeric(type: TypeId)->bool        => type - #wrap TypeBool < NumericCount - 1
    func isScalarOrVector(type: TypeId)->bool => type - #wrap TypeBool < 48
    func isScalarType(type: TypeId)->bool     => type - #wrap TypeBool < 48 and (type - #wrap TypeBool) & 3 == 0
    func isVectorType(type: TypeId)->bool     => type - #wrap TypeBool < 48 and (type - #wrap TypeBool) & 3 != 0
    func isMatrixType(type: TypeId)->bool     => type - #wrap (RefType + TypeTable.FirstMatrix) < 27

    // Returns the scalar type of a numeric type, and `Void` for the others.
    func scalarOf(type: TypeId)->Scalar => isNumeric(type) ? NumericScalars[refIndex(type)] : .Void

    // Returns the components of a scalar (one), a vector, or a matrix column.
    func rowsOf(type: TypeId)->u32
    {
        return isMatrixType(type) ? matrixShape(type) % 3 + 2 : ((type - #wrap TypeBool) & 3) + 1
    }

    // Returns the columns of a matrix, and one for the other numeric types.
    func columnsOf(type: TypeId)->u32 => isMatrixType(type) ? matrixShape(type) / 3 + 2 : 1

    func isFloating(scalar: Scalar)->bool => scalar == .Float or scalar == .Double or scalar == .Float16
    func isInteger(scalar: Scalar)->bool  => scalar >= .Int and not isFloating(scalar)
    func isSigned(scalar: Scalar)->bool   => SignedScalars & (1_u32 << cast(u32, scalar)) != 0
}

private const SignedScalars = #run
{
    var result = 0_u32
    for scalar in [Scalar.Int, .Int8, .Int16, .Int64]
    {
        result |= 1_u32 << cast(u32, scalar)
    }

    return result
}

private func matrixShape(type: TypeId)->u32 => (refIndex(type) - TypeTable.FirstMatrix) % 9

// Returns the bits of a scalar in memory.
func scalarBits(scalar: Scalar)->u32
{
    switch scalar
    {
    case .Int8, .UInt8: return 8
    case .Int16, .UInt16, .Float16: return 16
    case .Double, .Int64, .UInt64:  return 64
    default: return 32
    }
}

// By scalar type, the types glslang converts it to without a constructor, one bit each.
private const ImplicitConversions: [Scalar.count] u32 = #run
{
    #[Swag.Inline]
    func set(types: [..] const Scalar)->u32
    {
        var bits = 0_u32
        for type in types
        {
            bits |= 1_u32 << cast(u32, type)
        }

        return bits
    }

    var result: [Scalar.count] u32
    result[cast(u32, Scalar.Int)]     = set([.UInt, .Int64, .UInt64, .Float, .Double])
    result[cast(u32, Scalar.UInt)]    = set([.Int64, .UInt64, .Float, .Double])
    result[cast(u32, Scalar.Float)]   = set([.Double])
    result[cast(u32, Scalar.Float16)] = set([.Float, .Double])
    result[cast(u32, Scalar.Int64)]   = set([.UInt64, .Double])
    result[cast(u32, Scalar.UInt64)]  = set([.Double])
    result[cast(u32, Scalar.Int8)]    = set([
        .UInt8, .Int16, .UInt16, .Int, .UInt, .Int64, .UInt64, .Float16, .Float, .Double])
    result[cast(u32, Scalar.UInt8)] = set([
        .Int16, .UInt16, .Int, .UInt, .Int64, .UInt64, .Float16, .Float, .Double])
    result[cast(u32, Scalar.Int16)] = set([
        .UInt16, .Int, .UInt, .Int64, .UInt64, .Float16, .Float, .Double])
    result[cast(u32, Scalar.UInt16)] = set([.Int, .UInt, .Int64, .UInt64, .Float16, .Float, .Double])
    return result
}

#[Swag.Inline]
func canConvertScalar(from, target: Scalar)->bool
{
    return from == target or ImplicitConversions[cast(u32, from)] & (1_u32 << cast(u32, target)) != 0
}

// Returns whether two numeric types have the same rows and columns.
#[Swag.Inline]
func sameShape(a, b: TypeId)->bool
{
    return rowsOf(a) == rowsOf(b) and columnsOf(a) == columnsOf(b)
}

// Returns the numeric type of the shape of `type` whose components are `scalar`.
#[Swag.Inline]
func withScalar(type: TypeId, scalar: Scalar)->TypeId
{
    if isMatrixType(type)
    {
        return TypeTable.matrixType(scalar, columnsOf(type), rowsOf(type))
    }

    return TypeTable.vectorType(scalar, rowsOf(type))
}

// Returns whether a value of `from` can stand where a value of `target` is wanted.
#[Swag.Inline]
func canConvert(from, target: TypeId)->bool
{
    if from == target
    {
        return true
    }

    return isNumeric(from) and
           isNumeric(target) and
           sameShape(from, target) and
           canConvertScalar(scalarOf(from), scalarOf(target))
}

// Returns the scalar type two operands of an operator meet at, or `Void`.
func commonScalar(a, b: Scalar)->Scalar
{
    if a == b
    {
        return a
    }

    if a == .Bool or b == .Bool or a == .Void or b == .Void
    {
        return .Void
    }

    var result: Scalar
    if a == .Double or b == .Double
    {
        result = .Double
    }
    else if a == .Float or b == .Float
    {
        result = .Float
    }
    else if a == .Float16 or b == .Float16
    {
        result = .Float16
    }
    else
    {
        // The wider integer wins, unsigned when both have the same width.
        let bitsA = scalarBits(a)
        let bitsB = scalarBits(b)
        result = bitsA > bitsB ? a : bitsB > bitsA ? b : isSigned(a) ? b : a
    }

    return canConvertScalar(a, result) and canConvertScalar(b, result) ? result : .Void
}

impl Body
{
    // Converts an operand to `type` if the language does it without a constructor.
    mtd convert(operand: Operand, type: TypeId)->Operand fail
    {
        if operand.type == type
        {
            return operand
        }

        if not canConvert(operand.type, type)
        {
            fail .error(operand.line,
                        Format.toString("cannot convert from '%' to '%'", .typeName(operand.type), .typeName(type)))
        }

        let id = try .load(operand)
        return .value(type, .convertValue(id, operand.type, type), operand.line)
    }

    // Converts a numeric value to a numeric type of the same shape, whatever the scalar types are.
    mtd convertValue(id: Ref, from, target: TypeId)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        if from == target
        {
            return id
        }

        if .constants.isKnown(id)
        {
            return .foldTo(target, id)
        }

        let source = scalarOf(from)
        let wanted = scalarOf(target)
        if isMatrixType(from)
        {
            let columnFrom   = TypeTable.vectorType(source, rowsOf(from))
            let columnTarget = TypeTable.vectorType(wanted, rowsOf(from))
            var columns: [4] Ref
            for i in columnsOf(from)
            {
                columns[i] = .emit(.FConvert, columnTarget, .emit(.CompositeExtract, columnFrom, id, i))
            }

            return .emit(.CompositeConstruct, target, columns[0 until columnsOf(from)])
        }

        if wanted == .Bool
        {
            // OpSpecConstantOp compares no floats in a shader.
            let zero = .zeroOf(from)
            return isFloating(source)
                   ? .emit(.FUnordNotEqual, target, id, zero)
                   : .operation(.INotEqual, target, id, zero)
        }

        if source == .Bool
        {
            return .operation(.Select, target, id, .one(target), .zeroOf(target))
        }

        if isFloating(source)
        {
            return isFloating(wanted)
                   ? .operation(.FConvert, target, id)
                   : .emit(isSigned(wanted) ? .ConvertFToS : .ConvertFToU, target, id)
        }

        if isFloating(wanted)
        {
            return .emit(isSigned(source) ? .ConvertSToF : .ConvertUToF, target, id)
        }

        return .resizeInteger(id, from, target)
    }

    // Changes the width of an integer by its own sign, then the sign.
    private mtd resizeInteger(id: Ref, from, target: TypeId)->Ref
    {
        let source = scalarOf(from)
        let wanted = scalarOf(target)
        if scalarBits(source) == scalarBits(wanted)
        {
            // OpSpecConstantOp has no OpBitcast in a shader.
            return isConstant(id) ? .operation(.IAdd, target, id, .zeroOf(from)) : .emit(.Bitcast, target, id)
        }

        let op: SpvOp = isSigned(source) ? .SConvert : .UConvert
        if isSigned(source) == isSigned(wanted)
        {
            return .operation(op, target, id)
        }

        let middle = withScalar(target, otherSign(wanted))
        return .resizeInteger(.operation(op, middle, id), middle, target)
    }

    // Emits an operation, or makes it a constant when its operands are specialization constants.
    #[Swag.Inline]
    {
        mtd operation(op: SpvOp, type: TypeId, a: Ref)->Ref
            where ends any ConstantTable.constants
            where ends any ConstantTable.parts
            where ends any FunctionIr.code.words
        {
            return isConstant(a) ? .constants.operation(type, op, [a]) : .emit(op, type, a)
        }

        mtd operation(op: SpvOp, type: TypeId, a, b: Ref)->Ref
            where ends any ConstantTable.constants
            where ends any ConstantTable.parts
            where ends any FunctionIr.code.words
        {
            return isConstant(a) and isConstant(b)
                   ? .constants.operation(type, op, [a, b])
                   : .emit(op, type, a, b)
        }

        mtd operation(op: SpvOp, type: TypeId, a, b, c: Ref)->Ref
            where ends any ConstantTable.constants
            where ends any ConstantTable.parts
            where ends any FunctionIr.code.words
        {
            return isConstant(a) and isConstant(b) and isConstant(c)
                   ? .constants.operation(type, op, [a, b, c])
                   : .emit(op, type, a, b, c)
        }
    }

    // Returns the zero of a scalar or vector type.
    mtd zeroOf(type: TypeId)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts => .splat(type, 0)

    // Returns the scalar or vector whose components are one.
    mtd one(type: TypeId)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        with var result: Folded
        {
            .scalar = scalarOf(type)
            .rows   = rowsOf(type)
            for i in .rows
            {
                .bits[i] = isFloating(.scalar) ? cast #bit (u64, 1.0_f64) : 1
            }
        }

        return .writeConstant(type, result)
    }

    // Repeats a scalar in every component of a vector type.
    mtd smear(id: Ref, type: TypeId)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        let parts: [4] Ref = [id, id, id, id]
        return .compose(type, parts[0 until rowsOf(type)])
    }

    // Returns the vector, matrix, array or struct of these constituents.
    mtd compose(type: TypeId, parts: [..] const Ref)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        for part in parts
        {
            if not isConstant(part)
            {
                return .emit(.CompositeConstruct, type, parts)
            }
        }

        return .constants.composite(type, parts)
    }

    // Returns constituent `index` of a composite value.
    mtd extract(id: Ref, type: TypeId, index: u32)->Ref
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        let part = .partType(type, index)
        if not isConstant(id)
        {
            return .emit(.CompositeExtract, part, id, index)
        }

        return .constants.get(id).kind == .SpecOperation
               ? .constants.operation(part, .CompositeExtract, [id, index])
               : .constantPart(id, type, index)
    }

    // Applies the constructor of `type`: `vec3(a, 1)`, `mat4(m)`, `Light(a, b)`, `float[2](a, b)`.
    mtd construct(type: TypeId, arguments: [..] Operand, line: u32)->Operand fail
    {
        if not arguments.count
        {
            fail .error(line, "constructor does not have any arguments")
        }

        if isNumeric(type)
        {
            return .value(type, try .constructNumeric(type, arguments, line), line)
        }

        let info = .types.get(type)
        if info.kind == .AccelerationStructure
        {
            return try .constructAcceleration(type, arguments, line)
        }

        if info.kind == .SampledImage
        {
            return try .constructSampler(type, arguments, line)
        }

        if info.kind != .Array and info.kind != .Struct
        {
            fail .error(line, Format.toString("cannot construct the type '%'", .typeName(type)))
        }

        if arguments.count != info.length
        {
            fail .error(line,
                        Format.toString("'%' constructor : takes % arguments, not %",
                                        .typeName(type),
                                        info.length,
                                        arguments.count))
        }

        let firstPart = .indices.count
        for argument, i in arguments
        {
            let part = try .convert(deref argument, .partType(type, cast(u32, i)))
            .indices.add(try .load(part))
        }

        let id = .compose(type, .indicesFrom(firstPart))
        .indices.resize(firstPart)
        return .value(type, id, line)
    }

    // Makes an acceleration structure of its address.
    private mtd constructAcceleration(type: TypeId, arguments: [..] Operand, line: u32)->Operand fail
    {
        let address   = arguments[0].type
        let isAddress = address == TypeTable.scalarType(.UInt64) or address == TypeTable.vectorType(.UInt, 2)
        if arguments.count != 1 or not isAddress
        {
            fail .error(line, "acceleration structure constructor : takes a uvec2 or a uint64_t")
        }

        let id = try .load(arguments[0])
        return .value(type, .emit(.ConvertUToAccelerationStructureKHR, type, id), line)
    }

    private mtd constructSampler(type: TypeId, arguments: [..] Operand, line: u32)->Operand fail
    {
        if arguments.count != 2
        {
            fail .error(line, "sampler constructor : takes a texture and a sampler")
        }

        let image   = .types.get(.types.get(type).element).image
        let texture = .types.get(arguments[0].type)
        let matches = texture.kind == .Image and
                      texture.image.sampled == 1 and
                      texture.image.dim == image.dim and
                      texture.image.arrayed == image.arrayed and
                      texture.image.multisampled == image.multisampled and
                      texture.scalar == .types.get(.types.get(type).element).scalar
        if not matches
        {
            fail .error(line, "sampler constructor : the texture does not match the type")
        }

        if .types.get(arguments[1].type).kind != .Sampler
        {
            fail .error(line, "sampler constructor : the second argument must be a sampler")
        }

        let textureId = try .load(arguments[0])
        let samplerId = try .load(arguments[1])
        var result    = .value(type, .emit(.SampledImage, type, textureId, samplerId), line)
        if (arguments[0].access | arguments[1].access) & .NonUniform
        {
            result.access = .NonUniform
            .decorate(result.id, .NonUniform)
        }

        return result
    }

    private mtd constructNumeric(type: TypeId, arguments: [..] Operand, line: u32)->Ref fail
    {
        for argument in arguments
        {
            if not isNumeric(argument.type)
            {
                fail .error(line,
                            Format.toString("constructor : cannot convert '%' to '%'", .typeName(argument.type), .typeName(type)))
            }
        }

        let scalar    = scalarOf(type)
        let component = TypeTable.scalarType(scalar)
        let first     = arguments[0].type
        let single    = arguments.count == 1

        if single and first == type
        {
            return try .load(arguments[0])
        }

        if single and isScalarOrVector(type) and sameShape(first, type)
        {
            return .convertValue(try .load(arguments[0]), first, type)
        }

        // One scalar fills a vector, or the diagonal of a matrix.
        if single and isScalarType(first)
        {
            let id = .convertValue(try .load(arguments[0]), first, component)
            return isMatrixType(type) ? .diagonal(type, id) : .smear(id, type)
        }

        if single and isMatrixType(type) and isMatrixType(first)
        {
            let source = withScalar(first, scalar)
            let id     = .convertValue(try .load(arguments[0]), first, source)
            return .resizeMatrix(type, id, source)
        }

        // The components of a matrix convert once they are in a vector.
        if single and isMatrixType(first) and isVectorType(type)
        {
            let plain = withScalar(type, scalarOf(first))
            return .convertValue(try .packComponents(plain, arguments, line), plain, type)
        }

        return try .packComponents(type, arguments, line)
    }

    private mtd diagonal(type: TypeId, id: Ref)->Ref
    {
        let rows   = rowsOf(type)
        let column = TypeTable.vectorType(scalarOf(type), rows)
        let zero   = .zeroOf(TypeTable.scalarType(scalarOf(type)))
        var columns: [4] Ref
        for i in columnsOf(type)
        {
            var parts: [4] Ref = [zero, zero, zero, zero]
            if i < rows
            {
                parts[i] = id
            }

            columns[i] = .compose(column, parts[0 until rows])
        }

        return .compose(type, columns[0 until columnsOf(type)])
    }

    // Cuts a matrix, and completes it from the identity matrix.
    private mtd resizeMatrix(type: TypeId, id: Ref, source: TypeId)->Ref
    {
        let scalar       = scalarOf(type)
        let rows         = rowsOf(type)
        let sourceRows   = rowsOf(source)
        let column       = TypeTable.vectorType(scalar, rows)
        let sourceColumn = TypeTable.vectorType(scalar, sourceRows)
        let zero         = .zeroOf(TypeTable.scalarType(scalar))
        let one          = .one(TypeTable.scalarType(scalar))

        var columns: [4] Ref
        for i in columnsOf(type)
        {
            let isCopied = i < columnsOf(source)
            let copied   = isCopied ? .extract(id, source, i) : NoRef
            if isCopied and rows == sourceRows
            {
                columns[i] = copied
                continue
            }

            if isCopied and rows < sourceRows and not isConstant(copied)
            {
                columns[i] = .shuffle(copied, column, [0, 1, 2, 3], rows)
                continue
            }

            var parts: [4] Ref
            for row in rows
            {
                parts[row] = isCopied and row < sourceRows ? .extract(copied, sourceColumn, row) : row == i ? one : zero
            }

            columns[i] = .compose(column, parts[0 until rows])
        }

        return .compose(type, columns[0 until columnsOf(type)])
    }

    // Fills a vector or a matrix with the components of its arguments, in order.
    private mtd packComponents(type: TypeId, arguments: [..] Operand, line: u32)->Ref fail
    {
        let scalar    = scalarOf(type)
        let component = TypeTable.scalarType(scalar)
        let rows      = rowsOf(type)
        let wanted    = rows * columnsOf(type)

        var parts: [16] Ref
        var count = 0_u32
        for argument in arguments
        {
            if count == wanted
            {
                fail .error(line, Format.toString("'%' constructor : too many arguments", .typeName(type)))
            }

            if isMatrixType(argument.type) and arguments.count > 1 and isMatrixType(type)
            {
                fail .error(line, "constructor : a matrix from a matrix takes a single argument")
            }

            // No matrix holds integers: its components convert one by one.
            let isApart = isMatrixType(argument.type) and not isFloating(scalar)
            let source  = isApart ? argument.type : withScalar(argument.type, scalar)
            let id      = .convertValue(try .load(deref argument), argument.type, source)
            if isScalarType(source)
            {
                parts[count] = id
                count        += 1
                continue
            }

            let sourceRows = rowsOf(source)
            for i in Math.min(sourceRows * columnsOf(source), wanted - count)
            {
                let sourceComponent = TypeTable.scalarType(scalarOf(source))
                let part = .extractComponent(id, source, i, sourceComponent)
                parts[count] = .convertValue(part, sourceComponent, component)
                count        += 1
            }
        }

        if count < wanted
        {
            fail .error(line, Format.toString("'%' constructor : not enough data provided", .typeName(type)))
        }

        if isScalarType(type)
        {
            return parts[0]
        }

        let column = TypeTable.vectorType(scalar, rows)
        if isVectorType(type)
        {
            return .compose(type, parts[0 until rows])
        }

        var columns: [4] Ref
        for i in columnsOf(type)
        {
            columns[i] = .compose(column, parts[i * rows until (i + 1) * rows])
        }

        return .compose(type, columns[0 until columnsOf(type)])
    }

    // Returns component `index` of a vector or matrix, counted column by column.
    private mtd extractComponent(id: Ref, type: TypeId, index: u32, component: TypeId)->Ref
    {
        if isVectorType(type)
        {
            return .extract(id, type, index)
        }

        let rows = rowsOf(type)
        if isConstant(id)
        {
            return .extract(.extract(id, type, index / rows), TypeTable.vectorType(scalarOf(type), rows), index % rows)
        }

        return .emit(.CompositeExtract, component, id, index / rows, index % rows)
    }

    // Returns the name of a type as a shader spells it.
    mtd const typeName(type: TypeId)->String
    {
        const Names: [Scalar.count] string = [
            "void", "bool", "int", "uint", "float", "double", "int8_t", "uint8_t", "int16_t", "uint16_t",
            "float16_t", "int64_t", "uint64_t"]

        const Prefixes: [Scalar.count] string = [
            "", "b", "i", "u", "", "d", "i8", "u8", "i16", "u16", "f16", "i64", "u64"]

        let scalar = cast(u32, scalarOf(type))
        if isScalarType(type)
        {
            return Names[scalar]
        }

        if isVectorType(type)
        {
            return Format.toString("%vec%", Prefixes[scalar], rowsOf(type))
        }

        if isMatrixType(type)
        {
            return Format.toString("%mat%x%", Prefixes[scalar], columnsOf(type), rowsOf(type))
        }

        let info = .types.get(type)
        switch info.kind
        {
        case .Array:        return Format.toString("%[%]", .typeName(info.element), info.length)
        case .RuntimeArray: return Format.toString("%[]", .typeName(info.element))
        case .Struct:       return Format.toString("%", .unit.stream.names.text(info.name))
        case .Image:        return info.image.sampled == 2 ? "image" : "texture"
        case .Sampler:      return info.image.shadow ? "samplerShadow" : "sampler"
        case .SampledImage: return "combined image sampler"
        case .AccelerationStructure: return "accelerationStructureEXT"
        case .RayQuery:     return "rayQueryEXT"
        default:            return "void"
        }
    }
}

private func otherSign(scalar: Scalar)->Scalar
{
    switch scalar
    {
    case .Int:    return .UInt
    case .UInt:   return .Int
    case .Int8:   return .UInt8
    case .UInt8:  return .Int8
    case .Int16:  return .UInt16
    case .UInt16: return .Int16
    case .Int64:  return .UInt64
    case .UInt64: return .Int64
    default:      return scalar
    }
}
