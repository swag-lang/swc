#global private
#global #[Swag.StrictSafety]

using Core, Gpu.Vulkan

func checkTicketOwnership(gpu, foreign: IDevice)
{
    var list: CommandList
    let lists: [1] *const CommandList = [ref list]
    let local = expect gpu.submit({queue: .Compute, lists: lists})
    let alien = expect foreign.submit({queue: .Compute, lists: lists})
    expect gpu.wait(local)
    expect foreign.wait(alien)
    Swag.require(local.value == alien.value and gpu.isComplete(local))
    Swag.require(not gpu.isComplete(alien))
    requireError(try gpu.wait(alien), Errors.BadParameterError)

    var future = local
    future.value += 10
    Swag.require(not gpu.isComplete(future))
    requireError(try gpu.wait(future), Errors.BadParameterError)

    // Same-queue submission order cannot implicitly satisfy a foreign ticket.
    requireError(try gpu.submit({queue: .Compute, lists: lists, waits: [alien]}), Errors.BadParameterError)
    let after = expect gpu.submit({queue: .Compute, lists: lists, waits: [{}, local]})
    Swag.require(after.value == local.value + 1)
    expect gpu.wait(after)
    expect gpu.wait({})
    Swag.require(gpu.isComplete({}))
}

#test
{
    var stale: SubmitTicket
    scope
    {
        let device = expect CpuDevice.open()
        defer CpuDevice.close(device)
        let gpu: IDevice = device
        var list: CommandList
        stale = expect gpu.submit({lists: [ref list]})
        expect gpu.wait(stale)
    }

    let device = expect CpuDevice.open()
    defer CpuDevice.close(device)
    let foreign = expect CpuDevice.open()
    defer CpuDevice.close(foreign)
    checkTicketOwnership(device, foreign)
    let gpu: IDevice = device
    Swag.require(not gpu.isComplete(stale))
    requireError(try gpu.wait(stale), Errors.BadParameterError)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var stale: SubmitTicket
    scope
    {
        let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
        defer VulkanDevice.close(device)
        let gpu: IDevice = device
        var list: CommandList
        stale = expect gpu.submit({lists: [ref list]})
        expect gpu.wait(stale)
    }

    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let foreign = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(foreign)
    checkTicketOwnership(device, foreign)
    let gpu: IDevice = device
    Swag.require(not gpu.isComplete(stale))
    requireError(try device.pollTicket(stale), Errors.BadParameterError)
    requireError(try gpu.wait(stale), Errors.BadParameterError)
    Swag.require(device.stats().validationMessages == 0 and foreign.stats().validationMessages == 0)
}
