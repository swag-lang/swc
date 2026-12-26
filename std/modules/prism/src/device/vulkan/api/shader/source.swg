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

// The input of one shader compilation: the text of a stage in Swag.
//
// The text names the function of the stage with the bits of its generic arguments, then holds the files that declare it:
//
// ```text
// //@swag shadeScene 1 16
// //@file scene.swg
// ...
// ```
//
// The function gives its stage, its bindings and its locations. The entry point of the SPIR-V is `main`. Every field is
// borrowed for the duration of a call.
struct Source
{
    public
    {
        text:     string     // The stage in Swag.
        stage:    Stage      // Stage that the function implements.
        fileName: string = "shader"     // Name reported in diagnostics.
    }
}
