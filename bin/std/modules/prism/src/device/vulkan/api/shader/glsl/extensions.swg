#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Extensions a shader can enable, one bit each.
#[Swag.EnumFlags]
enum Extensions: u64
{
    NonuniformQualifier             // GL_EXT_nonuniform_qualifier
    SamplerlessTextureFunctions     // GL_EXT_samplerless_texture_functions
    ControlFlowAttributes           // GL_EXT_control_flow_attributes
    RayQuery                        // GL_EXT_ray_query
    RayTracing                      // GL_EXT_ray_tracing: its flags and types only
    MeshShader                      // GL_EXT_mesh_shader
    ScalarBlockLayout               // GL_EXT_scalar_block_layout
    ExplicitTypes                   // GL_EXT_shader_explicit_arithmetic_types
    ExplicitTypesInt8
    ExplicitTypesInt16
    ExplicitTypesInt32
    ExplicitTypesInt64
    ExplicitTypesFloat16
    ExplicitTypesFloat32
    ExplicitTypesFloat64
    GpuShaderInt64           // GL_ARB_gpu_shader_int64
    Storage8Bit              // GL_EXT_shader_8bit_storage
    Storage16Bit             // GL_EXT_shader_16bit_storage
    AtomicInt64              // GL_EXT_shader_atomic_int64
    ImageInt64               // GL_EXT_shader_image_int64
    DemoteToHelper           // GL_EXT_demote_to_helper_invocation
    TerminateInvocation      // GL_EXT_terminate_invocation
    MemoryScopeSemantics     // GL_KHR_memory_scope_semantics
    SubgroupBasic            // GL_KHR_shader_subgroup_basic
    SubgroupVote
    SubgroupArithmetic
    SubgroupBallot
    SubgroupShuffle
    SubgroupShuffleRelative
    SubgroupClustered
    SubgroupQuad
    Multiview                // GL_EXT_multiview
    ShaderDrawParameters     // GL_ARB_shader_draw_parameters
    ViewportLayerArray       // GL_ARB_shader_viewport_layer_array
    PostDepthCoverage        // GL_ARB_post_depth_coverage
    SamplerCubeArray         // Extensions 4.50 already includes, accepted without effect.
    IncludeDirective         // GL_GOOGLE_include_directive, accepted without effect.
    SubgroupExtendedInt8     // GL_EXT_shader_subgroup_extended_types_int8
    SubgroupExtendedInt16
    SubgroupExtendedInt64
    SubgroupExtendedFloat16
    TextureShadowLod     // GL_EXT_texture_shadow_lod
}

private const NoExtension = cast(Extensions, 0_u64)

// One extension `#extension` accepts.
struct ExtensionInfo
{
    name:     string
    flags:    Extensions      // What it turns on. Empty when it brings nothing the compiler implements.
    hasMacro: bool = true     // Its name is a macro of value 1.
}

