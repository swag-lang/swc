#global public
#global namespace Shader

using Core

#static if #os == Swag.TargetOs.Windows
{
    // File name of the shaderc library shipped with the Vulkan SDK.
    const CompilerLibraryName = "shaderc_shared.dll"
}
else
{
    // File name of the shaderc library installed with the system packages.
    const CompilerLibraryName = "libshaderc.so.1"
}

// Reports a shader that did not compile; the message holds the compiler's diagnostics.
struct CompileError
{
    public
    {
        using base: Swag.BaseError     // Error state; the message holds the diagnostics.
    }
}

// Selects the shaderc optimization applied before the driver compiles the SPIR-V.
enum OptimizationLevel
{
    None          // Do not optimize the SPIR-V.
    Size          // Optimize the SPIR-V for size.
    Performance   // Optimize the SPIR-V for performance.
}

// Options that affect the SPIR-V produced for a shader source.
//
// Every field is part of the shader cache key. The [[Vulkan.Shader.Dialect.Implicit]] dialect always
// keeps names and assigns missing bindings and locations so reflection and [[Vulkan.Shader.Remap]] keep working.
struct CompileOptions
{
    public
    {
        optimization:       OptimizationLevel = .Performance    // Optimization applied by shaderc.
        debugInfo:          bool               = false          // Generate source debug information; Implicit forces it to preserve names.
        autoBindUniforms:   bool               = false          // Assign bindings to resources without them.
        autoMapLocations:   bool               = false          // Assign locations to stage inputs and outputs without them.
    }
}

// Compiles GLSL to SPIR-V at run time through a dynamically loaded shaderc library.
//
// Shipped builds load SPIR-V cooked in advance through a [[Vulkan.Shader.Cache]] and need no compiler. A
// compiler can be used from several threads at once: each compilation takes a shaderc compiler
// no other compilation uses, created on demand and kept for the next one, so that compilations
// on different threads run in parallel.
#[Swag.NoCopy]
struct Compiler
{
    library: NativeLibrary
    lock:    Swag.Mutex        // Guards `handles` and `idle`.
    handles: Array!{*void}     // Every shaderc compiler created, released with the compiler.
    idle:    Array!{*void}     // Of them, those no compilation uses now.

    late initialize:       Shaderc.shaderc_compiler_initialize_fn
    late release:          Shaderc.shaderc_compiler_release_fn
    late createOptions:    Shaderc.shaderc_compile_options_initialize_fn
    late releaseOptions:   Shaderc.shaderc_compile_options_release_fn
    late addDefine:        Shaderc.shaderc_compile_options_add_macro_definition_fn
    late setLanguage:      Shaderc.shaderc_compile_options_set_source_language_fn
    late setTarget:        Shaderc.shaderc_compile_options_set_target_env_fn
    late setSpirv:         Shaderc.shaderc_compile_options_set_target_spirv_fn
    late setOptimization:  Shaderc.shaderc_compile_options_set_optimization_level_fn
    late setDebugInfo:     Shaderc.shaderc_compile_options_set_generate_debug_info_fn
    late setAutoBind:      Shaderc.shaderc_compile_options_set_bool_fn
    late setAutoLocations: Shaderc.shaderc_compile_options_set_bool_fn
    late compileToSpirv:   Shaderc.shaderc_compile_into_spv_fn
    late releaseResult:    Shaderc.shaderc_result_release_fn
    late resultLength:     Shaderc.shaderc_result_get_length_fn
    late resultBytes:      Shaderc.shaderc_result_get_bytes_fn
    late resultStatus:     Shaderc.shaderc_result_get_compilation_status_fn
    late resultMessage:    Shaderc.shaderc_result_get_error_message_fn

    public readonly identity: String     // Names the compiler and its code generation in cache keys.
}

impl Compiler
{
    // Releases the shaderc compilers, then the library.
    mtd opDrop()
    {
        for handle in .handles
        {
            .release(handle)
        }
    }

    // Loads shaderc from the Vulkan SDK environment variable, then from a standard Windows SDK
    // installation, and finally asks the platform loader to find the usual library name.
    //
    // Fails when the library or one of its entry points is missing.
    func load()->Compiler fail
    {
        let sdk = Env.variable("VULKAN_SDK")
        if not sdk.isEmpty()
        {
            var libraryDirectory = "lib"
            #static if #os == Swag.TargetOs.Windows
            {
                libraryDirectory = "Bin"
            }

            let path = Path.combine(Path.combine(sdk, libraryDirectory), CompilerLibraryName)
            for 1
            {
                let candidate = catch loadFrom(path) { continue }
                return candidate
            }
        }

        #static if #os == Swag.TargetOs.Windows
        {
            let localAppData = Env.variable("LOCALAPPDATA")
            if not localAppData.isEmpty()
            {
                let sdkRoot = Path.combine(localAppData, "VulkanSDK")
                for 1
                {
                    let versions = catch Directory.enumerateDirectories(sdkRoot) { continue }
                    for version in versions
                    {
                        let path = Path.combine(Path.combine(version.fullName, "Bin"), CompilerLibraryName)
                        var candidate: Compiler
                        candidate = catch loadFrom(path) { continue }
                        return candidate
                    }
                }
            }
        }

        return try loadFrom(CompilerLibraryName)
    }

