#global internal
#global namespace Vulkan.Shader.Glsl

const NoCapability = Swag.U32.Max

// Returns the [[SpvCapability]] the instruction `op` needs whatever its operands are, or [[NoCapability]].
func opcodeCapability(op: SpvOp)->u32
{
    #[Swag.Inline]
    func number(capability: SpvCapability)->u32 => cast(u32, capability)

    switch op
    {
    case .ImageQuerySizeLod,
         .ImageQuerySize,
         .ImageQueryLod,
         .ImageQueryLevels,
         .ImageQuerySamples:
        return number(.ImageQuery)

    case .DPdxFine,
         .DPdyFine,
         .FwidthFine,
         .DPdxCoarse,
         .DPdyCoarse,
         .FwidthCoarse:
        return number(.DerivativeControl)

    case .EmitStreamVertex, .EndStreamPrimitive: return number(.GeometryStreams)
    case .GroupNonUniformElect: return number(.GroupNonUniform)
    case .GroupNonUniformAll, .GroupNonUniformAny, .GroupNonUniformAllEqual: return number(.GroupNonUniformVote)

    case .GroupNonUniformBroadcast, .GroupNonUniformBroadcastFirst,
         .GroupNonUniformBallot, .GroupNonUniformInverseBallot,
         .GroupNonUniformBallotBitExtract, .GroupNonUniformBallotBitCount,
         .GroupNonUniformBallotFindLSB, .GroupNonUniformBallotFindMSB:
        return number(.GroupNonUniformBallot)

    case .GroupNonUniformShuffle, .GroupNonUniformShuffleXor:     return number(.GroupNonUniformShuffle)
    case .GroupNonUniformShuffleUp, .GroupNonUniformShuffleDown:  return number(.GroupNonUniformShuffleRelative)
    case .GroupNonUniformQuadBroadcast, .GroupNonUniformQuadSwap: return number(.GroupNonUniformQuad)
    case .SubgroupAllKHR, .SubgroupAnyKHR, .SubgroupAllEqualKHR:  return number(.SubgroupVoteKHR)
    case .DemoteToHelperInvocation, .IsHelperInvocationEXT:       return number(.DemoteToHelperInvocation)
    default: return NoCapability
    }
}

// Returns the capability an instruction of the GLSL.std.450 set needs, or [[NoCapability]].
func extInstCapability(op: GlslOp)->u32
{
    switch op
    {
    case .InterpolateAtCentroid, .InterpolateAtSample, .InterpolateAtOffset: return cast(u32, SpvCapability.InterpolationFunction)
    default: return NoCapability
    }
}

// Returns the capability a variable or a member that holds `builtIn` needs once the shader uses it,
// or [[NoCapability]].
func builtInCapability(builtIn: SpvBuiltIn, stage: Stage)->u32
{
    #[Swag.Inline]
    func number(capability: SpvCapability)->u32 => cast(u32, capability)

    let isVertex = stage == .Vertex or stage == .TessellationControl or stage == .TessellationEvaluation
    switch builtIn
    {
    case .ClipDistance:
        return number(.ClipDistance)

    case .CullDistance:
        return number(.CullDistance)

    case .ViewIndex:
        return number(.MultiView)

    case .PrimitiveId:
        return stage == .Fragment ? number(.Geometry) : NoCapability

    case .SampleId, .SamplePosition:
        return number(.SampleRateShading)

    case .BaseVertex, .BaseInstance, .DrawIndex:
        return number(.DrawParameters)

    case .PointSize:
        switch stage
        {
        case .Geometry: return number(.GeometryPointSize)
        case .TessellationControl, .TessellationEvaluation: return number(.TessellationPointSize)
        default:        return NoCapability
        }

    case .Layer:
        return stage == .Mesh ? NoCapability : isVertex ? number(.ShaderLayer) : number(.Geometry)

    case .ViewportIndex:
        return stage == .Mesh ? NoCapability : isVertex ? number(.ShaderViewportIndex) : number(.MultiViewport)

    case .NumSubgroups,
         .SubgroupId,
         .SubgroupSize,
         .SubgroupLocalInvocationId:
        return number(.GroupNonUniform)

    case .SubgroupEqMask,
         .SubgroupGeMask,
         .SubgroupGtMask,
         .SubgroupLeMask,
         .SubgroupLtMask:
        return number(.GroupNonUniformBallot)

    default:
        return NoCapability
    }
}

// Returns the SPIR-V extension that brings a capability, empty when it is part of SPIR-V 1.6.
func capabilityExtension(capability: SpvCapability)->string
{
    switch capability
    {
    case .RayQueryKHR:     return "SPV_KHR_ray_query"
    case .MeshShadingEXT:  return "SPV_EXT_mesh_shader"
    case .SubgroupVoteKHR: return "SPV_KHR_subgroup_vote"
    case .Int64ImageEXT:   return "SPV_EXT_shader_image_int64"
    case .SampleMaskPostDepthCoverage: return "SPV_KHR_post_depth_coverage"
    default: return ""
    }
}
