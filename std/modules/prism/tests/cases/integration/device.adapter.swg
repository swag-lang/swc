#global private

using Core

// The generic device opener and both owned view startup paths keep the host's adapter choice.
#[Swag.TestTag("integration.renderer.vulkan.startup")]
#test
{
    let adapters = expect Gpu.VulkanDevice.adapters()
    var selected: Guid128
    let missing  = expect Guid128.parse("ffffffff-ffff-ffff-ffff-ffffffffffff")
    for ref adapter in adapters
    {
        Swag.require(adapter.id != missing)
        if selected.isNull() and adapter.headlessRequirement.isEmpty()
        {
            selected = adapter.id
        }
    }

    Swag.require(not selected.isNull())
    scope
    {
        let device = expect Prism.openDevice({adapterId: selected})
        defer Prism.closeDevice(device)
        let vulkan = expect cast(*Gpu.VulkanDevice, device)
        Swag.require(vulkan.adapterId() == selected)
    }

    Prism.View.close(expect Prism.View.open(adapterId: selected))

    var message: String
    catch
    {
        let unexpected = try Prism.View.open(adapterId: missing)
        Prism.View.close(unexpected)
    } as error
    {
        message = Errors.message(error)
    }

    Swag.require(Utf8.contains(message, "Vulkan found no adapter with UUID"))

    let view = expect Prism.View.start(adapterId: missing)
    defer Prism.View.close(view)
    message.clear()
    catch
    {
        discard try view.render({}, 1, 1, {})
    } as error
    {
        message = Errors.message(error)
    }

    Swag.require(Utf8.contains(message, "Vulkan found no adapter with UUID"))
    Swag.require(view.frameFailure() == message)
}
