#global internal
#global namespace Vulkan.Shader.Glsl

using Core

impl Body
{
    // Compiles the functions of `GL_EXT_ray_query`. The query itself stays a pointer.
    private mtd callRayQuery(function: *const BuiltinFunction, word: Word, arguments: [..] Operand, line: u32)->Operand fail
    {
        if not arguments.count or .types.get(arguments[0].type).kind != .RayQuery
        {
            fail .callError(word, line, "no matching overloaded function found")
        }

        var values    = arguments[1 to]
        let query     = try .pointerTo(arguments[0])
        var structure = NoRef
        if word == .F_rayQueryInitializeEXT
        {
            if not values.count or .types.get(values[0].type).kind != .AccelerationStructure
            {
                fail .callError(word, line, "no matching overloaded function found")
            }

            structure = try .load(values[0])
            values    = values[1 to]
        }

        let call = try .selectBuiltin(function, word, values, line)
        var ids: [8] Ref
        ids[0] = query
        var count = 1_u64
        if structure != NoRef
        {
            ids[count] = structure
            count      += 1
        }

        for argument, i in values
        {
            ids[count] = (try .convert(argument, call.parameter(i))).id
            count      += 1
        }

        if function.signedCode
        {
            // `committed` picks the intersection when the shader is compiled.
            if not .constants.isKnown(ids[1])
            {
                fail .error(line, "'committed' : argument must be compile-time constant")
            }

            ids[1] = .index(.constants.get(ids[1]).low)
        }

        var type = call.resultType()
        if word == .F_rayQueryGetIntersectionObjectToWorldEXT or word == .F_rayQueryGetIntersectionWorldToObjectEXT
        {
            type = TypeTable.matrixType(.Float, 4, 3)
        }

        let op = cast(SpvOp, function.code)
        if type == TypeVoid
        {
            .emitVoid(op, ids[0 until count])
            return .noValue(line)
        }

        return .value(type, .emit(op, type, ids[0 until count]), line)
    }
}
