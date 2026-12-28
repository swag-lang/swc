#global private

using Core

// A device opened without ray queries reports none and still runs work under validation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, rayQueries: false, shaderFallbacks: false})
    defer
    {
        let messages = device.stats().validationMessages
        VulkanDevice.close(device)
        Swag.require(messages == 0, "the Vulkan validation layer reported messages")
    }

    let gpu: IDevice = device
    Swag.require(not gpu.features().rayQuery)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    var list: CommandList
    list.beginPass(target, {})
    list.endPass()
    expect gpu.wait(expect gpu.submit({lists: [ref list]}))
}
