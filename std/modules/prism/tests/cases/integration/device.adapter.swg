#global private

using Core

func sameExtensionFeatures(first, second: Gpu.VulkanExtensionFeatures)->bool
{
    return first.depthClipControl == second.depthClipControl and
           first.taskShader == second.taskShader and
           first.meshShader == second.meshShader and
           first.accelerationStructure == second.accelerationStructure and
           first.descriptorBindingAccelerationStructureUpdateAfterBind == second.descriptorBindingAccelerationStructureUpdateAfterBind and
           first.rayQuery == second.rayQuery and
           first.swapchainMaintenance1 == second.swapchainMaintenance1
}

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
    var borrowedProfile: Prism.ViewDeviceProfile
    scope
    {
        let device = expect Prism.openDevice({adapterId: selected})
        defer Prism.closeDevice(device)
        let vulkan = expect cast(*Gpu.VulkanDevice, device)
        Swag.require(vulkan.adapterId() == selected)
        let borrowed = expect Prism.View.openBorrowed(vulkan)
        defer Prism.View.close(borrowed)
        borrowedProfile = borrowed.deviceProfile()
        Swag.require(borrowedProfile.opened and borrowedProfile.adapterId == selected)
        Swag.require(borrowedProfile.queueFamilies == [vulkan.queueFamily(.Graphics), vulkan.queueFamily(.Compute),
                                                       vulkan.queueFamily(.Transfer)])
        let names = vulkan.enabledDeviceExtensions()
        Swag.require(names.count == borrowedProfile.enabledExtensions.count and names.count > 0)
        for name, index in names
        {
            Swag.require(borrowedProfile.enabledExtensions[index] == name)
        }

        let features = vulkan.enabledExtensionFeatures()
        Swag.require(features.depthClipControl and sameExtensionFeatures(borrowedProfile.extensionFeatures, features))
        var camera:  Prism.OrbitCamera
        var catalog: Commands.Catalog
        let provider = Prism.ViewCommands{view: borrowed, camera: ref camera,
                                          cameraChanged: func()->Prism.CameraChange => Prism.CameraChange{}}
        expect provider.register(ref catalog, "borrowed", "Borrowed view")
        var read = false
        expect catalog.run("borrowed", Prism.ViewCommands.DeviceProfile.name, [], func|ref read, features, selected|(value) fail
        {
            if value is Prism.ViewDeviceProfile as profile
            {
                read = profile.opened and
                       profile.adapterId == selected and
                       sameExtensionFeatures(profile.extensionFeatures, features)
            }
        })
        Swag.require(read)
    }

    scope
    {
        let owned = expect Prism.View.open(adapterId: selected)
        defer Prism.View.close(owned)
        let profile = owned.deviceProfile()
        Swag.require(profile.opened and profile.adapterId == selected)
        Swag.require(profile.queueFamilies == borrowedProfile.queueFamilies)
        Swag.require(profile.features.pipelineStatistics == borrowedProfile.features.pipelineStatistics)
        Swag.require(profile.features.timestamps == borrowedProfile.features.timestamps)
        Swag.require(sameExtensionFeatures(profile.extensionFeatures, borrowedProfile.extensionFeatures))
        Swag.require(profile.enabledExtensions.count == borrowedProfile.enabledExtensions.count)
        for ref name, index in profile.enabledExtensions
        {
            Swag.require(name == borrowedProfile.enabledExtensions[index].toString())
        }
    }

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
    let status = view.status()
    Swag.require(status.startupFailed and
                 status.startupFailure.known and
                 status.startupFailure.reason == .NoAdapterId)
    Swag.require(status.failure == message and
                 not status.startupFailure.availableVersion and
                 status.startupFailure.requirement.isEmpty())
    let unavailable = view.deviceProfile()
    Swag.require(not unavailable.opened and unavailable.adapterId.isNull() and unavailable.enabledExtensions.isEmpty())
    Swag.require(sameExtensionFeatures(unavailable.extensionFeatures, {}))
    Swag.require(status.requestedFrame and
                 status.completedFrame == status.requestedFrame and
                 not status.pendingFrame)

    let later   = view.request({}, 1, 1, {})
    let retired = view.status()
    Swag.require(retired.requestedFrame == later and retired.completedFrame == later and not retired.pendingFrame)
    Swag.require(retired.failure == message and
                 retired.startupFailure.reason == .NoAdapterId and
                 not retired.deviceLost)
    Swag.require(not retired.completedTiming.requestedAt and not retired.completedTiming.publishedAt)
    if Env.variable("SWAG_PRISM_VALIDATION") == "1"
    {
        Swag.require(view.startupValidationReport().layerVersion != 0)
    }
}

// Device creation and both owned startup paths use the backend's automatic selection.
#[Swag.TestTag("integration.renderer.vulkan.startup")]
#test
{
    const Preferences = Gpu.VulkanCoreRequirements.BufferInt64Atomics | .SharedInt64Atomics | .IndirectCount
    var expected: Guid128
    scope
    {
        let direct = expect Gpu.VulkanDevice.open({compileShaders: false, preferredCoreFeatures: Preferences})
        defer Gpu.VulkanDevice.close(direct)
        expected = direct.adapterId()
    }

    scope
    {
        let device = expect Prism.openDevice({preferredCoreFeatures: Preferences})
        defer Prism.closeDevice(device)
        let vulkan = expect cast(*Gpu.VulkanDevice, device)
        Swag.require(vulkan.adapterId() == expected)
    }

    scope
    {
        let view = expect Prism.View.open(preferredCoreFeatures: Preferences)
        defer Prism.View.close(view)
        let profile = view.deviceProfile()
        Swag.require(profile.opened and profile.adapterId == expected)
    }

    let view = expect Prism.View.start(preferredCoreFeatures: Preferences)
    defer Prism.View.close(view)
    view.ready.wait()
    Swag.require(view.frameFailure().isEmpty())
    let profile = view.deviceProfile()
    Swag.require(profile.opened and profile.adapterId == expected)
    if Env.variable("SWAG_PRISM_VALIDATION") == "1"
    {
        Swag.require(view.startupValidationReport().layerVersion != 0)
    }
}

// Run with validation enabled and VK_DRIVER_FILES pointing to a nonexistent manifest.
#[Swag.TestTag("integration.renderer.vulkan.startup.no_driver")]
#test
{
    var report: Gpu.VulkanValidationReport
    scope
    {
        let view = expect Prism.View.start()
        defer Prism.View.close(view)
        let requested = view.request({}, 1, 1, {})
        view.ready.wait()
        let status = view.status()
        Swag.require(status.startupFailed and status.startupFailure.known and status.startupFailure.reason == .NoDriver)
        Swag.require(status.completedFrame == requested)
        report = view.startupValidationReport()
        Swag.require(report.layerVersion != 0 and report.received != 0 and not report.messages.isEmpty())

        let later = view.request({}, 1, 1, {})
        Swag.require(view.status().completedFrame == later)
        let retained = view.startupValidationReport()
        Swag.require(retained.received == report.received and retained.messages[0].text == report.messages[0].text)
    }

    let diagnostic = ref report.messages[0]
    Swag.require(not diagnostic.text.isEmpty() and diagnostic.observedAt and diagnostic.thread != Env.Process.currentThreadId())
}
