#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// The interface of pbr.frag is reported through the entry point: two varyings, one color output
// and the push constant free descriptor of the light buffer.
#test
{
    var module = loadModule("pbr.spv")
    let entry  = unwrap module.entry("main")

    Swag.require(entry.inputs.count == 2)
    Swag.require(entry.inputs[0].location == 0 and entry.inputs[0].components == 3)
    Swag.require(entry.inputs[1].location == 1 and entry.inputs[1].components == 3)
    Swag.require(entry.inputs[0].kind == Gpu.SoftGpu.Spirv.ComponentKind.Float)
    Swag.require(entry.outputs.count == 1)
    Swag.require(entry.outputs[0].location == 0 and entry.outputs[0].components == 4)

    Swag.require(entry.descriptors.count == 1)
    Swag.require(entry.descriptors[0].set == 0 and entry.descriptors[0].binding == 2)
    Swag.require(entry.descriptors[0].kind == Gpu.SoftGpu.Spirv.DescriptorKind.StorageBuffer)
    Swag.require(not entry.discards)
    Swag.require(not entry.writesDepth)
}
