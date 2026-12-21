#global private

using Core, Prism.Vulkan, Viewers.Model

// Scope's bundled compiler produces a reflectable shader without a Vulkan device.
#test
{
    const Glsl = """
                 #version 450
                 layout(local_size_x = 8, local_size_y = 4) in;
                 layout(std430) buffer Values { uint values[]; };
                 void main()
                 {
                     values[gl_LocalInvocationIndex] = gl_LocalInvocationIndex;
                 }
                 """

    let compiler = unwrap (expect modelShaderCompiler())
    let words    = expect compiler.compileShader({text: Glsl, stage: .Compute, dialect: .Implicit})
    let stage    = expect Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.stage == .Compute and stage.entryPoint == "main")
    Swag.require(stage.workgroupSize[0] == 8 and stage.workgroupSize[1] == 4 and stage.workgroupSize[2] == 1)
    Swag.require(stage.bindings.count == 1)
    Swag.require(stage.bindings[0].kind == .StorageBuffer and stage.bindings[0].name == "Values")
}
