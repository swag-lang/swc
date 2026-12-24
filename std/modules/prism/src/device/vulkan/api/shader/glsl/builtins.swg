#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// The arguments of a call once converted to the types of the signature it selects.
struct BuiltinArguments
{
    using call: BuiltinCall
    ids:        [8] Ref     // Values. Those that stay places have none.
}

impl Body
{
    // Compiles a call of the built-in function `name`. The arguments are loaded, except those
    // [[builtinPlaceArguments]] tells to leave as places.
    mtd callBuiltin(name: NameId, arguments: [..] Operand, line: u32)->Operand fail
        where ends any FunctionIr.capabilities
        where ends any FunctionIr.code.words
        where ends any FunctionIr.decorations
    {
        let word     = cast(Word, name)
        let function = ref Builtins.functions[name - cast(u32, FirstBuiltin)]
        if (function.stages >> cast(u32, .unit.module.stage)) & 1 == 0
        {
            fail .wrongStage(word, line)
        }

        if function.extension
        {
            try .requireExtension(word, line, cast(Extensions, 1_u64 << (function.extension - 1)))
        }

        switch function.family
        {
        case .Texture:        return try .callTexture(function, word, arguments, line)
        case .TextureQuery:   return try .callTextureQuery(function, word, arguments, line)
        case .Image:          return try .callImage(function, word, arguments, line)
        case .ImageAtomic:    return try .callImageAtomic(function, word, arguments, line)
        case .SubpassLoad:    return try .callSubpassLoad(word, arguments, line)
        case .RayQuery:       return try .callRayQuery(function, word, arguments, line)
        case .Matrix:         return try .callMatrix(function, word, arguments, line)
        case .MatrixMultiply: return try .callMatrixMultiply(word, arguments, line)
        case .OuterProduct:   return try .callOuterProduct(word, arguments, line)
        default:              return try .callPlain(function, word, arguments, line)
        }
    }

    // Fails when none of `extensions` is on.
    mtd const requireExtension(word: Word, line: u32, extensions: Extensions) fail
    {
        if cast(u64, .unit.stream.extensionsAt(.at) & extensions)
        {
            return
        }

        for ref extension in ExtensionTable where cast(u64, extension.flags & extensions)
        {
            fail .callError(word, line, Format.toString("required extension not requested: %", extension.name))
        }
    }

    // Compiles a call whose signature comes from the table.
    private mtd callPlain(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        var call: BuiltinArguments
        call.call = try .selectBuiltin(function, word, arguments, line)

        // A specialization constant is not known: the call stays an instruction.
        var isKnown = arguments.count != 0
        for argument, i in arguments where (function.places >> i) & 1 == 0
        {
            call.ids[i] = (try .convert(argument, call.parameter(i))).id
            isKnown     = isKnown and .constants.isKnown(call.ids[i])
        }

        // Without arithmetic on small numbers nothing makes one, though they can be read from buffers.
        let type = call.resultType()
        if scalarOf(type) >= .Int8 and scalarOf(type) <= .Float16 and not .hasExplicitTypes()
        {
            fail .callError(word, line, "required extension not requested: GL_EXT_shader_explicit_arithmetic_types")
        }

        if isKnown and not function.places and function.family <= .Mix
        {
            let folded = .foldBuiltin(word, type, call.ids[0 until arguments.count])
            if folded != NoRef
            {
                return .value(type, folded, line)
            }
        }

        let ids = call.ids[0 until arguments.count]
        switch function.family
        {
        case .ExtInst:
            if word == .F_ldexp
            {
                call.ids[1] = .convertValue(call.ids[1], call.parameter(1), withScalar(type, .Int))
            }

            return .value(type, .emitExtInst(cast(GlslOp, call.opcode(function)), type, ids), line)

        case .ExtInstSplat:
            .splatArguments(ref call, type)
            return .value(type, .emitExtInst(cast(GlslOp, call.opcode(function)), type, ids), line)

        case .Core:
            return .value(type, .emit(call.coreOpcode(function), type, ids), line)

        case .CoreSplat:
            .splatArguments(ref call, type)
            return .value(type, .emitArithmetic(call.coreOpcode(function), type, call.ids[0], call.ids[1]), line)

        case .Arctangent:
            return .value(type, .emitExtInst(arguments.count == 2 ? GlslOp.Atan2 : .Atan, type, ids), line)

        case .Dot:
            let id = call.rows == 1
                     ? .emitArithmetic(.FMul, type, call.ids[0], call.ids[1])
                     : .emit(.Dot, type, call.ids[0], call.ids[1])
            return .value(type, id, line)

        case .Mix:

            // With bools, true takes the second value.
            if scalarOf(call.parameter(2)) == .Bool
            {
                return .value(type, .emit(.Select, type, call.ids[2], call.ids[1], call.ids[0]), line)
            }

            .splatArguments(ref call, type)
            return .value(type, .emitExtInst(GlslOp.FMix, type, ids), line)

        case .ModfFrexp:
            return try .callModfFrexp(word, ref call, arguments[1], line)

        case .Carry:
            return try .callCarry(function, ref call, arguments, line)

        case .WideMultiply:
            return try .callWideMultiply(function, ref call, arguments, line)

        case .Interpolate:
            return try .callInterpolate(function, word, ref call, arguments, line)

        case .Atomic:
            return try .callAtomic(function, word, ref call, arguments, line)

        case .Barrier:
            return try .callBarrier(word, ids, line)

        case .Subgroup:
            return try .callSubgroup(function, word, ref call, ids, line)

        case .Geometry:
            if arguments.count and not isKnown
            {
                fail .callError(word, line, "argument must be compile-time constant")
            }

            .emitVoid(cast(SpvOp, function.code), ids)
            return .noValue(line)

        case .MeshOutputs:
            .emitVoid(.SetMeshOutputsEXT, ids)
            return .noValue(line)

        case .MeshTasks:
            .callMeshTasks(ids)
            return .noValue(line)

        default:
            return .value(type, .emit(cast(SpvOp, function.code), type, ids), line)
        }
    }

