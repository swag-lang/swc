#global private
#global #[Swag.StrictSafety]

using Core, Gpu.Vulkan

func checkDescriptorOwnership(gpu, foreign: IDevice)
{
    let desc = BufferDesc{size: 16, usage: .Storage}
    let buffer = expect gpu.createBuffer(desc, [])
    let alienBuffer = expect foreign.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    defer foreign.destroyBuffer(alienBuffer)

    let first = expect gpu.createBufferDescriptor(buffer, 0, 0)
    let alien = expect foreign.createBufferDescriptor(alienBuffer, 0, 0)
    defer foreign.destroyDescriptor(alien)
    Swag.require(first.index == alien.index)

    // Complete any buffer initialization that can hold descriptor retirement open.
    var commands: CommandList
    let lists: [1] *const CommandList = [ref commands]
    let ready = expect gpu.submit({lists: lists})
    expect gpu.wait(ready)

    gpu.destroyDescriptor(first)
    gpu.destroyDescriptor(first)
    let reused = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(reused)
    Swag.require(reused.index == first.index and reused != first)
    let distinct = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(distinct)
    Swag.require(distinct.index != reused.index)

    let sampler = expect gpu.createSampler({})
    defer gpu.destroySampler(sampler)
    let samplerEntry = expect gpu.createSamplerDescriptor(sampler)
    defer gpu.destroyDescriptor(samplerEntry)
    Swag.require(samplerEntry.index == reused.index)
    var wrongTable = samplerEntry
    wrongTable.kind = .Buffer

    // The slot is now a new allocation. All three releases must leave it live.
    gpu.destroyDescriptor(first)
    gpu.destroyDescriptor(alien)
    gpu.destroyDescriptor(wrongTable)
    let later = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(later)
    Swag.require(later.index != reused.index and later.index != distinct.index)
}

#test
{
    let device = expect CpuDevice.open()
    defer CpuDevice.close(device)
    let foreign = expect CpuDevice.open()
    defer CpuDevice.close(foreign)
    checkDescriptorOwnership(device, foreign)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let foreign = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(foreign)
    checkDescriptorOwnership(device, foreign)
    Swag.require(device.stats().validationMessages == 0 and foreign.stats().validationMessages == 0)
}
