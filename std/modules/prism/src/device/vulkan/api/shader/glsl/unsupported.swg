#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// What GLSL for Vulkan can have through extensions, and this compiler does not implement. The names
// serve to say so when a shader uses them: they are read once the compilation has failed.

private struct UnsupportedNames
{
    start:     string     // What the names start with.
    extension: string
}

private const Unsupported: [?] UnsupportedNames = [
    {"gl_BaryCoord",                                      "GL_EXT_fragment_shader_barycentric"},
    {"pervertexEXT",                                      "GL_EXT_fragment_shader_barycentric"},
    {"gl_PrimitiveShadingRateEXT",                        "GL_EXT_fragment_shading_rate"},
    {"gl_ShadingRate",                                    "GL_EXT_fragment_shading_rate"},
    {"gl_FragSizeEXT",                                    "GL_EXT_fragment_invocation_density"},
    {"gl_FragInvocationCountEXT",                         "GL_EXT_fragment_invocation_density"},
    {"gl_FragStencilRefARB",                              "GL_ARB_shader_stencil_export"},
    {"gl_DeviceIndex",                                    "GL_EXT_device_group"},
    {"beginInvocationInterlock",                          "GL_ARB_fragment_shader_interlock"},
    {"endInvocationInterlock",                            "GL_ARB_fragment_shader_interlock"},
    {"colorAttachmentRead",                               "GL_EXT_shader_tile_image"},
    {"depthAttachmentRead",                               "GL_EXT_shader_tile_image"},
    {"stencilAttachmentRead",                             "GL_EXT_shader_tile_image"},
    {"sparseTex",                                         "GL_ARB_sparse_texture2"},
    {"sparseImage",                                       "GL_ARB_sparse_texture2"},
    {"textureClampARB",                                   "GL_ARB_sparse_texture_clamp"},
    {"textureOffsetClampARB",                             "GL_ARB_sparse_texture_clamp"},
    {"textureGradClampARB",                               "GL_ARB_sparse_texture_clamp"},
    {"textureGradOffsetClampARB",                         "GL_ARB_sparse_texture_clamp"},
    {"f16sampler",                                        "GL_AMD_gpu_shader_half_float_fetch"},
    {"f16texture",                                        "GL_AMD_gpu_shader_half_float_fetch"},
    {"f16image",                                          "GL_AMD_gpu_shader_half_float_fetch"},
    {"f16subpassInput",                                   "GL_AMD_gpu_shader_half_float_fetch"},
    {"textureWeightedQCOM",                               "GL_QCOM_image_processing"},
    {"textureBoxFilterQCOM",                              "GL_QCOM_image_processing"},
    {"textureBlockMatch",                                 "GL_QCOM_image_processing"},
    {"derivative_group_",                                 "GL_NV_compute_shader_derivatives"},
    {"buffer_reference",                                  "GL_EXT_buffer_reference"},
    {"pixel_interlock",                                   "GL_ARB_fragment_shader_interlock"},
    {"sample_interlock",                                  "GL_ARB_fragment_shader_interlock"},
    {"stencil_ref_",                                      "GL_ARB_shader_stencil_export"},
    {"rayPayloadEXT",                                     "GL_EXT_ray_tracing"},
    {"rayPayloadInEXT",                                   "GL_EXT_ray_tracing"},
    {"callableDataEXT",                                   "GL_EXT_ray_tracing"},
    {"callableDataInEXT",                                 "GL_EXT_ray_tracing"},
    {"hitAttributeEXT",                                   "GL_EXT_ray_tracing"},
    {"shaderRecordEXT",                                   "GL_EXT_ray_tracing"},
    {"traceRayEXT",                                       "GL_EXT_ray_tracing"},
    {"executeCallableEXT",                                "GL_EXT_ray_tracing"},
    {"reportIntersectionEXT",                             "GL_EXT_ray_tracing"},
    {"ignoreIntersectionEXT",                             "GL_EXT_ray_tracing"},
    {"terminateRayEXT",                                   "GL_EXT_ray_tracing"},
    {"gl_ScopeShaderCallEXT",                             "GL_EXT_ray_tracing"},
    {"gl_Launch",                                         "GL_EXT_ray_tracing"},
    {"gl_Hit",                                            "GL_EXT_ray_tracing"},
    {"gl_WorldRay",                                       "GL_EXT_ray_tracing"},
    {"gl_ObjectRay",                                      "GL_EXT_ray_tracing"},
    {"gl_ObjectToWorld",                                  "GL_EXT_ray_tracing"},
    {"gl_WorldToObject",                                  "GL_EXT_ray_tracing"},
    {"gl_RayT",                                           "GL_EXT_ray_tracing"},
    {"gl_IncomingRayFlagsEXT",                            "GL_EXT_ray_tracing"},
    {"gl_InstanceCustomIndexEXT",                         "GL_EXT_ray_tracing"},
    {"gl_GeometryIndexEXT",                               "GL_EXT_ray_tracing"},
    {"rayQueryGetIntersectionTriangleVertexPositionsEXT", "GL_EXT_ray_tracing_position_fetch"},
    {"hitObjectNV",                                       "GL_NV_shader_invocation_reorder"},
    {"reorderThreadNV",                                   "GL_NV_shader_invocation_reorder"},
    {"subgroupPartition",                                 "GL_NV_shader_subgroup_partitioned"},
    {"subgroupRotate",                                    "GL_KHR_shader_subgroup_rotate"},
    {"subgroupClusteredRotate",                           "GL_KHR_shader_subgroup_rotate"},
    {"gl_SubGroup",                                       "GL_ARB_shader_ballot"},
    {"ballotARB",                                         "GL_ARB_shader_ballot"},
    {"readInvocationARB",                                 "GL_ARB_shader_ballot"},
    {"readFirstInvocationARB",                            "GL_ARB_shader_ballot"},
    {"anyInvocationARB",                                  "GL_ARB_shader_group_vote"},
    {"allInvocationsEqualARB",                            "GL_ARB_shader_group_vote"},
    {"allInvocationsARB",                                 "GL_ARB_shader_group_vote"},
    {"coopmat",                                           "GL_KHR_cooperative_matrix"},
    {"coopMat",                                           "GL_KHR_cooperative_matrix"},
    {"coopvec",                                           "GL_NV_cooperative_vector"},
    {"coopVec",                                           "GL_NV_cooperative_vector"},
    {"taskNV",                                            "GL_NV_mesh_shader"},
    {"gl_MeshVerticesNV",                                 "GL_NV_mesh_shader"},
    {"gl_MeshPrimitivesNV",                               "GL_NV_mesh_shader"},
    {"gl_PrimitiveCountNV",                               "GL_NV_mesh_shader"},
    {"gl_PrimitiveIndicesNV",                             "GL_NV_mesh_shader"},
    {"gl_TaskCountNV",                                    "GL_NV_mesh_shader"},
    {"clockRealtime",                                     "GL_EXT_shader_realtime_clock"},
    {"clockARB",                                          "GL_ARB_shader_clock"},
    {"clock2x32ARB",                                      "GL_ARB_shader_clock"},
    {"debugPrintfEXT",                                    "GL_EXT_debug_printf"},
    {"bfloat16",                                          "GL_EXT_bfloat16"}]

