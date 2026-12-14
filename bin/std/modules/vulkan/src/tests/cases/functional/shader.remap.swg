#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The reflection lists the located inputs and outputs of a stage, without its built-ins.
#test
{
    let stage = expect Vulkan.Shader.Reflection.parse(loadFixtureWords("resources.spv").toSlice())
    Swag.require(stage.inputs.count == 2 and stage.outputs.count == 1)
    Swag.require(stage.inputs[0].name == "uv" and stage.inputs[0].location == 0)
    Swag.require(stage.inputs[1].name == "layer" and stage.inputs[1].location == 1)
    Swag.require(stage.outputs[0].name == "result" and stage.outputs[0].location == 0)

    let compute = expect Vulkan.Shader.Reflection.parse(loadFixtureWords("fill.spv").toSlice())
    Swag.require(compute.inputs.isEmpty() and compute.outputs.isEmpty())
}

// A remap moves resources and interface variables by name, a block by its block name, and
// ignores names the module does not declare.
#test
{
    var words                                          = loadFixtureWords("resources.spv")
    let size                                           = words.count
    let bindings: [4] Vulkan.Shader.BindingAssignment  = [{"Frame", 3, 7}, {"baseColor", 0, 5}, {"Lights", 1, 9}, {"absent", 4, 4}]
    let inputs:   [1] Vulkan.Shader.LocationAssignment = [{"layer", 4}]
    let outputs:  [1] Vulkan.Shader.LocationAssignment = [{"result", 2}]
    expect Vulkan.Shader.Remap{bindings: bindings, inputs: inputs, outputs: outputs}.apply(words.toSlice())
    Swag.require(words.count == size)

    let stage = expect Vulkan.Shader.Reflection.parse(words.toSlice())

    func find(stage: Vulkan.Shader.Reflection, name: string)->Vulkan.Shader.Binding
    {
        for binding in stage.bindings where binding.name == name
        {
            return deref binding
        }

        Swag.require(false, "the binding is missing")
        return {}
    }

    let frame = find(stage, "frame")
    Swag.require(frame.set == 3 and frame.binding == 7 and frame.kind == .UniformBuffer)
    let baseColor = find(stage, "baseColor")
    Swag.require(baseColor.set == 0 and baseColor.binding == 5)
    let lights = find(stage, "Lights")
    Swag.require(lights.set == 1 and lights.binding == 9)
    let mask = find(stage, "mask")
    Swag.require(mask.set == 1 and mask.binding == 1)
    Swag.require(stage.inputs[1].name == "layer" and stage.inputs[1].location == 4)
    Swag.require(stage.outputs[0].location == 2)

    let malformed: [3] u32 = [1, 2, 3]
    var failure:   Swag.Error
    var copy = malformed
    discard catch Vulkan.Shader.Remap{bindings: bindings}.apply(copy) into failure
    Swag.require(failure.value() != null)
}
