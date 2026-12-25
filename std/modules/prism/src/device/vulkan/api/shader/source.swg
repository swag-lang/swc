#global public
#global namespace Vulkan.Shader

using Core

// A preprocessor definition that selects a shader variant.
struct Define
{
    public
    {
        name:  string          // Macro name.
        value: string = ""     // Macro body; empty defines the name without a value.
    }
}

// The rules a GLSL source is written to.
enum Dialect
{
    // GLSL for Vulkan: every resource has a set and a binding, every stage interface variable a
    // location, and push constants and separate images and samplers are available.
    Vulkan

    // GLSL for Vulkan whose uniform blocks, samplers and interface variables may omit their
    // bindings and locations. The compiler numbers them itself in each stage, keeps every name,
    // and leaves the numbers to [[Prism.Vulkan.Shader.Remap]], which matches the stages of a pipeline by name.
    Implicit

    // Swag: the text names the function of the stage, and holds the files that declare it. The function gives its stage,
    // its bindings and its locations.
    Swag
}

// The input of one shader compilation: its text, its stage and its variant definitions.
//
// Every field is borrowed for the duration of a call. A shader cache expands the
// `#include "name"` lines of the text before it compiles; [[Prism.Vulkan.Shader.Compiler.compile]] alone
// does not.
struct Source
{
    public
    {
        text:           string                           // GLSL source text.
        stage:          Stage                            // Stage the text implements.
        entryPoint:     string            = "main"       // Name of the entry point function.
        fileName:       string            = "shader"     // Name reported in diagnostics.
        defines:        [..] const Define = []           // Variant definitions, in any order.
        dialect:        Dialect           = .Vulkan      // Rules the text follows.
        compileOptions: CompileOptions    = {}           // Options of the compiler; every field is included in the cook key.
        features:       string            = ""           // Device features that change the compiled code beyond the text; part of the cook key.
    }
}

// Target every compilation produces: the Vulkan version and the SPIR-V version, part of each
// cook key.
const TargetEnvironment = "vulkan1.3 spirv1.6"
