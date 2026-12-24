#global internal
#global namespace Vulkan

using Core

// Lends one native Vulkan device, and the pipelines built on it, to the tests of a process.
//
// Compiling pipelines takes most of the time of a test on a software driver, and the tests of a
// file draw with the same ones. [[Loader.sharing]] opens devices whose instance, logical device
// and pipelines outlive them: the next device of the process takes them back. Every other object
// belongs to the device that created it, which destroys it as usual.
struct SharedGpu
{
    instance:      VkInstance
    physical:      VkPhysicalDevice
    device:        VkDevice
    layers:        u32      // Layers the instance enables: a validated instance never stands for another.
    busy:          bool     // Whether an open device holds it. A second one gets its own.
    resolve:       maybe DeviceResolver
    createModule:  maybe PFN_vkCreateShaderModule
    buildGraphics: maybe PFN_vkCreateGraphicsPipelines
    buildCompute:  maybe PFN_vkCreateComputePipelines
    modules:       HashTable!{u64, u64}            // Hash of the words of each shader module.
    pipelines:     HashTable!{u64, VkPipeline}     // Under a hash of all that their creation reads.
}

private var g_Gpus:              Array!{*SharedGpu}
private var g_GpusLock:          Swag.Mutex
private var g_SharedLoader:      Loader
private var g_SharedLoaderReady: bool

impl Loader
{
    // Returns the loader that opens devices on the shared ones.
    func sharing()->*const Loader
    {
        Sync.scopedLock(ref g_GpusLock)
        if not g_SharedLoaderReady
        {
            g_SharedLoader.resolveInstance = ref resolveSharedInstance
            g_SharedLoader.globalTable     = expect GlobalTable.load(ref resolveSharedInstance)
            g_SharedLoaderReady            = true
        }

        return ref g_SharedLoader
    }
}

impl SharedGpu
{
    // Returns the shared device `device` is.
    func of(device: VkDevice)->*SharedGpu
    {
        Sync.scopedLock(ref g_GpusLock)
        for gpu in g_Gpus where gpu.device == device
        {
            return gpu
        }

        Swag.require(false, "the Vulkan device is not a shared one")
        unreachable
    }

    // Returns the pipeline stored under `key`, building it with `build` the first time.
    mtd pipeline(key: Array!{u8}, build: func||(*VkPipeline)->VkResult, result: *VkPipeline)->VkResult
    {
        let hash = Hash.xxHash64(key.toSlice())
        scope
        {
            Sync.scopedLock(ref g_GpusLock)
            if let known = .pipelines.tryFind(hash)
            {
                deref result = known.value
                return .VK_SUCCESS
            }
        }

        // Two threads may build the same pipeline: both stay valid until the process ends.
        let status = build(result)
        if status == .VK_SUCCESS
        {
            Sync.scopedLock(ref g_GpusLock)
            discard .pipelines.add(hash, deref result)
        }

        return status
    }

    // Adds the stage, its shader and its constants to `key`.
    mtd addStage(key: *Array!{u8}, stage: *const VkPipelineShaderStageCreateInfo)
    {
        Swag.require(not stage.pNext and not stage.pSpecializationInfo, "the shared device does not know this shader stage")
        Sync.scopedLock(ref g_GpusLock)
        let words = .modules.find(cast(u64, stage.module)).value
        appendValue(key, stage.stage)
        appendValue(key, words)
    }
}

// Adds the bytes of the `count` first `values` to `key`.
private func appendValues!{T}(key: *Array!{u8}, values: maybe [*] const T, count: u32)
{
    appendValue(key, count)
    for index in count
    {
        appendValue(key, (unwrap values)[index])
    }
}

#[Swag.CallingConvention(.C)]
private func resolveSharedInstance(instance: VkInstance, name: [*] const u8)->maybe *const void
{
    switch cast(string, cast(const cstring, name))
    {
    case "vkCreateInstance":    return cast(*const void, ref createInstance)
    case "vkDestroyInstance":   return cast(*const void, ref keepInstance)
    case "vkCreateDevice":      return cast(*const void, ref createDevice)
    case "vkGetDeviceProcAddr": return cast(*const void, ref resolveSharedDevice)
    default: return (expect Loader.process()).resolveInstance(instance, name)
    }
}

