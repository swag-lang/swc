#global internal
#global namespace Vulkan.Shader.Glsl

using Core

private struct BuiltinConstant
{
    word:       Word
    value:      s32
    extensions: Extensions     // The one that brings the constant, when glslang asks for it.
    isUnsigned: bool
}

private const FirstConstant = cast(u32, Word.C_gl_RayFlagsNoneEXT)
private const ConstantCount = cast(u32, Word.L_location) - FirstConstant

// The scalar constants by word. The limits are those glslang has for Vulkan when no one states others.
private const Constants = #run
{
    const Rows: [?] BuiltinConstant = [
        {.C_gl_RayFlagsNoneEXT, 0, isUnsigned: true},
        {.C_gl_RayFlagsOpaqueEXT, 1, isUnsigned: true},
        {.C_gl_RayFlagsNoOpaqueEXT, 2, isUnsigned: true},
        {.C_gl_RayFlagsTerminateOnFirstHitEXT, 4, isUnsigned: true},
        {.C_gl_RayFlagsSkipClosestHitShaderEXT, 8, isUnsigned: true},
        {.C_gl_RayFlagsCullBackFacingTrianglesEXT, 16, isUnsigned: true},
        {.C_gl_RayFlagsCullFrontFacingTrianglesEXT, 32, isUnsigned: true},
        {.C_gl_RayFlagsCullOpaqueEXT, 64, isUnsigned: true},
        {.C_gl_RayFlagsCullNoOpaqueEXT, 128, isUnsigned: true},
        {.C_gl_RayQueryCommittedIntersectionNoneEXT, 0, isUnsigned: true},
        {.C_gl_RayQueryCommittedIntersectionTriangleEXT, 1, isUnsigned: true},
        {.C_gl_RayQueryCommittedIntersectionGeneratedEXT, 2, isUnsigned: true},
        {.C_gl_RayQueryCandidateIntersectionTriangleEXT, 0, isUnsigned: true},
        {.C_gl_RayQueryCandidateIntersectionAABBEXT, 1, isUnsigned: true},
        {.C_gl_ScopeDevice, 1, .MemoryScopeSemantics},
        {.C_gl_ScopeWorkgroup, 2, .MemoryScopeSemantics},
        {.C_gl_ScopeSubgroup, 3, .MemoryScopeSemantics},
        {.C_gl_ScopeInvocation, 4, .MemoryScopeSemantics},
        {.C_gl_ScopeQueueFamily, 5},
        {.C_gl_SemanticsRelaxed, 0, .MemoryScopeSemantics},
        {.C_gl_SemanticsAcquire, 2, .MemoryScopeSemantics},
        {.C_gl_SemanticsRelease, 4, .MemoryScopeSemantics},
        {.C_gl_SemanticsAcquireRelease, 8, .MemoryScopeSemantics},
        {.C_gl_SemanticsMakeAvailable, 8192, .MemoryScopeSemantics},
        {.C_gl_SemanticsMakeVisible, 16384, .MemoryScopeSemantics},
        {.C_gl_StorageSemanticsNone, 0, .MemoryScopeSemantics},
        {.C_gl_StorageSemanticsBuffer, 64, .MemoryScopeSemantics},
        {.C_gl_StorageSemanticsShared, 256, .MemoryScopeSemantics},
        {.C_gl_StorageSemanticsImage, 2048, .MemoryScopeSemantics},
        {.C_gl_StorageSemanticsOutput, 4096, .MemoryScopeSemantics},
        {.C_gl_MaxVertexAttribs, 16},
        {.C_gl_MaxDrawBuffers, 8},
        {.C_gl_MaxClipDistances, 8},
        {.C_gl_MaxCullDistances, 8},
        {.C_gl_MaxCombinedClipAndCullDistances, 8},
        {.C_gl_MaxSamples, 4},
        {.C_gl_MaxPatchVertices, 32},
        {.C_gl_MaxTessGenLevel, 64},
        {.C_gl_MaxGeometryOutputVertices, 256},
        {.C_gl_MaxImageUnits, 8},
        {.C_gl_MaxTextureImageUnits, 16},
        {.C_gl_MaxFragmentUniformComponents, 1024},
        {.C_gl_MaxVertexUniformComponents, 4096},
        {.C_gl_SemanticsVolatile, 32768, .MemoryScopeSemantics},
        {.C_gl_RayQueryCandidateIntersectionEXT, 0, isUnsigned: true},
        {.C_gl_RayQueryCommittedIntersectionEXT, 1, isUnsigned: true},
        {.C_gl_MaxAtomicCounterBindings, 1},
        {.C_gl_MaxAtomicCounterBufferSize, 32},
        {.C_gl_MaxClipPlanes, 6},
        {.C_gl_MaxCombinedAtomicCounterBuffers, 1},
        {.C_gl_MaxCombinedAtomicCounters, 8},
        {.C_gl_MaxCombinedImageUniforms, 8},
        {.C_gl_MaxCombinedImageUnitsAndFragmentOutputs, 8},
        {.C_gl_MaxCombinedShaderOutputResources, 8},
        {.C_gl_MaxCombinedTextureImageUnits, 80},
        {.C_gl_MaxComputeAtomicCounterBuffers, 1},
        {.C_gl_MaxComputeAtomicCounters, 8},
        {.C_gl_MaxComputeImageUniforms, 8},
        {.C_gl_MaxComputeTextureImageUnits, 16},
        {.C_gl_MaxComputeUniformComponents, 512},
        {.C_gl_MaxFragmentAtomicCounterBuffers, 0},
        {.C_gl_MaxFragmentAtomicCounters, 8},
        {.C_gl_MaxFragmentImageUniforms, 8},
        {.C_gl_MaxFragmentInputComponents, 128},
        {.C_gl_MaxFragmentUniformVectors, 256},
        {.C_gl_MaxGeometryAtomicCounterBuffers, 0},
        {.C_gl_MaxGeometryAtomicCounters, 0},
        {.C_gl_MaxGeometryImageUniforms, 0},
        {.C_gl_MaxGeometryInputComponents, 64},
        {.C_gl_MaxGeometryOutputComponents, 128},
        {.C_gl_MaxGeometryTextureImageUnits, 16},
        {.C_gl_MaxGeometryTotalOutputComponents, 1024},
        {.C_gl_MaxGeometryUniformComponents, 512},
        {.C_gl_MaxGeometryVaryingComponents, 60},
        {.C_gl_MaxImageSamples, 0},
        {.C_gl_MaxLights, 8},
        {.C_gl_MaxProgramTexelOffset, 7},
        {.C_gl_MaxTessControlAtomicCounterBuffers, 0},
        {.C_gl_MaxTessControlAtomicCounters, 0},
        {.C_gl_MaxTessControlImageUniforms, 0},
        {.C_gl_MaxTessControlInputComponents, 128},
        {.C_gl_MaxTessControlOutputComponents, 128},
        {.C_gl_MaxTessControlTextureImageUnits, 16},
        {.C_gl_MaxTessControlTotalOutputComponents, 4096},
        {.C_gl_MaxTessControlUniformComponents, 1024},
        {.C_gl_MaxTessEvaluationAtomicCounterBuffers, 0},
        {.C_gl_MaxTessEvaluationAtomicCounters, 0},
        {.C_gl_MaxTessEvaluationImageUniforms, 0},
        {.C_gl_MaxTessEvaluationInputComponents, 128},
        {.C_gl_MaxTessEvaluationOutputComponents, 128},
        {.C_gl_MaxTessEvaluationTextureImageUnits, 16},
        {.C_gl_MaxTessEvaluationUniformComponents, 1024},
        {.C_gl_MaxTessPatchComponents, 120},
        {.C_gl_MaxTextureCoords, 8},
        {.C_gl_MaxTextureUnits, 2},
        {.C_gl_MaxTransformFeedbackBuffers, 4},
        {.C_gl_MaxTransformFeedbackInterleavedComponents, 64},
        {.C_gl_MaxVaryingComponents, 60},
        {.C_gl_MaxVaryingVectors, 15},
        {.C_gl_MaxVertexAtomicCounterBuffers, 0},
        {.C_gl_MaxVertexAtomicCounters, 0},
        {.C_gl_MaxVertexImageUniforms, 0},
        {.C_gl_MaxVertexOutputComponents, 64},
        {.C_gl_MaxVertexTextureImageUnits, 16},
        {.C_gl_MaxVertexUniformVectors, 256},
        {.C_gl_MaxViewports, 16},
        {.C_gl_MinProgramTexelOffset, -8}]

    var result: [ConstantCount] BuiltinConstant
    for row in Rows
    {
        result[cast(u32, row.word) - FirstConstant] = row
    }

    return result
}

