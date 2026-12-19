#global private
#global namespace Vulkan

using Core

// A compute shader reports its stage, workgroup size, storage buffer and push constants.
#test
{
    let words = loadFixtureWords("fill.spv")
    let stage = expect Vulkan.Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.stage == .Compute and stage.entryPoint == "main")
    Swag.require(stage.workgroupSize[0] == 64 and stage.workgroupSize[1] == 1 and stage.workgroupSize[2] == 1)
    Swag.require(stage.bindings.count == 1)
    let values = stage.bindings[0]
    Swag.require(values.set == 0 and values.binding == 0 and values.kind == .StorageBuffer and values.count == 1)
    Swag.require(values.stages == .Compute and values.name == "Values")
    Swag.require(stage.pushConstants.offset == 0 and stage.pushConstants.size == 12)
    Swag.require(stage.pushConstants.stages == .Compute)
}

// Every common resource kind, array sizes and a push-constant block that starts past zero.
#test
{
    let words = loadFixtureWords("resources.spv")
    let stage = expect Vulkan.Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.stage == .Fragment)

    struct Expected { set, binding: u32; kind: Vulkan.Shader.ResourceKind; count: u32; name: string }
    let expected: [8] Expected = [
        {0, 0, .CombinedImageSampler, 1, "baseColor"},
        {0, 1, .SampledImage,         4, "layers"},
        {0, 2, .Sampler,              1, "linearSampler"},
        {1, 0, .UniformBuffer,        1, "frame"},
        {1, 1, .StorageImage,         1, "mask"},
        {1, 2, .StorageBuffer,        1, "Lights"},
        {2, 0, .SampledImage,         0, "bindless"},
        {0, 0, .Sampler,              0, ""}]
    Swag.require(stage.bindings.count == 7)
    for index in 7
    {
        let binding = stage.bindings[index]
        let wanted  = expected[index]
        Swag.require(binding.set == wanted.set and binding.binding == wanted.binding)
        Swag.require(binding.kind == wanted.kind and
                     binding.count == wanted.count and
                     binding.name == wanted.name)
        Swag.require(binding.stages == .Fragment)
    }

    // The block skips its first 16 bytes, then holds a mat4 and a vec4.
    Swag.require(stage.pushConstants.offset == 16 and stage.pushConstants.size == 80)
}

// Merging the stages of a pipeline unites shared bindings and push-constant ranges.
#test
{
    let compute  = expect Vulkan.Shader.Reflection.parse(loadFixtureWords("fill.spv").toSlice())
    let fragment = expect Vulkan.Shader.Reflection.parse(loadFixtureWords("resources.spv").toSlice())
    let alone    = expect Vulkan.Shader.Layout.merge([compute])
    Swag.require(alone.setCount == 1 and alone.bindings.count == 1)
    Swag.require(alone.pushConstants.offset == 0 and alone.pushConstants.size == 12)

    // Set 0 binding 0 is a storage buffer in one stage and a combined sampler in the other.
    var conflict: Swag.Error
    discard catch Vulkan.Shader.Layout.merge([compute, fragment]) into conflict
    Swag.require(conflict.value() != null)

    var twice = expect Vulkan.Shader.Layout.merge([fragment, fragment])
    Swag.require(twice.setCount == 3 and twice.bindings.count == 7)
    Swag.require(twice.pushConstants.offset == 16 and
                 twice.pushConstants.size == 80 and
                 twice.pushConstants.stages == .Fragment)

    // Stages no reflection covered see every binding and the push constants once added.
    twice.addStages(.Task | .Mesh)
    for binding in twice.bindings
    {
        Swag.require(binding.stages == .Fragment | .Task | .Mesh)
    }

    Swag.require(twice.pushConstants.stages == .Fragment | .Task | .Mesh)
}

// Malformed modules are rejected; a module stored in the other byte order is swapped.
#test
{
    let bytes:     [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    var malformed: Swag.Error
    discard catch Vulkan.Shader.wordsFromBytes(bytes) into malformed
    Swag.require(malformed.value() != null)

    let words = loadFixtureWords("fill.spv")
    var swapped: Array!{u32}
    for word in words
    {
        swapped.add(Swag.byteSwap(word))
    }

    let restored = expect Vulkan.Shader.wordsFromBytes(Swag.makeSlice(cast([*] const u8, swapped.buffer), swapped.count * 4))
    Swag.require(restored.count == words.count and restored[5] == words[5])
    var truncated: Swag.Error
    discard catch Vulkan.Shader.Reflection.parse(words[0 until 4]) into truncated
    Swag.require(truncated.value() != null)
}
