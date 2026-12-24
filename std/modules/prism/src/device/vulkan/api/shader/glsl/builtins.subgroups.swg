#global internal
#global namespace Vulkan.Shader.Glsl

using Core

impl Body
{
    // Compiles the functions of `GL_KHR_shader_subgroup_*`, except the barriers.
    private mtd callSubgroup(function: *const BuiltinFunction, word: Word, call: *BuiltinArguments, ids: [..] const Ref, line: u32)->Operand fail
    {
        let op = call.coreOpcode(function)
        switch call.scalar
        {
        case .Int8, .UInt8:   try .requireExtension(word, line, .SubgroupExtendedInt8)
        case .Int16, .UInt16: try .requireExtension(word, line, .SubgroupExtendedInt16)
        case .Int64, .UInt64: try .requireExtension(word, line, .SubgroupExtendedInt64)
        case .Float16:        try .requireExtension(word, line, .SubgroupExtendedFloat16)
        default:              break
        }

        var operands: [5] u32
        operands[0] = .constants.u32Constant(3)     // The `Subgroup` scope.
        var count = 1_u64

        // A reduction takes an operand that says what it covers: `Reduce`, `InclusiveScan`,
        // `ExclusiveScan` or `ClusteredReduce`. Its forms have this order in [[Word]].
        const Clustered = 3_u32
        if op == .GroupNonUniformBallotBitCount
        {
            operands[count] = cast(u32, word) - cast(u32, Word.F_subgroupBallotBitCount)
            count += 1
        }
        else if op >= .GroupNonUniformIAdd and op <= .GroupNonUniformLogicalXor
        {
            let operation = (cast(u32, word) - cast(u32, Word.F_subgroupAdd)) & 3
            operands[count] = operation
            count += 1
            if operation == Clustered
            {
                try .checkClusterSize(ids[1], line)
            }

            .code.need(operation == Clustered ? SpvCapability.GroupNonUniformClustered : .GroupNonUniformArithmetic)
        }

        for id in ids
        {
            operands[count] = id
            count += 1
        }

        if op == .GroupNonUniformQuadSwap
        {
            let direction = cast(u32, word) - cast(u32, Word.F_subgroupQuadSwapHorizontal)
            operands[count] = .constants.u32Constant(direction)
            count += 1
        }

        let type = call.resultType()
        return .value(type, .emit(op, type, operands[0 until count]), line)
    }

    private mtd checkClusterSize(size: Ref, line: u32) fail
    {
        if not .constants.isKnown(size)
        {
            fail .error(line, "'cluster size' : argument must be compile-time constant")
        }

        let value = .constants.get(size).low
        if value == 0
        {
            fail .error(line, "'cluster size' : argument must be at least 1")
        }

        if value & (value - 1)
        {
            fail .error(line, "'cluster size' : argument must be a power of 2")
        }
    }
}