#[Swag.CallingConvention(.C)]
private func resolveSharedDevice(device: VkDevice, name: [*] const u8)->maybe *const void
{
    switch cast(string, cast(const cstring, name))
    {
    case "vkDestroyDevice":           return cast(*const void, ref releaseDevice)
    case "vkCreateShaderModule":      return cast(*const void, ref createShaderModule)
    case "vkCreateGraphicsPipelines": return cast(*const void, ref createGraphicsPipeline)
    case "vkCreateComputePipelines":  return cast(*const void, ref createComputePipeline)
    case "vkDestroyPipeline":         return cast(*const void, ref keepPipeline)
    default: return (unwrap SharedGpu.of(device).resolve)(device, name)
    }
}

#[Swag.CallingConvention(.C)]
private func createInstance(info: maybe *const VkInstanceCreateInfo, allocator: maybe *const VkAllocationCallbacks, result: maybe *VkInstance)->VkResult
{
    Sync.scopedLock(ref g_GpusLock)
    let layers = (unwrap info).enabledLayerCount
    for gpu in g_Gpus where not gpu.busy and gpu.layers == layers
    {
        gpu.busy = true
        deref unwrap result = gpu.instance
        return .VK_SUCCESS
    }

    let status = (expect Loader.process()).globalTable.vkCreateInstance(info, allocator, result)
    if status == .VK_SUCCESS
    {
        let gpu = Memory.new!{SharedGpu}()
        gpu.instance = deref unwrap result
        gpu.layers   = layers
        gpu.busy     = true
        g_Gpus.add(gpu)
    }

    return status
}

#[Swag.CallingConvention(.C)]
private func keepInstance(instance: VkInstance, _: maybe *const VkAllocationCallbacks)
{
    Sync.scopedLock(ref g_GpusLock)
    for gpu in g_Gpus where gpu.instance == instance and gpu.device == cast(VkDevice, 0)
    {
        gpu.busy = false
    }
}

// Every shared device enables the same features: Prism derives them from the adapter alone.
#[Swag.CallingConvention(.C)]
private func createDevice(physical: VkPhysicalDevice, info: maybe *const VkDeviceCreateInfo, allocator: maybe *const VkAllocationCallbacks, result: maybe *VkDevice)->VkResult
{
    Sync.scopedLock(ref g_GpusLock)
    for gpu in g_Gpus where gpu.busy and gpu.physical == physical
    {
        deref unwrap result = gpu.device
        return .VK_SUCCESS
    }

    // The instance `physical` belongs to is the last one without a device.
    var found: maybe *SharedGpu
    for gpu in g_Gpus where gpu.busy and gpu.device == cast(VkDevice, 0)
    {
        found = gpu
    }

    let gpu     = unwrap found
    let process = expect Loader.process()
    let create  = cast(PFN_vkCreateDevice, unwrap process.resolveInstance(gpu.instance, "vkCreateDevice".buffer))
    let status  = create(physical, info, allocator, result)
    if status != .VK_SUCCESS
    {
        return status
    }

    gpu.device   = deref unwrap result
    gpu.physical = physical
    let resolve = cast(DeviceResolver, unwrap process.resolveInstance(gpu.instance, "vkGetDeviceProcAddr".buffer))
    gpu.resolve       = resolve
    gpu.createModule  = cast(PFN_vkCreateShaderModule, unwrap resolve(gpu.device, "vkCreateShaderModule".buffer))
    gpu.buildGraphics = cast(PFN_vkCreateGraphicsPipelines, unwrap resolve(gpu.device, "vkCreateGraphicsPipelines".buffer))
    gpu.buildCompute  = cast(PFN_vkCreateComputePipelines, unwrap resolve(gpu.device, "vkCreateComputePipelines".buffer))
    return status
}

// Lends the device to the next one the process opens. The caller waited for its queues.
#[Swag.CallingConvention(.C)]
private func releaseDevice(device: VkDevice, _: maybe *const VkAllocationCallbacks)
{
    let gpu = SharedGpu.of(device)
    Sync.scopedLock(ref g_GpusLock)
    gpu.busy = false
}

#[Swag.CallingConvention(.C)]
private func keepPipeline(_: VkDevice, _: VkPipeline, _: maybe *const VkAllocationCallbacks) {}

