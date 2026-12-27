#global export
#global namespace Vulkan.Shader

// A programmable stage of a graphics or compute pipeline.
alias Stage = ShaderTextStage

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
}
