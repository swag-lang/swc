#global internal
#global namespace Vulkan.Shader.Shaderc

/*
Raw shaderc C ABI declarations. Function pointers borrow the loaded library; the shader
compiler loads `libshaderc.so.1` or `shaderc_shared.dll` before resolving its entry points.
*/

const shaderc_glsl_vertex_shader          = 0_s32
const shaderc_glsl_fragment_shader        = 1_s32
const shaderc_glsl_compute_shader         = 2_s32
const shaderc_glsl_geometry_shader        = 3_s32
const shaderc_glsl_tess_control_shader    = 4_s32
const shaderc_glsl_tess_evaluation_shader = 5_s32
const shaderc_glsl_task_shader            = 26_s32
const shaderc_glsl_mesh_shader            = 27_s32

const shaderc_source_language_glsl           = 0_s32
const shaderc_target_env_vulkan              = 0_s32
const shaderc_env_version_vulkan_1_3         = 0x00403000_u32
const shaderc_spirv_version_1_6              = 0x00010600_u32
const shaderc_compilation_status_success     = 0_s32
const shaderc_optimization_level_zero        = 0_s32
const shaderc_optimization_level_size        = 1_s32
const shaderc_optimization_level_performance = 2_s32

#[Swag.CallingConvention(.C)]
alias shaderc_compiler_initialize_fn                     = func()->maybe *void
#[Swag.CallingConvention(.C)]
alias shaderc_compiler_release_fn                        = func(*void)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_initialize_fn              = func()->maybe *void
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_release_fn                 = func(*void)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_add_macro_definition_fn    = func(*void, [*] const u8, u64, maybe [*] const u8, u64)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_source_language_fn     = func(*void, s32)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_target_env_fn          = func(*void, s32, u32)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_target_spirv_fn        = func(*void, u32)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_optimization_level_fn  = func(*void, s32)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_generate_debug_info_fn = func(*void)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_options_set_bool_fn                = func(*void, bool)
#[Swag.CallingConvention(.C)]
alias shaderc_compile_into_spv_fn                        = func(*void, [*] const u8, u64, s32, maybe [*] const u8, maybe [*] const u8, *void)->maybe *void
#[Swag.CallingConvention(.C)]
alias shaderc_result_release_fn                          = func(*void)
#[Swag.CallingConvention(.C)]
alias shaderc_result_get_length_fn                       = func(*void)->u64
#[Swag.CallingConvention(.C)]
alias shaderc_result_get_bytes_fn                        = func(*void)->maybe [*] const u8
#[Swag.CallingConvention(.C)]
alias shaderc_result_get_compilation_status_fn           = func(*void)->s32
#[Swag.CallingConvention(.C)]
alias shaderc_result_get_error_message_fn                = func(*void)->maybe [*] const u8
#[Swag.CallingConvention(.C)]
alias shaderc_get_spv_version_fn                         = func(*u32, *u32)