#[Swag.CallingConvention(.C)]
private func createShaderModule(device: VkDevice, info: maybe *const VkShaderModuleCreateInfo, allocator: maybe *const VkAllocationCallbacks, result: maybe *VkShaderModule)->VkResult
{
    let gpu    = SharedGpu.of(device)
    let status = (unwrap gpu.createModule)(device, info, allocator, result)
    if status == .VK_SUCCESS
    {
        // The driver gives the handle of a destroyed module to a new one: the last words win.
        let desc  = unwrap info
        let words = Swag.makeSlice(cast([*] const u8, unwrap desc.pCode), desc.codeSize)
        let hash  = Hash.xxHash64(words)
        Sync.scopedLock(ref g_GpusLock)
        discard gpu.modules.add(cast(u64, deref unwrap result), hash)
    }

    return status
}

#[Swag.CallingConvention(.C)]
private func createGraphicsPipeline(device: VkDevice, cache: VkPipelineCache, count: u32, infos: maybe [*] const VkGraphicsPipelineCreateInfo, allocator: maybe *const VkAllocationCallbacks, results: maybe [*] VkPipeline)->VkResult
{
    Swag.require(count == 1, "the shared device builds one pipeline per call")
    let gpu  = SharedGpu.of(device)
    let info = ref (unwrap infos)[0]
    var key: Array!{u8}
    for index in info.stageCount
    {
        gpu.addStage(ref key, ref (unwrap info.pStages)[index])
    }

    let rendering = cast(*const VkPipelineRenderingCreateInfo, unwrap info.pNext)
    Swag.require(rendering.sType == .VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO and not rendering.pNext, "the shared device does not know this pipeline")
    appendValues(ref key, rendering.pColorAttachmentFormats, rendering.colorAttachmentCount)
    appendValue(ref key, rendering.depthAttachmentFormat)

    if let input = info.pVertexInputState
    {
        appendValues(ref key, input.pVertexBindingDescriptions, input.vertexBindingDescriptionCount)
        appendValues(ref key, input.pVertexAttributeDescriptions, input.vertexAttributeDescriptionCount)
    }

    if let assembly = info.pInputAssemblyState
    {
        appendValue(ref key, assembly.topology)
    }

    let raster = unwrap info.pRasterizationState
    appendValue(ref key, raster.polygonMode)
    appendValue(ref key, raster.cullMode)
    appendValue(ref key, raster.frontFace)
    appendValue(ref key, raster.depthBiasEnable)
    appendValue(ref key, raster.depthBiasConstantFactor)
    appendValue(ref key, raster.depthBiasSlopeFactor)

    let multisample = unwrap info.pMultisampleState
    appendValue(ref key, multisample.rasterizationSamples)
    appendValue(ref key, multisample.alphaToCoverageEnable)

    let depth = unwrap info.pDepthStencilState
    appendValue(ref key, depth.depthTestEnable)
    appendValue(ref key, depth.depthWriteEnable)
    appendValue(ref key, depth.depthCompareOp)

    let blend = unwrap info.pColorBlendState
    appendValues(ref key, blend.pAttachments, blend.attachmentCount)

    let dynamic = unwrap info.pDynamicState
    appendValues(ref key, dynamic.pDynamicStates, dynamic.dynamicStateCount)

    let build = func|gpu, device, cache, infos, allocator|(result: *VkPipeline)->VkResult
    {
        return (unwrap gpu.buildGraphics)(device, cache, 1, infos, allocator, cast([*] VkPipeline, result))
    }

    return gpu.pipeline(key, build, ref (unwrap results)[0])
}

#[Swag.CallingConvention(.C)]
private func createComputePipeline(device: VkDevice, cache: VkPipelineCache, count: u32, infos: maybe [*] const VkComputePipelineCreateInfo, allocator: maybe *const VkAllocationCallbacks, results: maybe [*] VkPipeline)->VkResult
{
    Swag.require(count == 1, "the shared device builds one pipeline per call")
    let gpu = SharedGpu.of(device)
    var key: Array!{u8}
    gpu.addStage(ref key, ref (unwrap infos)[0].stage)
    let build = func|gpu, device, cache, infos, allocator|(result: *VkPipeline)->VkResult
    {
        return (unwrap gpu.buildCompute)(device, cache, 1, infos, allocator, cast([*] VkPipeline, result))
    }

    return gpu.pipeline(key, build, ref (unwrap results)[0])
}
