#global private
#global namespace Vulkan
#global #[Swag.StrictSafety]

using Core

#test
{
    let graphics = VkQueueFlagBits.VK_QUEUE_GRAPHICS_BIT | .VK_QUEUE_COMPUTE_BIT
    let families: [5] VkQueueFamilyProperties = [
        {queueFlags: graphics},
        {queueFlags: .VK_QUEUE_COMPUTE_BIT, queueCount: 1},
        {queueFlags: .VK_QUEUE_TRANSFER_BIT, queueCount: 1},
        {queueFlags: graphics, queueCount: 1},
        {queueFlags: graphics, queueCount: 1}]
    let headless = Gpu.selectVulkanQueueFamilies(families, func(_) => true)
    Swag.require(headless.graphics == 3 and headless.compute == 1 and headless.transfer == 2)
    let presentation = Gpu.selectVulkanQueueFamilies(families, func(family) => family != 3)
    Swag.require(presentation.graphics == 4 and presentation.compute == 1 and presentation.transfer == 2)
}

func readAdvertisedFeature(device: *Gpu.VulkanDevice, advertised: *const HashTable!{string, u32}, name: string, feature: *void)
{
    if advertised.contains(name)
    {
        var probe = VkPhysicalDeviceFeatures2{pNext: feature}
        device.vki.vkGetPhysicalDeviceFeatures2(device.physical, ref probe)
    }
}

