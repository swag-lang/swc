#global public
#global namespace Vulkan.Shader

using Core

// Reports a shader that did not compile; the message holds the compiler's diagnostics.
struct CompileError
{
    public
    {
        using base: Swag.BaseError     // Error state; the message holds the diagnostics.
    }
}

// Selects the optimization applied to the SPIR-V before the driver compiles it.
enum OptimizationLevel
{
    None            // Do not optimize the SPIR-V.
    Size            // Optimize the SPIR-V for size.
    Performance     // Optimize the SPIR-V for performance.
}

// Options that affect the SPIR-V produced for a shader source.
//
// Every field is part of the shader cache key. The [[Prism.Vulkan.Shader.Dialect.Implicit]] dialect always
// keeps names and assigns missing bindings and locations so reflection and [[Prism.Vulkan.Shader.Remap]] keep working.
struct CompileOptions
{
    public
    {
        optimization: OptimizationLevel = .Performance     // Optimization of the SPIR-V.

        // Add the text of the source, the names, and the line of each statement. The lines need
        // [[Prism.Vulkan.Shader.OptimizationLevel.None]]: optimized SPIR-V has none.
        // [[Prism.Vulkan.Shader.Dialect.Implicit]] always keeps the names.
        debugInfo: bool = false

        autoBindUniforms: bool = false     // Assign bindings to resources without them.
        autoMapLocations: bool = false     // Assign locations to stage inputs and outputs without them.
    }
}

// Compiles GLSL and Swag sources to SPIR-V, without any library or tool to install.
//
// A compiler holds nothing: copies are free, and one can serve several threads at once. The
// storage of the compilations is kept from one to the next, and shared by all compilers.
struct Compiler {}

impl Compiler
{
    // Names the compiler and the code it generates, for the keys of shader caches. A change of the
    // compiler that changes the words of any shader takes the next number, so the caches compile
    // again.
    func identity()->string => "prism-glsl/1"

    // Compiles `source` to SPIR-V words for Vulkan 1.3 (SPIR-V 1.6), using its compile options.
    //
    // Fails with a [[Prism.Vulkan.Shader.CompileError]] whose message holds the diagnostics when the source
    // does not compile.
    mtd const compile(source: Source)->Array!{u32} fail
    {
        if source.dialect == .Swag
        {
            return try compileSwagStage(source.text, source.entryPoint)
        }

        var result: #returntype
        try Glsl.compileShader(ref source, ref result)
        return result
    }
}