    // Loads shaderc from `path`.
    //
    // The identity of the compiler combines the SPIR-V version it reports with the SPIR-V
    // generator word and the digest of a probe shader it compiles, so that a different compiler
    // build that changes code generation also changes every cache key.
    func loadFrom(path: string)->Compiler fail
    {
        func symbol!{T}(library: *const NativeLibrary, name: string)->T fail
        {
            let address = library.symbol(name)
            if not address
            {
                fail Swag.SystemError{"a required shaderc entry point is missing"}
            }

            return cast(T, address)
        }

        var result: #returntype
        result.library = try NativeLibrary.load(path)
        let library = ref result.library
        result.initialize       = try symbol!{Shaderc.shaderc_compiler_initialize_fn}(library, "shaderc_compiler_initialize")
        result.release          = try symbol!{Shaderc.shaderc_compiler_release_fn}(library, "shaderc_compiler_release")
        result.createOptions    = try symbol!{Shaderc.shaderc_compile_options_initialize_fn}(library, "shaderc_compile_options_initialize")
        result.releaseOptions   = try symbol!{Shaderc.shaderc_compile_options_release_fn}(library, "shaderc_compile_options_release")
        result.addDefine        = try symbol!{Shaderc.shaderc_compile_options_add_macro_definition_fn}(library, "shaderc_compile_options_add_macro_definition")
        result.setLanguage      = try symbol!{Shaderc.shaderc_compile_options_set_source_language_fn}(library, "shaderc_compile_options_set_source_language")
        result.setTarget        = try symbol!{Shaderc.shaderc_compile_options_set_target_env_fn}(library, "shaderc_compile_options_set_target_env")
        result.setSpirv         = try symbol!{Shaderc.shaderc_compile_options_set_target_spirv_fn}(library, "shaderc_compile_options_set_target_spirv")
        result.setOptimization  = try symbol!{Shaderc.shaderc_compile_options_set_optimization_level_fn}(library, "shaderc_compile_options_set_optimization_level")
        result.setDebugInfo     = try symbol!{Shaderc.shaderc_compile_options_set_generate_debug_info_fn}(library, "shaderc_compile_options_set_generate_debug_info")
        result.setAutoBind      = try symbol!{Shaderc.shaderc_compile_options_set_bool_fn}(library, "shaderc_compile_options_set_auto_bind_uniforms")
        result.setAutoLocations = try symbol!{Shaderc.shaderc_compile_options_set_bool_fn}(library, "shaderc_compile_options_set_auto_map_locations")
        result.compileToSpirv   = try symbol!{Shaderc.shaderc_compile_into_spv_fn}(library, "shaderc_compile_into_spv")
        result.releaseResult    = try symbol!{Shaderc.shaderc_result_release_fn}(library, "shaderc_result_release")
        result.resultLength     = try symbol!{Shaderc.shaderc_result_get_length_fn}(library, "shaderc_result_get_length")
        result.resultBytes      = try symbol!{Shaderc.shaderc_result_get_bytes_fn}(library, "shaderc_result_get_bytes")
        result.resultStatus     = try symbol!{Shaderc.shaderc_result_get_compilation_status_fn}(library, "shaderc_result_get_compilation_status")
        result.resultMessage    = try symbol!{Shaderc.shaderc_result_get_error_message_fn}(library, "shaderc_result_get_error_message")
        let spirvVersion = try symbol!{Shaderc.shaderc_get_spv_version_fn}(library, "shaderc_get_spv_version")

        result.idle.add(try result.createHandle())

        // Identify the code generation by what it produces for a fixed probe.
        const Probe = "#version 450\nlayout(location = 0) out vec4 color;\nvoid main() { color = vec4(gl_FragCoord.xy, 0.0, 1.0); }\n"
        let probe = try result.compile({text: Probe, stage: .Fragment, fileName: "identity-probe.frag"})
        var version, revision: u32
        spirvVersion(ref version, ref revision)
        let bytes = Swag.makeSlice(cast([*] const u8, cast([*] const void, probe.storage())), probe.count * #sizeof(u32))
        result.identity = Format.toString("shaderc/spirv-%-%/generator-%/", version, revision, probe[2])
        for word in Hash.Sha256.compute(bytes)
        {
            result.identity += Format.toString("%", word)
        }

        return result
    }

    // Compiles `source` to SPIR-V words for Vulkan 1.3 (SPIR-V 1.6), using its compile options.
    //
    // Fails with a [[Vulkan.Shader.CompileError]] whose message holds the diagnostics when the source
    // does not compile.
    mtd compile(source: Source)->Array!{u32} fail
    {
        let options = .createOptions()
        if not options
        {
            fail Swag.SystemError{"shaderc could not create compile options"}
        }

        defer .releaseOptions(unwrap options)
        .setLanguage(options, Shaderc.shaderc_source_language_glsl)
        .setTarget(options, Shaderc.shaderc_target_env_vulkan, Shaderc.shaderc_env_version_vulkan_1_3)
        .setSpirv(options, Shaderc.shaderc_spirv_version_1_6)
        switch source.compileOptions.optimization
        {
        case .None:        .setOptimization(options, Shaderc.shaderc_optimization_level_zero)
        case .Size:        .setOptimization(options, Shaderc.shaderc_optimization_level_size)
        case .Performance: .setOptimization(options, Shaderc.shaderc_optimization_level_performance)
        }

        if source.compileOptions.debugInfo or source.dialect == .Implicit
        {
            // shaderc retains OpName instructions through optimization when debug info is enabled.
            // Implicit shaders need those names for the existing resource and varying remap.
            .setDebugInfo(options)
        }

        .setAutoBind(options, source.compileOptions.autoBindUniforms or source.dialect == .Implicit)
        .setAutoLocations(options, source.compileOptions.autoMapLocations or source.dialect == .Implicit)

        for define in source.defines
        {
            .addDefine(options, define.name.buffer, define.name.count, define.value.buffer, define.value.count)
        }

        let handle = try .acquire()
        defer .giveBack(handle)
        var fileName:   String = source.fileName
        var entryPoint: String = source.entryPoint
        let compiled = .compileToSpirv(handle, source.text.buffer, source.text.count, kindOf(source.stage), fileName.buffer, entryPoint.buffer, options)
        if not compiled
        {
            fail Swag.SystemError{"shaderc could not compile the source"}
        }

        defer .releaseResult(unwrap compiled)
        if .resultStatus(compiled) != Shaderc.shaderc_compilation_status_success
        {
            let message = .resultMessage(compiled)
            fail CompileError{Errors.mkString(message ? cast(string, cast(const cstring, message)) : "shader compilation failed")}
        }

        let length = .resultLength(compiled)
        let bytes  = .resultBytes(compiled)
        if not bytes or length % #sizeof(u32) != 0
        {
            fail CompileError{"shaderc produced a malformed SPIR-V module"}
        }

        var result: #returntype
        result.resize(length / #sizeof(u32))
        Swag.memcpy(result.storage(), bytes, length)
        return result
    }

    // Creates one more shaderc compiler, released with this one.
    private mtd createHandle()->*void fail
    {
        let handle = .initialize()
        if not handle
        {
            fail Swag.SystemError{"shaderc could not create a compiler"}
        }

        .lock.lock()
        defer .lock.unlock()
        .handles.add(handle)
        return handle
    }

    // Takes a shaderc compiler no compilation uses, creating one when every one is busy.
    private mtd acquire()->*void fail
    {
        scope
        {
            .lock.lock()
            defer .lock.unlock()
            if .idle.count
            {
                return .idle.popBack()
            }
        }

        return try .createHandle()
    }

    // Gives back a shaderc compiler `acquire` took.
    private mtd giveBack(handle: *void)
    {
        .lock.lock()
        defer .lock.unlock()
        .idle.add(handle)
    }

    private func kindOf(stage: Stage)->s32
    {
        switch stage
        {
        case .Vertex:                 return Shaderc.shaderc_glsl_vertex_shader
        case .TessellationControl:    return Shaderc.shaderc_glsl_tess_control_shader
        case .TessellationEvaluation: return Shaderc.shaderc_glsl_tess_evaluation_shader
        case .Geometry:               return Shaderc.shaderc_glsl_geometry_shader
        case .Fragment:               return Shaderc.shaderc_glsl_fragment_shader
        case .Compute:                return Shaderc.shaderc_glsl_compute_shader
        case .Task:                   return Shaderc.shaderc_glsl_task_shader
        case .Mesh:                   return Shaderc.shaderc_glsl_mesh_shader
        }
    }
}