    // Ends a task shader. The instruction names the payload the mesh shaders read.
    private mtd callMeshTasks(ids: [..] const Ref)
    {
        var operands: [4] Ref = [ids[0], ids[1], ids[2], NoRef]
        for ref variable, i in .unit.module.globals where variable.storage == .TaskPayloadWorkgroupEXT
        {
            operands[3] = RefGlobal | cast(u32, i)
        }

        .terminate(.EmitMeshTasksEXT, operands[0 until operands[3] == NoRef ? 3 : 4])
    }

    // Emits an instruction of the GLSL.std.450 set.
    mtd emitExtInst(code: GlslOp, type: TypeId, arguments: [..] const u32)->Ref
        where ends any FunctionIr.code.words
    {
        let id = .code.newId()
        .code.code.addList(.ExtInst, [type, id, .unit.module.extInstSet, cast(u32, code)], arguments)
        return id
    }

    // Repeats the scalar arguments to the size of the result: the instructions only take one size.
    private mtd splatArguments(call: *BuiltinArguments, type: TypeId)
    {
        if isScalarType(type)
        {
            return
        }

        for i in call.pattern.count where isScalarType(call.parameter(i))
        {
            call.ids[i] = .smear(call.ids[i], withScalar(type, scalarOf(call.parameter(i))))
        }
    }

    // Stores a result of `type` in the place given for an output parameter.
    mtd storeOutput(place: Operand, type: TypeId, id: Ref) fail
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
        where ends any FunctionIr.code.words
    {
        try .storeId(place, .convertValue(id, type, place.type))
    }

    private mtd callModfFrexp(word: Word, call: *BuiltinArguments, output: Operand, line: u32)->Operand fail
    {
        let type       = call.resultType()
        let outputType = call.parameter(1)
        if word == Word.F_frexp
        {
            // The instruction gives an exponent of 32 bits whatever the call wants.
            let wideType = withScalar(outputType, .Int)
            let both     = .emitExtInst(GlslOp.FrexpStruct, .types.resultStruct(type, wideType), [call.ids[0]])
            let exponent = .emit(.CompositeExtract, wideType, both, 1)
            try .storeOutput(output, outputType, .convertValue(exponent, wideType, outputType))
            return .value(type, .emit(.CompositeExtract, type, both, 0), line)
        }

        // The instruction writes through a pointer, which must be to the very type.
        if output.kind == .Place and not output.swizzleCount and output.memoryType == outputType
        {
            try .checkWritable(output)
            let pointer = try .pointerTo(output)
            return .value(type, .emitExtInst(GlslOp.Modf, type, [call.ids[0], pointer]), line)
        }

        let pointer = .newVariable(outputType)
        let id      = .emitExtInst(GlslOp.Modf, type, [call.ids[0], pointer])
        try .storeOutput(output, outputType, .emit(.Load, outputType, pointer))
        return .value(type, id, line)
    }

    private mtd callCarry(function: *const BuiltinFunction, call: *BuiltinArguments, arguments: [..] Operand, line: u32)->Operand fail
    {
        let type = call.resultType()
        let both = .emit(cast(SpvOp, function.code), .types.resultStruct(type, type), call.ids[0], call.ids[1])
        try .storeOutput(arguments[2], type, .emit(.CompositeExtract, type, both, 1))
        return .value(type, .emit(.CompositeExtract, type, both, 0), line)
    }

    private mtd callWideMultiply(function: *const BuiltinFunction, call: *BuiltinArguments, arguments: [..] Operand, line: u32)->Operand fail
    {
        let type = call.parameter(0)
        let both = .emit(cast(SpvOp, function.code), .types.resultStruct(type, type), call.ids[0], call.ids[1])
        try .storeOutput(arguments[3], type, .emit(.CompositeExtract, type, both, 0))
        try .storeOutput(arguments[2], type, .emit(.CompositeExtract, type, both, 1))
        return .noValue(line)
    }