// A discovered adapter can be selected by identity, independent of the process's name filter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let adapters = expect Gpu.VulkanDevice.adapters()
    var selected: maybe *const Gpu.VulkanAdapter
    let missing  = expect Guid128.parse("ffffffff-ffff-ffff-ffff-ffffffffffff")
    for ref adapter in adapters
    {
        Swag.require(adapter.name.count != 0 and adapter.id != missing)
        Swag.require(not adapter.presentationChecked and adapter.presentationRequirement.isEmpty())
        if adapter.headlessRequirement.isEmpty() and not adapter.id.isNull()
        {
            Swag.require(adapter.apiVersion >= VK_API_VERSION_1_3)
            if not selected
            {
                selected = adapter
            }
        }
    }

    let adapter = unwrap selected
    let preferences = Gpu.VulkanCoreRequirements.BufferInt64Atomics | .SharedInt64Atomics | .IndirectCount
    let device      = expect Gpu.VulkanDevice.open({adapterId: adapter.id, compileShaders: false, preferredCoreFeatures: preferences})
    defer Gpu.VulkanDevice.close(device)
    Swag.require(device.adapterId() == adapter.id)
    var native: VkPhysicalDeviceIDProperties
    var properties = VkPhysicalDeviceProperties2{pNext: ref native}
    device.vki.vkGetPhysicalDeviceProperties2(device.physical, ref properties)
    Swag.require(Guid128.fromBytes(native.deviceUUID) == adapter.id)
    Swag.require(properties.properties.deviceType == adapter.kind)
    Swag.require(adapter.limits.maxImageDimension2D == properties.properties.limits.maxImageDimension2D)
    Swag.require(adapter.limits.maxComputeWorkGroupCount == properties.properties.limits.maxComputeWorkGroupCount)
    var physical13: VkPhysicalDeviceVulkan13Features
    var physical12 = VkPhysicalDeviceVulkan12Features{pNext: ref physical13}
    var physicalFeatures = VkPhysicalDeviceFeatures2{pNext: ref physical12}
    device.vki.vkGetPhysicalDeviceFeatures2(device.physical, ref physicalFeatures)
    #[Swag.Trusted("Both are a VkPhysicalDeviceFeatures, which has this size")]
    {
        Swag.require(Memory.compare(ref adapter.coreFeatures, ref physicalFeatures.features, #sizeof(VkPhysicalDeviceFeatures)) == 0)
    }
    Swag.require(not adapter.vulkan12Features.pNext and not adapter.vulkan13Features.pNext)
    Swag.require(adapter.vulkan12Features.timelineSemaphore == physical12.timelineSemaphore)
    Swag.require(adapter.vulkan12Features.drawIndirectCount == physical12.drawIndirectCount)
    Swag.require(adapter.vulkan12Features.bufferDeviceAddress == physical12.bufferDeviceAddress)
    Swag.require(adapter.vulkan13Features.dynamicRendering == physical13.dynamicRendering)
    Swag.require(adapter.vulkan13Features.synchronization2 == physical13.synchronization2)
    Swag.require(adapter.vulkan13Features.maintenance4 == physical13.maintenance4)

    var familyCount: u32
    device.vki.vkGetPhysicalDeviceQueueFamilyProperties(device.physical, ref familyCount, null)
    Swag.require(familyCount == adapter.queueFamilies.count and familyCount != 0)
    var families: Array!{VkQueueFamilyProperties}
    families.resize(familyCount)
    device.vki.vkGetPhysicalDeviceQueueFamilyProperties(device.physical, ref familyCount, families.buffer)
    for ref family, index in families
    {
        let discovered = ref adapter.queueFamilies[index]
        Swag.require(discovered.queueFlags == family.queueFlags)
        Swag.require(discovered.queueCount == family.queueCount)
        Swag.require(discovered.timestampValidBits == family.timestampValidBits)
    }

    let nativeExtensions = expect Gpu.Vulkan.enumerate!{VkExtensionProperties}(
        func|query = device.vki.vkEnumerateDeviceExtensionProperties, physical = device.physical|
            (count: *u32, items: maybe [*] VkExtensionProperties)->VkResult => query(physical, null, count, items))
    Swag.require(adapter.deviceExtensions.count == nativeExtensions.count)
    var advertised: HashTable!{string, u32}
    for ref extension in nativeExtensions
    {
        discard advertised.add(Gpu.Vulkan.toString(extension.extensionName), extension.specVersion)
    }

    for ref extension in adapter.deviceExtensions
    {
        let version = unwrap advertised.tryFind(Gpu.Vulkan.toString(extension.extensionName))
        Swag.require(version.value == extension.specVersion)
    }

    var enabledNames: HashSet!{string}
    for name in device.enabledDeviceExtensions()
    {
        Swag.require(advertised.contains(name) and not enabledNames.contains(name))
        discard enabledNames.add(name)
    }

    Swag.require(enabledNames.contains(VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME))
    Swag.require(enabledNames.contains(VK_EXT_MEMORY_BUDGET_EXTENSION_NAME) == device.memoryBudgets)
    Swag.require(not enabledNames.contains(VK_KHR_SWAPCHAIN_EXTENSION_NAME))

    var clip:  VkPhysicalDeviceDepthClipControlFeaturesEXT
    var mesh:  VkPhysicalDeviceMeshShaderFeaturesEXT
    var accel: VkPhysicalDeviceAccelerationStructureFeaturesKHR
    var query: VkPhysicalDeviceRayQueryFeaturesKHR
    var swap:  VkPhysicalDeviceSwapchainMaintenance1FeaturesEXT
    readAdvertisedFeature(device, ref advertised, VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME, ref clip)
    readAdvertisedFeature(device, ref advertised, VK_EXT_MESH_SHADER_EXTENSION_NAME, ref mesh)
    readAdvertisedFeature(device, ref advertised, VK_KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME, ref accel)
    readAdvertisedFeature(device, ref advertised, VK_KHR_RAY_QUERY_EXTENSION_NAME, ref query)
    readAdvertisedFeature(device, ref advertised, VK_EXT_SWAPCHAIN_MAINTENANCE_1_EXTENSION_NAME, ref swap)
    let available = adapter.extensionFeatures
    Swag.require(available.depthClipControl == (clip.depthClipControl != 0))
    Swag.require(available.taskShader == (mesh.taskShader != 0) and available.meshShader == (mesh.meshShader != 0))
    Swag.require(available.accelerationStructure == (accel.accelerationStructure != 0))
    Swag.require(available.descriptorBindingAccelerationStructureUpdateAfterBind == (accel.descriptorBindingAccelerationStructureUpdateAfterBind != 0))
    Swag.require(available.rayQuery == (query.rayQuery != 0) and available.swapchainMaintenance1 == (swap.swapchainMaintenance1 != 0))

    let active  = device.enabledExtensionFeatures()
    let enabled = device.features()
    Swag.require(active.depthClipControl and available.depthClipControl and not active.swapchainMaintenance1)
    Swag.require(active.meshShader == enabled.meshShaders and active.taskShader == active.meshShader)
    Swag.require(not active.meshShader or (available.meshShader and available.taskShader))
    Swag.require(active.rayQuery == enabled.rayQuery and
                 active.accelerationStructure == active.rayQuery and
                 active.descriptorBindingAccelerationStructureUpdateAfterBind == active.rayQuery)
    Swag.require(not active.rayQuery or (available.rayQuery and available.accelerationStructure and
                                        available.descriptorBindingAccelerationStructureUpdateAfterBind))

    let noRay = expect Gpu.VulkanDevice.open({adapterId: adapter.id, compileShaders: false, rayQueries: false})
    let disabled = noRay.enabledExtensionFeatures()
    Gpu.VulkanDevice.close(noRay)
    Swag.require(disabled.depthClipControl and not disabled.rayQuery and not disabled.accelerationStructure and
                 not disabled.descriptorBindingAccelerationStructureUpdateAfterBind)

    let graphics = device.queueFamily(.Graphics)
    let compute  = device.queueFamily(.Compute)
    let transfer = device.queueFamily(.Transfer)
    Swag.require(enabled.shaderInt64 == (adapter.coreFeatures.shaderInt64 != 0))
    Swag.require(enabled.indirectFirstInstance == (adapter.coreFeatures.drawIndirectFirstInstance != 0))
    Swag.require(enabled.indirectCount == (adapter.vulkan12Features.drawIndirectCount != 0 and
                                          adapter.coreFeatures.multiDrawIndirect != 0 and enabled.indirectFirstInstance))
    Swag.require(enabled.maxSamplerAnisotropy == (adapter.coreFeatures.samplerAnisotropy ? adapter.limits.maxSamplerAnisotropy : 1))
    Swag.require(enabled.asyncCompute == (graphics != compute))
    Swag.require(enabled.transferQueue == (graphics != transfer))
    let requirements: [3] VkQueueFlagBits = [
        .VK_QUEUE_GRAPHICS_BIT | .VK_QUEUE_COMPUTE_BIT, .VK_QUEUE_COMPUTE_BIT, .VK_QUEUE_TRANSFER_BIT]
    for kind in [Gpu.QueueKind.Graphics, .Compute, .Transfer]
    {
        let family = device.queueFamily(kind)
        let index  = cast(u32, kind)
        Swag.require(family < adapter.queueFamilies.count)
        let props = ref adapter.queueFamilies[family]
        Swag.require(props.queueCount != 0)

        // Vulkan allows transfers implicitly in the graphics and compute families.
        if kind != .Transfer or family != graphics
        {
            Swag.require((props.queueFlags & requirements[index]) == requirements[index])
        }

        var nativeQueue: VkQueue
        device.vkd.vkGetDeviceQueue(device.device, family, 0, ref nativeQueue)
        Swag.require(nativeQueue == device.queues[device.kindQueue[index]].queue)
    }

    let profiles: [3] Gpu.VulkanQueueRequirements = [
        .DedicatedCompute, .DedicatedTransfer, .DedicatedCompute | .DedicatedTransfer]
    for required in profiles
    {
        let missingCompute  = (required & .DedicatedCompute) and not enabled.asyncCompute
        let missingTransfer = (required & .DedicatedTransfer) and not enabled.transferQueue
        let expected        = missingCompute ? "a dedicated compute queue family" :
                              (missingTransfer ? "a dedicated transfer queue family" : "")
        checkAdapterProfile(adapter.id, expected, queues: required)
    }
    checkAdapterProfile(adapter.id, enabled.shaderInt64 ? "" : "shaderInt64", core: .ShaderInt64)
    checkAdapterProfile(adapter.id, enabled.bufferInt64Atomics ? "" : "shaderBufferInt64Atomics", core: .BufferInt64Atomics)
    checkAdapterProfile(adapter.id, enabled.sharedInt64Atomics ? "" : "shaderSharedInt64Atomics", core: .SharedInt64Atomics)
    checkAdapterProfile(adapter.id, enabled.indirectCount ? "" : "multi-draw indirect count", core: .IndirectCount)

    var reason: Gpu.VulkanStartupFailure
    catch
    {
        let unexpected = try Gpu.VulkanDevice.open({adapterId: missing, compileShaders: false})
        Gpu.VulkanDevice.close(unexpected)
    } as error
    {
        if error is Gpu.VulkanStartupError as startup
        {
            reason = startup.reason
        }
    }

    Swag.require(reason == .NoAdapterId)
}

// The same adapter options expose the hardware prerequisite before opening a device.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var options = Gpu.VulkanDeviceOptions{requireHardwareCompute: true, requiredQueues: .DedicatedCompute, compileShaders: false}
    let defaults = expect Gpu.VulkanDevice.adapters(requiredQueues: options.requiredQueues)
    let strict   = expect Gpu.VulkanDevice.adapters(options)
    Swag.require(strict.count == defaults.count and strict.count != 0)
    for ref candidate, index in strict
    {
        let prior = ref defaults[index]
        Swag.require(candidate.id == prior.id and candidate.name == prior.name and candidate.kind == prior.kind)
        let hardware = candidate.kind == .VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU or
                       candidate.kind == .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU
        let requirement = hardware ? prior.headlessRequirement.toString() : "an integrated or discrete GPU"
        Swag.require(candidate.headlessRequirement == requirement)
        if candidate.id.isNull() or (hardware and requirement.count)
        {
            continue
        }

        options.adapterId = candidate.id
        catch
        {
            let device = try Gpu.VulkanDevice.open(options)
            defer Gpu.VulkanDevice.close(device)
            Swag.require(hardware and device.hasHardwareCompute() and device.adapterId() == candidate.id)
        } as error
        {
            Swag.require(not hardware)
            if error is Gpu.VulkanStartupError as startup
            {
                Swag.require(startup.reason == .NoHardwareDevice)
            }
            else
            {
                Swag.require(false)
            }
        }
    }
}

