#global #[Swag.StrictSafety]
#global public

using Core

// Reports a shader that did not compile; the message holds the compiler's diagnostics.
struct ShaderCompilationError
{
    public
    {
        using base: Swag.BaseError     // Error state; the message holds the diagnostics.
    }
}

// A programmable stage of a graphics or compute pipeline.
enum ShaderTextStage: u32
{
    Vertex                     // Vertex shader.
    TessellationControl        // Tessellation control (hull) shader.
    TessellationEvaluation     // Tessellation evaluation (domain) shader.
    Geometry                   // Geometry shader.
    Fragment                   // Fragment (pixel) shader.
    Compute                    // Compute shader.
    Task                       // Task (amplification) shader of a mesh pipeline.
    Mesh                       // Mesh shader.
}

impl ShaderTextStage
{
    // Returns the stable lower-case name of the stage, used in cache keys.
    mtd name()->string
    {
        switch me
        {
        case .Vertex:                 return "vertex"
        case .TessellationControl:    return "tesscontrol"
        case .TessellationEvaluation: return "tessevaluation"
        case .Geometry:               return "geometry"
        case .Fragment:               return "fragment"
        case .Compute:                return "compute"
        case .Task:                   return "task"
        case .Mesh:                   return "mesh"
        }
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
struct ShaderTextSource
{
    public
    {
        text:           string                      // The stage in Swag.
        stage:          ShaderTextStage             // Stage that the function implements.
        fileName:       string = "shader"           // Name reported in diagnostics.
        localCacheOnly: bool                        // Looks up the stage in local and baked cache tiers.
    }
}

// The SPIR-V magic number, the first word of every module.
const ShaderSpirvMagic = 0x07230203_u32

// Returns the SPIR-V words held by `bytes`, in the host byte order.
//
// Fails when the size is not a multiple of four bytes or the magic number is missing. A module
// stored in the opposite byte order is swapped.
func decodeShaderWords(bytes: [..] const u8)->Array!{u32} fail
{
    if bytes.count < 20 or bytes.count % 4 != 0
    {
        fail Errors.InvalidFormatError{"a SPIR-V module holds a whole number of words and a header"}
    }

    var result: #returntype
    result.resize(bytes.count / 4)
    Slice.copy(Slice.asMutableBytes(result.toSlice()), bytes)
    if result[0] == Swag.byteSwap(ShaderSpirvMagic)
    {
        for ref word in result
        {
            deref word = Swag.byteSwap(deref word)
        }
    }

    if result[0] != ShaderSpirvMagic
    {
        fail Errors.InvalidFormatError{"the data is not a SPIR-V module"}
    }

    return result
}