// Returns the extension that `name` belongs to, when the compiler lacks it, or an empty string.
func unsupportedExtension(name: string)->string
{
    for ref names in Unsupported where Utf8.startsWith(name, names.start)
    {
        return names.extension
    }

    return ""
}

// Returns the text of the error for an extension the compiler lacks.
func unsupportedText(extension: string)->String
{
    return Format.toString("this needs the extension %, which the compiler does not support", extension)
}

impl Body
{
    // Returns the error of a name that nothing declares. `text` says so when no extension explains it.
    mtd const unknownName(line: u32, name: NameId, text = "undeclared identifier")->CompileError
    {
        let extension = unsupportedExtension(.unit.stream.names.text(name))
        return extension.count ? .nameError(line, name, unsupportedText(extension)) : .nameError(line, name, text)
    }

    // Returns the error of a built-in function whose arguments fit none of its forms.
    mtd const noOverload(word: Word, arguments: [..] const Operand, line: u32)->CompileError
    {
        let isAtomic = word >= .F_atomicAdd and word <= .F_atomicStore
        if isAtomic and
           arguments.count and
           isScalarType(arguments[0].type) and
           isFloating(scalarOf(arguments[0].type))
        {
            return .callError(word, line, unsupportedText("GL_EXT_shader_atomic_float"))
        }

        return .callError(word, line, "no matching overloaded function found")
    }

    // Returns the error of a built-in function the stage of the shader does not have.
    mtd const wrongStage(word: Word, line: u32)->CompileError
    {
        let stage        = .unit.module.stage
        let isDerivative = word >= .F_dFdx and word <= .F_fwidthCoarse
        if isDerivative and (stage == .Compute or stage == .Task or stage == .Mesh)
        {
            return .callError(word, line, unsupportedText("GL_NV_compute_shader_derivatives"))
        }

        return .callError(word, line, "the stage of the shader does not have this function")
    }
}
