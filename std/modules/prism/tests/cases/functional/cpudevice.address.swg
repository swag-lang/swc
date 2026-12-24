#global private

using Core

// A compute shader reads and writes buffers of the CPU device by the addresses that the device gives them. The
// GLSL compiler of Prism refuses buffer references, so the pipeline takes the SPIR-V of `device-address.comp`.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var words              = SoftGpu.loadWords("device-address.spv")
    let pipeline           = expect device.createComputeOf(ComputePipelineDesc{shaders: {name: "test.AddressCompute"}, pushConstantBytes: 16}, words.toSlice())
    let values:    [8] u32 = [1, 2, 3, 4, 5, 6, 7, 8]
    let bytes              = Swag.makeSlice(cast([*] const u8, values.buffer), 32)
    let source             = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Storage, deviceAddress: true}, bytes)
    let target             = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Storage, memory: .Upload, deviceAddress: true}, [])
    let addresses: [2] u64 = [gpu.bufferAddress(source), gpu.bufferAddress(target)]

    var list: CommandList
    list.setPipeline(pipeline)
    list.setPushConstants(addresses)
    list.dispatch(2)
    discard expect submitList(gpu, ref list)

    let mapped = expect gpu.mapBuffer(target)
    for i in 8
    {
        Swag.require(deref cast(*const u32, mapped.buffer + i * 4) == (8 - cast(u32, i)) * 2)
    }
}
