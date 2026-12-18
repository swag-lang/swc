#include <shaderc/shaderc.h>
#include <string_view>

extern "C" const void* scope_shaderc_symbol(const char* name, size_t size)
{
    const std::string_view symbol(name, size);
#define SCOPE_SHADERC_SYMBOL(function) \
    if (symbol == #function)            \
        return reinterpret_cast<const void*>(&function)

    SCOPE_SHADERC_SYMBOL(shaderc_compiler_initialize);
    SCOPE_SHADERC_SYMBOL(shaderc_compiler_release);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_initialize);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_release);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_add_macro_definition);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_source_language);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_target_env);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_target_spirv);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_optimization_level);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_generate_debug_info);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_auto_bind_uniforms);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_options_set_auto_map_locations);
    SCOPE_SHADERC_SYMBOL(shaderc_compile_into_spv);
    SCOPE_SHADERC_SYMBOL(shaderc_result_release);
    SCOPE_SHADERC_SYMBOL(shaderc_result_get_length);
    SCOPE_SHADERC_SYMBOL(shaderc_result_get_bytes);
    SCOPE_SHADERC_SYMBOL(shaderc_result_get_compilation_status);
    SCOPE_SHADERC_SYMBOL(shaderc_result_get_error_message);
    SCOPE_SHADERC_SYMBOL(shaderc_get_spv_version);

#undef SCOPE_SHADERC_SYMBOL
    return nullptr;
}