impl Body
{
    // Compiles a constant that GLSL predefines.
    #[Swag.Propagate]
    mtd builtinConstant(name: NameId, line: u32)->Operand fail
        where ends any ConstantTable.constants
        where ends any ConstantTable.parts
    {
        let word = cast(Word, name)
        switch word
        {
        case .C_gl_MaxComputeWorkGroupCount: return .constantVector([65535, 65535, 65535], line)
        case .C_gl_MaxComputeWorkGroupSize:  return .constantVector([1024, 1024, 64], line)

        case .C_gl_RayFlagsSkipTrianglesEXT,
             .C_gl_RayFlagsSkipAABBEXT:
            fail .callError(word, line, "required extension not requested: GL_EXT_ray_flags_primitive_culling")

        default: break
        }

        let constant = ref Constants[name - FirstConstant]
        if cast(u64, constant.extensions)
        {
            .requireExtension(word, line, constant.extensions)
        }

        return constant.isUnsigned
               ? .value(TypeUInt, .constants.u32Constant(cast(u32, constant.value)), line)
               : .value(TypeInt, .constants.s32Constant(constant.value), line)
    }

    private mtd constantVector(values: [3] s32, line: u32)->Operand
    {
        let type = TypeTable.vectorType(.Int, 3)
        var ids: [3] Ref
        for value, i in values
        {
            ids[i] = .constants.s32Constant(value)
        }

        return .value(type, .constants.composite(type, ids), line)
    }
}