// The automatic choice ranks the compatible adapters that match the existing name filter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let coreKinds   = [Gpu.VulkanCoreRequirements.BufferInt64Atomics, .SharedInt64Atomics, .IndirectCount]
    let preferences = coreKinds[0] | coreKinds[1] | coreKinds[2]
    let adapters    = expect Gpu.VulkanDevice.adapters()
    let named       = Env.variable("SWAG_VULKAN_ADAPTER")
    var chosen:      maybe *const Gpu.VulkanAdapter
    var bestMatches: u32
    for ref candidate in adapters where candidate.headlessRequirement.isEmpty() and
                                        (named.isEmpty() or Utf8.contains(candidate.name.toString(), named.toString()))
    {
        var count: u32
        for capability in coreKinds
        {
            let missing = Gpu.missingVulkanCoreRequirement(capability, ref candidate.coreFeatures, ref candidate.vulkan12Features)
            if not missing.count
            {
                count += 1
            }
        }

        let discrete = candidate.kind == .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU
        if not chosen or
           count > bestMatches or
           (count == bestMatches and
            discrete and
            chosen.kind != .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)
        {
            chosen      = candidate
            bestMatches = count
        }
    }

    let device = expect Gpu.VulkanDevice.open({compileShaders: false, preferredCoreFeatures: preferences})
    defer Gpu.VulkanDevice.close(device)
    Swag.require(device.adapterId() == (unwrap chosen).id)
}

