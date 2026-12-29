#global #[Swag.StrictSafety]
#global export
#global namespace Vulkan.Shader

// A programmable stage of a graphics or compute pipeline.
alias Stage = ShaderTextStage

// A set of [[Gpu.Vulkan.Shader.Stage]] values.
//
// Bit `n` stands for the stage of value `n`. The bits match `VkShaderStageFlagBits` for these
// stages, so a Vulkan backend converts a set with a cast.
#[Swag.EnumFlags]
enum StageFlags: u32
{
    Vertex                     // Bit of [[Gpu.Vulkan.Shader.Stage.Vertex]].
    TessellationControl        // Bit of [[Gpu.Vulkan.Shader.Stage.TessellationControl]].
    TessellationEvaluation     // Bit of [[Gpu.Vulkan.Shader.Stage.TessellationEvaluation]].
    Geometry                   // Bit of [[Gpu.Vulkan.Shader.Stage.Geometry]].
    Fragment                   // Bit of [[Gpu.Vulkan.Shader.Stage.Fragment]].
    Compute                    // Bit of [[Gpu.Vulkan.Shader.Stage.Compute]].
    Task                       // Bit of [[Gpu.Vulkan.Shader.Stage.Task]].
    Mesh                       // Bit of [[Gpu.Vulkan.Shader.Stage.Mesh]].
}

impl Stage
{
    // Returns the set that holds only this stage.
    mtd toFlags()->StageFlags => cast(StageFlags, 1_u32 << cast(u32, me))
}
