#global export
#global namespace Vulkan.Shader

// A programmable stage of a graphics or compute pipeline.
enum Stage: u32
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

// A set of [[Prism.Vulkan.Shader.Stage]] values.
//
// Bit `n` stands for the stage of value `n`. The bits match `VkShaderStageFlagBits` for these
// stages, so a Vulkan backend converts a set with a cast.
#[Swag.EnumFlags]
enum StageFlags: u32
{
    Vertex                     // Bit of [[Prism.Vulkan.Shader.Stage.Vertex]].
    TessellationControl        // Bit of [[Prism.Vulkan.Shader.Stage.TessellationControl]].
    TessellationEvaluation     // Bit of [[Prism.Vulkan.Shader.Stage.TessellationEvaluation]].
    Geometry                   // Bit of [[Prism.Vulkan.Shader.Stage.Geometry]].
    Fragment                   // Bit of [[Prism.Vulkan.Shader.Stage.Fragment]].
    Compute                    // Bit of [[Prism.Vulkan.Shader.Stage.Compute]].
    Task                       // Bit of [[Prism.Vulkan.Shader.Stage.Task]].
    Mesh                       // Bit of [[Prism.Vulkan.Shader.Stage.Mesh]].
}

impl Stage
{
    // Returns the set that holds only this stage.
    func toFlags(me)->StageFlags => cast(StageFlags, 1_u32 << cast(u32, me))

    // Returns the stable lower-case name of the stage, used in cache keys.
    func name(me)->string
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