const ExtensionTable: [?] ExtensionInfo = [
    {"GL_EXT_nonuniform_qualifier", .NonuniformQualifier},
    {"GL_EXT_samplerless_texture_functions", .SamplerlessTextureFunctions},
    {"GL_EXT_control_flow_attributes", .ControlFlowAttributes},
    {"GL_EXT_ray_query", .RayQuery},
    {"GL_EXT_ray_tracing", .RayTracing},
    {"GL_EXT_mesh_shader", .MeshShader},
    {"GL_EXT_scalar_block_layout", .ScalarBlockLayout},
    {"GL_EXT_shader_explicit_arithmetic_types", .ExplicitTypes},
    {"GL_EXT_shader_explicit_arithmetic_types_int8", .ExplicitTypesInt8},
    {"GL_EXT_shader_explicit_arithmetic_types_int16", .ExplicitTypesInt16},
    {"GL_EXT_shader_explicit_arithmetic_types_int32", .ExplicitTypesInt32},
    {"GL_EXT_shader_explicit_arithmetic_types_int64", .ExplicitTypesInt64},
    {"GL_EXT_shader_explicit_arithmetic_types_float16", .ExplicitTypesFloat16},
    {"GL_EXT_shader_explicit_arithmetic_types_float32", .ExplicitTypesFloat32},
    {"GL_EXT_shader_explicit_arithmetic_types_float64", .ExplicitTypesFloat64},
    {"GL_EXT_shader_subgroup_extended_types_int8", .ExplicitTypesInt8 | .SubgroupExtendedInt8},
    {"GL_EXT_shader_subgroup_extended_types_int16", .ExplicitTypesInt16 | .SubgroupExtendedInt16},
    {"GL_EXT_shader_subgroup_extended_types_int64", .ExplicitTypesInt64 | .SubgroupExtendedInt64},
    {"GL_EXT_shader_subgroup_extended_types_float16", .ExplicitTypesFloat16 | .SubgroupExtendedFloat16},
    {"GL_ARB_gpu_shader_int64", .GpuShaderInt64},
    {"GL_EXT_shader_8bit_storage", .Storage8Bit},
    {"GL_EXT_shader_16bit_storage", .Storage16Bit},
    {"GL_EXT_shader_atomic_int64", .AtomicInt64},
    {"GL_EXT_shader_image_int64", .ImageInt64},
    {"GL_EXT_demote_to_helper_invocation", .DemoteToHelper},
    {"GL_EXT_terminate_invocation", .TerminateInvocation},
    {"GL_KHR_memory_scope_semantics", .MemoryScopeSemantics, false},
    {"GL_KHR_shader_subgroup_basic", .SubgroupBasic},
    {"GL_KHR_shader_subgroup_vote", .SubgroupVote | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_arithmetic", .SubgroupArithmetic | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_ballot", .SubgroupBallot | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_shuffle", .SubgroupShuffle | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_shuffle_relative", .SubgroupShuffleRelative | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_clustered", .SubgroupClustered | .SubgroupBasic},
    {"GL_KHR_shader_subgroup_quad", .SubgroupQuad | .SubgroupBasic},
    {"GL_EXT_multiview", .Multiview},
    {"GL_ARB_shader_draw_parameters", .ShaderDrawParameters},
    {"GL_ARB_shader_viewport_layer_array", .ViewportLayerArray, false},
    {"GL_ARB_post_depth_coverage", .PostDepthCoverage},
    {"GL_EXT_post_depth_coverage", .PostDepthCoverage},
    {"GL_ARB_texture_cube_map_array", .SamplerCubeArray},
    {"GL_GOOGLE_include_directive", .IncludeDirective},

    // Accepted without effect.
    {"GL_OES_texture_3D", NoExtension, false},
    {"GL_OES_standard_derivatives", NoExtension, false},
    {"GL_EXT_frag_depth", NoExtension, false},
    {"GL_OES_EGL_image_external", NoExtension, false},
    {"GL_OES_EGL_image_external_essl3", NoExtension, false},
    {"GL_EXT_YUV_target", NoExtension, false},
    {"GL_EXT_shader_texture_lod", NoExtension, false},
    {"GL_EXT_shadow_samplers", NoExtension, false},
    {"GL_ARB_texture_rectangle", NoExtension},
    {"GL_3DL_array_objects", NoExtension, false},
    {"GL_ARB_shading_language_420pack", NoExtension},
    {"GL_ARB_texture_gather", NoExtension},
    {"GL_ARB_gpu_shader5", NoExtension},
    {"GL_ARB_separate_shader_objects", NoExtension},
    {"GL_ARB_compute_shader", NoExtension},
    {"GL_ARB_tessellation_shader", NoExtension},
    {"GL_ARB_enhanced_layouts", NoExtension},
    {"GL_ARB_texture_multisample", NoExtension},
    {"GL_ARB_shader_texture_lod", NoExtension},
    {"GL_ARB_explicit_attrib_location", NoExtension},
    {"GL_ARB_explicit_uniform_location", NoExtension},
    {"GL_ARB_shader_image_load_store", NoExtension},
    {"GL_ARB_shader_atomic_counters", NoExtension},
    {"GL_ARB_shader_atomic_counter_ops", NoExtension, false},
    {"GL_ARB_shader_group_vote", NoExtension},
    {"GL_ARB_derivative_control", NoExtension},
    {"GL_ARB_shader_texture_image_samples", NoExtension},
    {"GL_ARB_viewport_array", NoExtension},
    {"GL_ARB_gpu_shader_fp64", NoExtension},
    {"GL_ARB_shader_ballot", NoExtension},
    {"GL_ARB_sparse_texture2", NoExtension},
    {"GL_ARB_sparse_texture_clamp", NoExtension},
    {"GL_ARB_shader_stencil_export", NoExtension},
    {"GL_ARB_cull_distance", NoExtension, false},
    {"GL_ARB_fragment_shader_interlock", NoExtension},
    {"GL_ARB_shader_clock", NoExtension, false},
    {"GL_ARB_uniform_buffer_object", NoExtension},
    {"GL_ARB_sample_shading", NoExtension},
    {"GL_ARB_shader_bit_encoding", NoExtension},
    {"GL_ARB_shader_image_size", NoExtension},
    {"GL_ARB_shader_storage_buffer_object", NoExtension},
    {"GL_ARB_shading_language_packing", NoExtension},
    {"GL_ARB_texture_query_lod", NoExtension},
    {"GL_ARB_vertex_attrib_64bit", NoExtension},
    {"GL_ARB_draw_instanced", NoExtension},
    {"GL_ARB_fragment_coord_conventions", NoExtension},
    {"GL_EXT_shader_non_constant_global_initializers", NoExtension},
    {"GL_EXT_shader_image_load_formatted", NoExtension},
    {"GL_EXT_fragment_invocation_density", NoExtension},
    {"GL_EXT_buffer_reference", NoExtension},
    {"GL_EXT_buffer_reference2", NoExtension},
    {"GL_EXT_buffer_reference_uvec2", NoExtension},
    {"GL_EXT_debug_printf", NoExtension},
    {"GL_EXT_subgroup_uniform_control_flow", NoExtension},
    {"GL_EXT_fragment_shader_barycentric", NoExtension},
    {"GL_KHR_cooperative_matrix", NoExtension},
    {"GL_GOOGLE_cpp_style_line_directive", NoExtension},
    {"GL_AMD_shader_ballot", NoExtension},
    {"GL_AMD_shader_trinary_minmax", NoExtension},
    {"GL_AMD_shader_explicit_vertex_parameter", NoExtension},
    {"GL_AMD_gcn_shader", NoExtension},
    {"GL_AMD_gpu_shader_half_float", .ExplicitTypesFloat16},
    {"GL_AMD_texture_gather_bias_lod", NoExtension},
    {"GL_AMD_gpu_shader_int16", .ExplicitTypesInt16},
    {"GL_AMD_shader_image_load_store_lod", NoExtension},
    {"GL_AMD_shader_fragment_mask", NoExtension},
    {"GL_AMD_gpu_shader_half_float_fetch", NoExtension},
    {"GL_AMD_shader_early_and_late_fragment_tests", NoExtension, false},
    {"GL_INTEL_shader_integer_functions2", NoExtension},
    {"GL_NV_sample_mask_override_coverage", NoExtension},
    {"GL_NV_viewport_array2", NoExtension},
    {"GL_NV_stereo_view_rendering", NoExtension, false},
    {"GL_NVX_multiview_per_view_attributes", NoExtension, false},
    {"GL_NV_shader_atomic_int64", NoExtension},
    {"GL_NV_conservative_raster_underestimation", NoExtension},
    {"GL_NV_shader_noperspective_interpolation", NoExtension, false},
    {"GL_NV_shader_subgroup_partitioned", NoExtension},
    {"GL_NV_shading_rate_image", NoExtension},
    {"GL_NV_ray_tracing", NoExtension},
    {"GL_NV_ray_tracing_motion_blur", NoExtension},
    {"GL_NV_fragment_shader_barycentric", NoExtension},
    {"GL_NV_compute_shader_derivatives", NoExtension},
    {"GL_NV_shader_texture_footprint", NoExtension},
    {"GL_NV_mesh_shader", NoExtension},
    {"GL_NV_cooperative_matrix", NoExtension},
    {"GL_NV_shader_sm_builtins", NoExtension},
    {"GL_NV_integer_cooperative_matrix", NoExtension},
    {"GL_NV_shader_invocation_reorder", NoExtension},
    {"GL_NV_displacement_micromap", NoExtension, false},
    {"GL_ARM_shader_core_builtins", NoExtension, false},
    {"GL_QCOM_image_processing", NoExtension},
    {"GL_ANDROID_extension_pack_es31a", NoExtension, false},
    {"GL_KHR_blend_equation_advanced", NoExtension},
    {"GL_OES_sample_variables", NoExtension, false},
    {"GL_OES_shader_image_atomic", NoExtension, false},
    {"GL_OES_shader_multisample_interpolation", NoExtension, false},
    {"GL_OES_texture_storage_multisample_2d_array", NoExtension, false},
    {"GL_EXT_geometry_shader", NoExtension, false},
    {"GL_EXT_geometry_point_size", NoExtension, false},
    {"GL_EXT_gpu_shader5", NoExtension, false},
    {"GL_EXT_primitive_bounding_box", NoExtension, false},
    {"GL_EXT_shader_io_blocks", NoExtension, false},
    {"GL_EXT_tessellation_shader", NoExtension, false},
    {"GL_EXT_tessellation_point_size", NoExtension, false},
    {"GL_EXT_texture_buffer", NoExtension, false},
    {"GL_EXT_texture_cube_map_array", NoExtension, false},
    {"GL_EXT_null_initializer", NoExtension},
    {"GL_OES_geometry_shader", NoExtension, false},
    {"GL_OES_geometry_point_size", NoExtension, false},
    {"GL_OES_gpu_shader5", NoExtension, false},
    {"GL_OES_primitive_bounding_box", NoExtension, false},
    {"GL_OES_shader_io_blocks", NoExtension, false},
    {"GL_OES_tessellation_shader", NoExtension, false},
    {"GL_OES_tessellation_point_size", NoExtension, false},
    {"GL_OES_texture_buffer", NoExtension, false},
    {"GL_OES_texture_cube_map_array", NoExtension, false},
    {"GL_EXT_shader_integer_mix", NoExtension},
    {"GL_EXT_device_group", NoExtension},
    {"GL_EXT_shader_realtime_clock", NoExtension},
    {"GL_EXT_ray_flags_primitive_culling", NoExtension},
    {"GL_EXT_ray_cull_mask", NoExtension},
    {"GL_EXT_blend_func_extended", NoExtension, false},
    {"GL_EXT_shader_implicit_conversions", NoExtension, false},
    {"GL_EXT_fragment_shading_rate", NoExtension},
    {"GL_EXT_shared_memory_block", NoExtension},
    {"GL_EXT_spirv_intrinsics", NoExtension},
    {"GL_EXT_opacity_micromap", NoExtension, false},
    {"GL_EXT_ray_tracing_position_fetch", NoExtension},
    {"GL_EXT_shader_tile_image", NoExtension, false},
    {"GL_EXT_texture_shadow_lod", .TextureShadowLod, false},
    {"GL_EXT_draw_instanced", NoExtension, false},
    {"GL_EXT_texture_array", NoExtension},
    {"GL_OVR_multiview", NoExtension},
    {"GL_OVR_multiview2", NoExtension},
    {"GL_EXT_shader_atomic_float", NoExtension},
    {"GL_EXT_shader_atomic_float2", NoExtension}
    ]

// Words that have their meaning only under one of the extensions of `flags`, from `first` to `last`.
struct GatedWords
{
    first, last: Word
    flags:       Extensions
}

// glslang takes such a word for an ordinary name until then.
const GatedWordTable: [?] GatedWords = [
    {.K_demote,                   .K_demote,                   .DemoteToHelper},
    {.K_terminateInvocation,      .K_terminateInvocation,      .TerminateInvocation},
    {.K_nonuniformEXT,            .K_nonuniformEXT,            .NonuniformQualifier},
    {.K_perprimitiveEXT,          .K_taskPayloadSharedEXT,     .MeshShader},
    {.K_rayPayloadEXT,            .K_callableDataInEXT,        .RayTracing | .RayQuery},
    {.K_ignoreIntersectionEXT,    .K_terminateRayEXT,          .RayTracing},
    {.T_int8_t,                   .T_uint8_t,                  .ExplicitTypes | .ExplicitTypesInt8 | .Storage8Bit},
    {.T_i8vec2,                   .T_u8vec4,                   .ExplicitTypes | .ExplicitTypesInt8 | .Storage8Bit},
    {.T_int16_t,                  .T_uint16_t,                 .ExplicitTypes | .ExplicitTypesInt16 | .Storage16Bit},
    {.T_i16vec2,                  .T_u16vec4,                  .ExplicitTypes | .ExplicitTypesInt16 | .Storage16Bit},
    {.T_float16_t,                .T_float16_t,                .ExplicitTypes | .ExplicitTypesFloat16 | .Storage16Bit},
    {.T_f16vec2,                  .T_f16vec4,                  .ExplicitTypes | .ExplicitTypesFloat16 | .Storage16Bit},
    {.T_f16mat2,                  .T_f16mat4x4,                .ExplicitTypes | .ExplicitTypesFloat16},
    {.T_int64_t,                  .T_uint64_t,                 .ExplicitTypes | .ExplicitTypesInt64 | .GpuShaderInt64},
    {.T_i64vec2,                  .T_u64vec4,                  .ExplicitTypes | .ExplicitTypesInt64 | .GpuShaderInt64},
    {.T_int32_t,                  .T_uint32_t,                 .ExplicitTypes | .ExplicitTypesInt32},
    {.T_i32vec2,                  .T_u32vec4,                  .ExplicitTypes | .ExplicitTypesInt32},
    {.T_float32_t,                .T_float32_t,                .ExplicitTypes | .ExplicitTypesFloat32},
    {.T_f32vec2,                  .T_f32vec4,                  .ExplicitTypes | .ExplicitTypesFloat32},
    {.T_f32mat2,                  .T_f32mat4x4,                .ExplicitTypes | .ExplicitTypesFloat32},
    {.T_float64_t,                .T_float64_t,                .ExplicitTypes | .ExplicitTypesFloat64},
    {.T_f64vec2,                  .T_f64vec4,                  .ExplicitTypes | .ExplicitTypesFloat64},
    {.T_f64mat2,                  .T_f64mat4x4,                .ExplicitTypes | .ExplicitTypesFloat64},
    {.T_i64image1D,               .T_u64image2DMSArray,        .ImageInt64},
    {.T_accelerationStructureEXT, .T_accelerationStructureEXT, .RayTracing | .RayQuery},
    {.T_rayQueryEXT,              .T_rayQueryEXT,              .RayQuery}]