    private mtd callInterpolate(function: *const BuiltinFunction, word: Word, call: *BuiltinArguments, arguments: [..] Operand, line: u32)->Operand fail
    {
        var place = arguments[0]
        if place.kind != .Place or place.storage != .Input
        {
            fail .callError(word, line, "first argument must be an interpolant, or interpolant-array element")
        }

        // The whole vector is interpolated, then swizzled.
        let type = place.memoryType
        place.swizzleCount = 0
        place.type         = type

        var ids: [2] Ref = [try .pointerTo(place), call.ids[1]]
        let id = .emitExtInst(cast(GlslOp, function.code), type, ids[0 until arguments.count])
        if not arguments[0].swizzleCount
        {
            return .value(type, id, line)
        }

        let swizzled = arguments[0].type
        return .value(swizzled, .shuffle(id, swizzled, arguments[0].swizzle, arguments[0].swizzleCount), line)
    }

    // Returns the scalar type a call that takes `count` matrices or vectors computes with.
    private mtd const checkMatrices(word: Word, arguments: [..] const Operand, count: u32, line: u32)->Scalar fail
    {
        let ranked = .hasExplicitTypes()
        var best   = Scalar.Void
        var isTied = false
        for target in [Scalar.Float16, .Float, .Double] where arguments.count == count
        {
            var isViable = true
            var isBetter = best == .Void
            var isWorse  = false
            for argument in arguments
            {
                let from = scalarOf(argument.type)
                isViable = isViable and canConvertScalar(from, target)
                if isViable and best != .Void
                {
                    isBetter = isBetter or isBetterConversion(from, best, target, ranked)
                    isWorse  = isWorse or isBetterConversion(from, target, best, ranked)
                }
            }

            if isViable and not isWorse
            {
                best   = target
                isTied = not isBetter
            }
            else if isViable and isBetter
            {
                isTied = true
            }
        }

        if best == .Void
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        if isTied
        {
            fail .callError(word, line, "ambiguous best function under implicit type conversion")
        }

        return best
    }

    private mtd callMatrix(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let scalar  = try .checkMatrices(word, arguments, 1, line)
        let type    = arguments[0].type
        let id      = arguments[0].id
        let columns = columnsOf(type)
        let rows    = rowsOf(type)
        if not isMatrixType(type) or (word != Word.F_transpose and rows != columns)
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        switch word
        {
        case .F_transpose:
            let result = TypeTable.matrixType(scalar, rows, columns)
            return .value(result, .emit(.Transpose, result, id), line)

        case .F_determinant:
            let result = TypeTable.scalarType(scalar)
            return .value(result, .emitExtInst(cast(GlslOp, function.code), result, [id]), line)

        default:
            return .value(type, .emitExtInst(cast(GlslOp, function.code), type, [id]), line)
        }
    }

    private mtd callMatrixMultiply(word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let scalar = try .checkMatrices(word, arguments, 2, line)
        let type   = withScalar(arguments[0].type, scalar)
        if not isMatrixType(type) or not sameShape(type, arguments[1].type)
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        let left   = try .convert(arguments[0], type)
        let right  = try .convert(arguments[1], type)
        let column = TypeTable.vectorType(scalar, rowsOf(type))
        var columns: [4] Ref
        for i in columnsOf(type)
        {
            let a = .emit(.CompositeExtract, column, left.id, i)
            let b = .emit(.CompositeExtract, column, right.id, i)
            columns[i] = .emitArithmetic(.FMul, column, a, b)
        }

        return .value(type, .emit(.CompositeConstruct, type, columns[0 until columnsOf(type)]), line)
    }

    private mtd callOuterProduct(word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        let scalar = try .checkMatrices(word, arguments, 2, line)
        if not isVectorType(arguments[0].type) or not isVectorType(arguments[1].type)
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        let left  = try .convert(arguments[0], withScalar(arguments[0].type, scalar))
        let right = try .convert(arguments[1], withScalar(arguments[1].type, scalar))
        let type  = TypeTable.matrixType(scalar, rowsOf(right.type), rowsOf(left.type))
        if .isKnown(left) and .isKnown(right)
        {
            return .value(type, .foldBuiltin(word, type, [left.id, right.id]), line)
        }

        return .value(type, .emit(.OuterProduct, type, left.id, right.id), line)
    }
}

impl BuiltinCall
{
    // Returns the opcode `function` has for the numbers of the call.
    mtd const opcode(function: *const BuiltinFunction)->u32
    {
        let code = isFloating(.scalar) or not isInteger(.scalar)
                   ? function.code
                   : isSigned(.scalar) ? function.signedCode : function.unsignedCode
        return code ? code : function.code
    }

    mtd const coreOpcode(function: *const BuiltinFunction)->SpvOp
    {
        let code = cast(SpvOp, .opcode(function))
        if .scalar != .Bool
        {
            return code
        }

        return code == .FOrdEqual ? .LogicalEqual : code == .FUnordNotEqual ? .LogicalNotEqual : code
    }
}