func checkAdapterProfile(id: Guid128, expected: string, queues: Gpu.VulkanQueueRequirements = .None,
                         core: Gpu.VulkanCoreRequirements = .None)
{
    let profiled = expect Gpu.VulkanDevice.adapters(queues, core)
    var listed   = false
    for ref candidate in profiled where candidate.id == id
    {
        Swag.require(candidate.headlessRequirement == expected)
        listed = true
    }

    Swag.require(listed)
    var opened = false
    catch
    {
        let strict = try Gpu.VulkanDevice.open({adapterId: id, compileShaders: false, requiredQueues: queues,
                                                requiredCoreFeatures: core})
        defer Gpu.VulkanDevice.close(strict)
        let enabled = strict.features()
        Swag.require(not (queues & .DedicatedCompute) or enabled.asyncCompute)
        Swag.require(not (queues & .DedicatedTransfer) or enabled.transferQueue)
        Swag.require(not (core & .ShaderInt64) or enabled.shaderInt64)
        Swag.require(not (core & .BufferInt64Atomics) or enabled.bufferInt64Atomics)
        Swag.require(not (core & .SharedInt64Atomics) or enabled.sharedInt64Atomics)
        Swag.require(not (core & .IndirectCount) or enabled.indirectCount)
        opened = true
    } as error
    {
        if error is Gpu.VulkanStartupError as startup
        {
            Swag.require(expected.count != 0)
            Swag.require(startup.reason == .RequiredFeature and startup.requirement == expected)
        }
        else
        {
            Swag.require(false)
        }
    }

    Swag.require(opened == (expected.count == 0))
}
