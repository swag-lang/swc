#global public

using Core, Vulkan

// Vertex buffer slots a command list may bind.
internal const MaxVertexSlots = 8_u32

// Largest push constant block, the minimum every Vulkan device offers.
internal const MaxPushConstantBytes = 128_u32

// The optional 64-bit integer capabilities are enabled individually on the logical device.
internal func readVulkanShaderIntegerFeatures(caps: *DeviceFeatures, core: *const VkPhysicalDeviceFeatures, features12: *const VkPhysicalDeviceVulkan12Features)
{
    caps.shaderInt64          = core.shaderInt64 != 0
    caps.bufferInt64Atomics   = caps.shaderInt64 and features12.shaderBufferInt64Atomics != 0
    caps.sharedInt64Atomics   = caps.shaderInt64 and features12.shaderSharedInt64Atomics != 0
    caps.fragmentInt64Atomics = caps.bufferInt64Atomics and core.fragmentStoresAndAtomics != 0
}

private func supportsVulkanIndirectCount(core: *const VkPhysicalDeviceFeatures, features12: *const VkPhysicalDeviceVulkan12Features)->bool
    => features12.drawIndirectCount != 0 and core.multiDrawIndirect != 0 and core.drawIndirectFirstInstance != 0

// Largest bindless table, whatever the driver allows: the descriptor pool holds every entry.
internal const MaxTableEntries = 16384_u32

// Commands a submission of several lists holds at least before its lists translate as parallel
// jobs: below, starting the jobs costs more than they save.
internal const ParallelEncodeCommands = 1024_u64

// Name of the Khronos validation layer.
private const ValidationLayerName = "VK_LAYER_KHRONOS_validation"

// Separate queue families that a Vulkan host requires when selecting an adapter.
#[Swag.EnumFlags]
enum VulkanQueueRequirements
{
    None = 0              // Allow submission kinds to share the graphics queue.
    DedicatedCompute      // Require a compute-capable family without graphics.
    DedicatedTransfer     // Require a transfer-capable family without graphics or compute.
}

// Vulkan core capabilities a host can require or prefer when selecting an adapter.
#[Swag.EnumFlags]
enum VulkanCoreRequirements
{
    None = 0              // Use the ordinary device requirements.
    ShaderInt64           // 64-bit integer computations in shaders.
    BufferInt64Atomics    // 64-bit atomic operations on shader buffer data.
    SharedInt64Atomics    // 64-bit atomic operations on workgroup shared data.
    IndirectCount         // Multi-draw indirect calls whose count comes from a buffer, including nonzero first instances.
}

// Checks complete adapter capabilities, including their enabling prerequisites.
internal func supportedVulkanCoreFeatures(core: *const VkPhysicalDeviceFeatures,
                                          features12: *const VkPhysicalDeviceVulkan12Features)->VulkanCoreRequirements
{
    var caps: DeviceFeatures
    readVulkanShaderIntegerFeatures(ref caps, core, features12)
    return (caps.shaderInt64 ? VulkanCoreRequirements.ShaderInt64 : .None) |
           (caps.bufferInt64Atomics ? VulkanCoreRequirements.BufferInt64Atomics : .None) |
           (caps.sharedInt64Atomics ? VulkanCoreRequirements.SharedInt64Atomics : .None) |
           (supportsVulkanIndirectCount(core, features12) ? VulkanCoreRequirements.IndirectCount : .None)
}

// Ranks compatible adapters by matching preferences, with discrete devices winning ties.
internal func vulkanAdapterRank(kind: VkPhysicalDeviceType, matchedPreferences: VulkanCoreRequirements)->s32
    => 2 * cast(s32, Swag.countOnes(cast(u32, matchedPreferences))) + (kind == .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 1 : 0)

// Returns the first unmet capability from the host's additional requirements.
internal func missingVulkanCoreRequirement(requirements: VulkanCoreRequirements, core: *const VkPhysicalDeviceFeatures,
                                           features12: *const VkPhysicalDeviceVulkan12Features)->string
{
    if not requirements
    {
        return ""
    }

    let supported = supportedVulkanCoreFeatures(core, features12)
    let choices: [?] struct {feature: VulkanCoreRequirements, name: string} = [
        {.ShaderInt64,        "shaderInt64"},
        {.BufferInt64Atomics, "shaderBufferInt64Atomics"},
        {.SharedInt64Atomics, "shaderSharedInt64Atomics"},
        {.IndirectCount,      "multi-draw indirect count"}]
    for choice in choices where (requirements & choice.feature) and not (supported & choice.feature)
    {
        return choice.name
    }

    return ""
}

// Options of [[Gpu.VulkanDevice.open]].
struct VulkanDeviceOptions
{
    public
    {
        validation: bool     // Whether to run under the Khronos validation layer, which must be installed.
        // Directory of the pipeline cache and its `shaders` subdirectory of cooked shaders.
        //
        // Empty selects `%LOCALAPPDATA%/Swag/Prism` on Windows, or `swag-prism` under the
        // temporary directory when local application data is unavailable.
        cacheDirectory:  string = ""
        bakedShaders:    string = ""       // Shaders baked with the program, a read-only cook tier; empty for the `SWAG_PRISM_SHADERS` variable, else `prism-shaders` beside the executable.
        sharedShaders:   string = ""       // Shared tier of cooked shaders, read and written, such as a directory on a network volume; empty for none.
        compileShaders:  bool   = true     // Whether shaders that no tier holds are compiled; off, only the tiers answer.
        rayQueries:      bool   = true     // Whether to enable acceleration structures and ray queries where the device has them; off, the device opens faster.
        shaderFallbacks: bool   = true     // Whether a pipeline whose shaders no tier holds draws with its fallback while they cook; off, they compile at once, as a frame read back must be exact.

        // Maximum bytes of Vulkan device memory this device may allocate. Zero allows any size.
        //
        // Counts whole allocator blocks, upload staging and allocations held by queued work.
        // Driver-private memory and memory allocated by other devices are outside this limit.
        memoryBudget: u64

        // Bytes of `memoryBudget` reserved for allocations outside streaming uploads.
        renderMemoryReserve: u64

        // Selects an integrated or discrete GPU. Startup fails when no such adapter is suitable.
        requireHardwareCompute: bool

        // Selects the exact identity returned by [[Gpu.VulkanDevice.adapters]].
        //
        // A zero identity uses the default selection, including `SWAG_VULKAN_ADAPTER` when set.
        adapterId: Guid128

        // Limits adapter selection to devices with the requested independent queue families.
        requiredQueues: VulkanQueueRequirements

        // Limits adapter selection to devices that support these additional core capabilities.
        requiredCoreFeatures: VulkanCoreRequirements

        // Ranks compatible adapters by how many of these capabilities they support.
        //
        // At equal scores, a discrete device takes priority. Within the same priority, the
        // first adapter in driver order wins. An exact [[Gpu.VulkanDeviceOptions.adapterId]]
        // selects that adapter regardless of preferences.
        preferredCoreFeatures: VulkanCoreRequirements

        // Compiler identities Prism may reuse in addition to the active shader compiler.
        // With compilation disabled, a nonempty list selects the only eligible identities.
        compatibleShaderToolchains: [..] const string = []
    }
}

internal struct VulkanQueueFamilies
{
    graphics: u32 = Swag.U32.Max
    compute:  u32 = Swag.U32.Max
    transfer: u32 = Swag.U32.Max
}

internal func selectVulkanQueueFamilies(families: [..] const VkQueueFamilyProperties,
                                        graphicsAllowed: func||(u32)->bool)->VulkanQueueFamilies
{
    let graphicsBits = VkQueueFlagBits.VK_QUEUE_GRAPHICS_BIT | .VK_QUEUE_COMPUTE_BIT
    var result: #returntype
    for family, index in families where family.queueCount
    {
        let flags = family.queueFlags
        let queue = cast(u32, index)
        if result.graphics == Swag.U32.Max and
           (flags & graphicsBits) == graphicsBits and
           graphicsAllowed(queue)
        {
            result.graphics = queue
        }
        else if result.compute == Swag.U32.Max and
                (flags & .VK_QUEUE_COMPUTE_BIT) and
                not (flags & .VK_QUEUE_GRAPHICS_BIT)
        {
            result.compute = queue
        }
        else if result.transfer == Swag.U32.Max and
                (flags & .VK_QUEUE_TRANSFER_BIT) and
                not (flags & graphicsBits)
        {
            result.transfer = queue
        }
    }

    return result
}

// Extension feature bits that the Vulkan device can request at creation.
//
// [[Gpu.VulkanAdapter.extensionFeatures]] reports the bits advertised by the physical
// adapter. [[Gpu.VulkanDevice.enabledExtensionFeatures]] reports the bits enabled on
// the logical device. A missing extension leaves its bits false in either snapshot.
struct VulkanExtensionFeatures
{
    public readonly
    {
        depthClipControl:      bool     // Negative-one-to-one depth clip range.
        taskShader:            bool     // Task shader stage.
        meshShader:            bool     // Mesh shader stage.
        accelerationStructure: bool     // Acceleration structure objects.
        descriptorBindingAccelerationStructureUpdateAfterBind: bool     // Updates for acceleration structure descriptors after binding.
        rayQuery:              bool     // Ray queries in shader stages.
        swapchainMaintenance1: bool     // Swapchain maintenance, including presentation fences.
    }
}

// A physical adapter reported by Vulkan device discovery.
// The Vulkan 1.2 and 1.3 snapshots have empty feature bits below their respective API versions.
// Compare the physical feature bits with [[Gpu.VulkanDevice.features]] for an opened device.
struct VulkanAdapter
{
    public readonly
    {
        id:                  Guid128                    // Device UUID reported by Vulkan, or zero when unavailable.
        name:                String                     // Name supplied by the driver.
        kind:                VkPhysicalDeviceType       // Adapter classification supplied by Vulkan.
        apiVersion:          u32                        // Packed Vulkan API version supported by the adapter.
        vendorId:            u32                        // Vulkan vendor identifier.
        deviceId:            u32                        // Vulkan device identifier within that vendor.
        headlessRequirement: String                     // First missing headless prerequisite, or empty when the prerequisites are met.
        queueFamilies:       Array!{VkQueueFamilyProperties}     // Available families in Vulkan index order.
        deviceExtensions:    Array!{VkExtensionProperties}       // Advertised device extension names and specification revisions.
        extensionFeatures:   VulkanExtensionFeatures              // Advertised extension feature bits on Vulkan 1.1 or later.
        limits:              VkPhysicalDeviceLimits     // Physical limits reported by the driver.
        coreFeatures:        VkPhysicalDeviceFeatures         // Vulkan 1.0 features available on the physical adapter.
        vulkan12Features:    VkPhysicalDeviceVulkan12Features // Available features promoted to Vulkan 1.2. `pNext` is null.
        vulkan13Features:    VkPhysicalDeviceVulkan13Features // Available features promoted to Vulkan 1.3. `pNext` is null.
        presentationChecked: bool                      // Whether this report checks a host window.
        presentationRequirement: String                // First missing window prerequisite when checked, or empty.
    }
}

// Bytes this Vulkan allocator holds on one physical heap.
struct VulkanHeapAllocationStats
{
    public readonly
    {
        committedBytes:              u64     // Bytes committed in native device-memory blocks.
        usedBytes:                   u64     // Bytes assigned to resources and placement heaps, including ranges awaiting reclamation.
        retiringBytes:               u64     // Part of usedBytes awaiting GPU work or native destruction.
        streamStagingQueuedBytes:    u64     // Of usedBytes, stream staging awaiting submission or cleanup after a failure.
        streamStagingSubmittedBytes: u64    // Of usedBytes, submitted stream staging awaiting collection.
        streamStagingReusableBytes:  u64     // Of usedBytes, cached stream staging available for the next transfer.
    }
}

public impl VulkanHeapAllocationStats
{
    // Returns the unassigned bytes within committed blocks, including alignment gaps.
    mtd const freeBytes()->u64 => .committedBytes - .usedBytes
}

// The allocator's usage on each physical heap, in the order of [[Gpu.DeviceMemory]].
struct VulkanAllocationStats
{
    public readonly
    {
        heapCount: u32
        heaps:     [MaxDeviceMemoryHeaps] VulkanHeapAllocationStats
    }
}

// Counters a [[Gpu.VulkanDevice]] keeps for tests and diagnostics.
struct VulkanDeviceStats
{
    public
    {
        validationMessages: u32     // Unexpected warnings and errors from the Vulkan validation messenger.
        variantMisses:      u32     // Pipelines specialized at their first draw for formats they did not state.
        stateMismatches:    u32     // Barriers in accepted lists whose `before` state differs from the device's record.
        allocatedBytes:     u64     // Bytes of device memory allocated from the driver.
        usedBytes:          u64     // Bytes of that memory given to resources.
        retiringBytes:      u64     // Of `usedBytes`, bytes awaiting queued GPU work before reclamation.
        peakAllocatedBytes: u64     // Highest `allocatedBytes` since opening the device.
        budgetDenials:      u64     // Allocation attempts refused by the device memory budget.

        // What the translation of accepted command lists recorded.
        draws:              u64     // Draw commands.
        drawnInstances:     u64     // Instances of the direct draws: one per draw, the count of an instanced one.
        pipelineBinds:      u64     // `vkCmdBindPipeline` calls.
        vertexBufferBinds:  u64     // `vkCmdBindVertexBuffers2` calls.
        indexBufferBinds:   u64     // `vkCmdBindIndexBuffer` calls.
        pushConstantWrites: u64     // `vkCmdPushConstants` calls.
        parallelLists:      u64     // Lists translated as parallel jobs, each in its own command pool.

        // What the shader cook cache did, since the device opened.
        shaderCompiles:    u64     // Shaders compiled, on any thread.
        shadersFound:      u64     // Shader lookups a cook tier answered.
        blockingCompiles:  u64     // Shaders compiled on the thread that created a pipeline, which waited for them.
        preparedPipelines: u32     // Pipelines queued by [[Gpu.VulkanDevice.preparePipeline]] and [[Gpu.VulkanDevice.prepareComputePipeline]].
        adoptedPipelines:  u32     // Of them, those a creation took built.
        awaitedPipelines:  u32     // Of them, those a creation waited for, their job still running.
        fallbackPipelines: u32     // Pipelines created with their fallback shaders, their own being in no tier.
        pendingPipelines:  u32     // Of them, those whose own shaders are cooking now.
        swappedPipelines:  u32     // Pipelines whose cooked shaders replaced the fallback.
        failedCooks:       u32     // Pipelines whose own shaders did not compile: they keep the fallback.
    }
}

#static if #os == Swag.TargetOs.Windows
{
    alias VulkanWindowComposition = CompositionStorageDevice
    internal alias VulkanCompositionOpening = WindowsCompositionOpening
}
else
{
    struct VulkanWindowComposition {}
    internal struct VulkanCompositionOpening {}
}

// Reports a GPU allocation that would exceed the device's configured memory budget.
struct GpuMemoryBudgetError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Reports whether a GPU operation failed because its allocation exceeded a configured budget
// or the driver ran out of memory. Use it when a smaller GPU allocation can be retried.
func isMemoryExhaustion(error: any)->bool
    => error is GpuMemoryBudgetError or isVulkanOutOfMemory(error)

internal func isVulkanOutOfMemory(error: any)->bool
{
    if error is ResultError as native
    {
        return native.result == .VK_ERROR_OUT_OF_HOST_MEMORY or native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY
    }

    return false
}

// Returns the mask of heaps that refused this allocation, indexed as [[Gpu.DeviceMemory.heaps]].
// Zero represents an unavailable heap mask.
func allocationFailureHeaps(error: any)->u32
{
    if error is ResultError as native
    {
        return native.memoryHeaps
    }

    return 0
}

// Reports whether a GPU operation failed because the device was lost.
func isDeviceLoss(error: any)->bool
{
    if error is ResultError as native
    {
        return native.result == .VK_ERROR_DEVICE_LOST
    }

    return false
}

// The Vulkan 1.3 implementation of [[Gpu.IDevice]], the one backend of Gpu.
//
// [[Gpu.VulkanDevice.open]] prefers a suitable discrete Vulkan 1.3 device with dynamic rendering,
// synchronization2, timeline semaphores, descriptor indexing and depth clip control. Use
// [[Gpu.VulkanDevice.adapters]] to inspect adapters and select an identity before opening one.
// The device has no thread affinity, but it is used from one thread at a time.
//
// Where the device has them, it also enables storage images of the extended formats
// (`storageTextures`), and acceleration structures with ray queries (`rayQuery`) unless the options
// turn them off; [[Gpu.IDevice.features]] reports what it found. Shaders arrive in Swag ([[Gpu.ShaderSources]]). Their
// SPIR-V is a cooked asset ([[Gpu.ShaderCache]]): the device finds it in its tiers (the local one under
// `cacheDirectory`, the baked set shipped with the program, a shared one), and otherwise compiles
// it. A pipeline whose shaders no tier holds and that
// names fallback shaders found in a tier is created from them at once, while its own shaders cook
// on a thread of the device; a later submission swaps the cooked pipeline in, its compilation
// done off the frame (unless `shaderFallbacks` is off). Clip depth runs from -1 to 1, as the
// projections of Prism produce it, and row zero of a target is its bottom row, at clip y -1.
//
// Memory comes from a sub-allocator of 64 MiB blocks. Each submission records each list into its
// own command buffer, recording a command only for a state that changes, and signals the timeline
// semaphore of its queue; tickets are timeline values. Lists translate their barriers to
// synchronization2 barriers, and the device adds none for what their commands use. It first moves
// its record of resource states through the barriers of a submission in list order; a submission
// of several lists then translates them as parallel jobs, each into a command buffer of its own
// command pool.
#[Swag.ReflectPublic]
struct VulkanDevice
{
    loader:                     *const Loader     // The loader of the process.
    instance:                   VkInstance
    vki:                        InstanceTable
    messenger:                  VkDebugUtilsMessengerEXT
    windowPresentation:         bool
    windowMaintenanceSurface:   bool
    windowPresentFences:        bool
    windowComposition:          maybe *VulkanWindowComposition
    windowCompositionFence:     VkSemaphore
    debugNames:                 bool     // Whether the instance has VK_EXT_debug_utils, which labels GPU objects and graph passes.
    physical:                   VkPhysicalDevice
    device:                     VkDevice
    vkd:                        DeviceTable
    enabledExtensionNames:      Array!{string} // Names passed to the Vulkan device creation call.
    extensionFeatureBits:       VulkanExtensionFeatures
    multiDrawIndirect:          bool     // Several draw records in one indirect command.
    indirectCount:              bool     // Indirect draws with a count, of several records, from any first instance.
    maintenance4:               bool     // Whether linked shader inputs may use fewer components than their outputs.
    primitiveIds:               bool     // The geometry shader feature, which lets fragment shaders read `gl_PrimitiveID`.
    limits:                     VkPhysicalDeviceLimits
    memory:                     VulkanMemory
    lastStreamingDenials:       u64
    queues:                     Array!{VulkanQueue}     // Distinct queues; the first is the graphics queue.
    kindQueue:                  [3] u32     // Queue index of each queue kind.
    ticketIssuer:               u64         // Identity of this device lifetime.
    caps:                       DeviceFeatures
    name:                       String
    identity:                   String
    counters:                   VulkanDeviceStats
    validationLog:              VulkanValidationLog
    options:                    VulkanDeviceSettings
    cacheDirectory:             String
    sampleCounts:               u32     // Sample counts both color and depth targets support, one bit each.
    targetFormatLimits:         Array!{VulkanTargetFormatLimits}
    depthAttachment:            VkImageFormatProperties
    sampledDepthAttachment:     VkImageFormatProperties
    timestampPeriod:            f64
    timestampDomain:            VkTimeDomainKHR     // CPU monotonic domain, or the device domain if unavailable.
    sampleCalibratedTimestamps: maybe PFN_vkGetCalibratedTimestampsKHR
    deviceAddress:              bool
    storageImages:              bool     // Storage images in the tables: `storageTextures`.
    memoryBudgets:              bool     // `VK_EXT_memory_budget`: the driver reports the budget and usage of each heap.
    rayQuery:                   bool     // Acceleration structures and ray queries: `rayQuery`.
    adapterType:                VkPhysicalDeviceType
    shaderMathLibrary:          maybe *void   // Linux libm retained for Lavapipe shader compilation.
    selectedAdapterId:          Guid128
    warmAcceleration:           bool     // The Intel Arc driver can compile its BVH builder at the first build barrier.
    accelerationWarmupStarted:  bool
    accelerationWarmupBottoms:  bool
    accelerationWarmup:         maybe *VulkanAccelerationWarmup
    meshShaders:                bool         // Task and mesh stages: `meshShaders`.
    meshLimits:                 VkPhysicalDeviceMeshShaderPropertiesEXT     // Limits of the task and mesh stages, with `meshShaders`.
    blockFormats:               [3] bool     // Sampled BC, ASTC 4x4 and ETC2 textures: `bcTextures`, `astcTextures`, `etc2Textures`.
    maxAccelerationInstances:   u64          // Maximum top-level instance count of the device.
    scratchAlignment:           u64          // Alignment of the scratch memory of acceleration structure builds.

    buffers:    Array!{VulkanBuffer}
    textures:   Array!{VulkanTexture}
    targets:    Array!{VulkanTarget}
    pipelines:  Array!{VulkanPipeline}
    samplers:   Array!{VulkanSampler}
    queryPools: Array!{VulkanQueryPool}
    structures: Array!{VulkanStructure}
    heaps:      Array!{VulkanHeap}

    // Released slots by kind. The garbage queue retains the native objects independently.
    freeBuffers:    Array!{u32}
    freeTextures:   Array!{u32}
    freeTargets:    Array!{u32}
    freePipelines:  Array!{u32}
    freeSamplers:   Array!{u32}
    freeQueryPools: Array!{u32}
    freeStructures: Array!{u32}
    freeHeaps:      Array!{u32}

    shaderCache:       maybe IShaderStore
    pipelineCache:     VkPipelineCache
    #[Swag.Owns]
    pipelineStore:     maybe IPipelineStore
    pipelineCacheKey:  PipelineCacheKey
    driverCache:       DriverShaderCache     // The cache of the driver that slowed the opening.
    pipelineCacheLock: Swag.RWLock     // Shared by the driver compilations, exclusive to a save of the cache meanwhile.
    imageExecutor:     Swag.Executor
    imagePreparations: Array!{maybe *VulkanImagePreparation}
    imageRetirements:  Array!{maybe *VulkanImageRetirement}
    pipelineLanes:     [VulkanPipelineLane.MaxCount] VulkanPipelineLane
    pipelineLaneLimit: u32            // Lanes that may build at once.
    pipelineQueueOrder: u64          // Sequence of requests queued under the pipeline lock.
    pipelineBuildNs:   u64            // Time the lanes spent on pipelines the saved cache lacks.
    pipelineSave:      Swag.Work      // Saves the pipeline cache once the lanes have nothing left to build.
    pipelineLock:      Swag.Mutex     // Guards the lanes, the waiting cooks, and which prepared jobs started.
    pipelineProfile:   maybe IDeviceProfile
    pipelineObserver:  maybe IPipelineObserver
    cookJobs:          Array!{*VulkanCookJob}
    waitingCooks:      Array!{*VulkanCookJob}     // Cooks no lane took yet, oldest first.
    preparedJobs:      Array!{*VulkanPreparedPipeline}     // Pipelines prepared on the lanes, until a creation takes them.

    reload: VulkanShaderReload     // The files that the shaders come from, and the folder watched for their changes.

    // The bindless tables: one descriptor set bound by every command buffer.
    bindless:     PipelineLayout     // Layout of set zero and the push constants.
    bindlessPool: VkDescriptorPool
    bindlessSet:  VkDescriptorSet
    descriptorCounts: VulkanDescriptorStats
    tableSizes:   [DescriptorTableCount] u32             // Capacity of each bindless table.
    tableNext:    [DescriptorTableCount] u32             // First never used index of each table.
    tableFree:    [DescriptorTableCount] Array!{u32}     // Released indices of each table.
    tableRetiring: [DescriptorTableCount] u32           // Released indices still held by queued work.
    tableOwners:  [DescriptorTableCount] Array!{u64}     // CPU identities of live public descriptors.
    pushStages:   VkShaderStageFlags                     // Stages of the push constant range of every layout.

    // Resources behind the null entries of the tables.
    null2D:         VulkanImage
    nullBuffer:     VkBuffer
    nullAllocation: VulkanAllocation
    repeatSampler:  VkSampler

    // Work recorded outside lists, such as initial uploads, submitted before the next submission.
    uploads:                VkCommandBuffer
    uploadsClosed:          bool       // A close was attempted; retry only the queue submission.
    uploadsCloseResult:     VkResult
    uploadsSubmitted:       u64     // Value of the graphics timeline once the last ones complete.
    uploadWaits:            [3] SubmitTicket // Most recent users on each queue that the pending copies must follow.
    captureTransfers:       bool
    streamSequence:         u64
    streamCompleted:        u64            // Last successful transfer the owner can publish.
    streamRetired:          u64            // Last transfer that stopped using its staging and resources.
    streamTimeline:         VkSemaphore
    streamSubmitted:        u64
    streamFailure:          Swag.Error
    flightLog:              VulkanFlightLog
    submitLock:             Swag.Mutex     // Orders native graphics, compute and streaming submissions.
    streamDraft:            maybe *VulkanStreamBatch
    streamExecutor:         Swag.Executor
    streamRecordings:       [VulkanDevice.StreamBatchesInFlight] VulkanStreamRecording
    streamRecordingsBusy:   u32            // Reserved by the owner until recording and GPU use end.
    streamRetireExecutor:   Swag.Executor
    proxyExecutor:          Swag.Executor
    proxyWarmupAttempted:   bool
    retiredProxyRecordings: Array!{*VulkanProxyRecording}
    streamBatches:          Array!{maybe *VulkanStreamBatch}
    streamReleased:         Array!{maybe *VulkanStreamBatch}
    streamChunks:           Array!{VulkanStreamChunk}
    streamStagingBytes:     u64
    streamStagingTrimAt:    u64
    streamGarbage:          u64            // Garbage belonging to streaming rather than draw-only work.
    chunks:                 Array!{VulkanChunk}
    garbage:                Array!{VulkanGarbage}
    trackedRetirements:     HashSet!{u64}
    storageDescriptorViews: Array!{VulkanStorageDescriptorView}
    readback:               VulkanChunk     // Host buffer of readTarget and readTexture.

    submissionState: VulkanSubmissionState     // Tentative resource states until the native queue accepts the lists.

    // Parallel translation of the lists of one submission.
    encodeLock:       Swag.Mutex      // Guards what jobs share: chunks, descriptor pools, variants, pass views.
    parallelCommands: u64             // Commands a submission holds at least to translate in parallel.
    copyRegions:      Array!{VkBufferCopy}     // Regions of the copy a [[Gpu.IDevice.writeBufferRanges]] records.
    encodeOrder:      Array!{u64}     // Lists of a parallel submission, longest first: commands above 16 bits, index below.
}

impl VulkanDevice
{
    // Returns the optional source of text shaders associated with the device.
    public mtd const shaderStore()->maybe IShaderStore => .shaderCache

    // Returns the capabilities of the open device.
    mtd const features()->DeviceFeatures => .caps

    // Returns the Vulkan UUID of the physical adapter selected for this device.
    mtd const adapterId()->Guid128 => .selectedAdapterId

    // Returns the names passed as device extensions when creating this logical device.
    //
    // Compare with [[Gpu.VulkanAdapter.deviceExtensions]] for the physical adapter's advertised list.
    // [[Gpu.VulkanDevice.features]] reports usable capabilities, including promoted core features.
    // The returned slice is valid until the device is closed.
    mtd const enabledDeviceExtensions()->[..] const string
        where result from me
            => .enabledExtensionNames.toSlice()

    // Returns the extension feature bits enabled when opening this device.
    mtd const enabledExtensionFeatures()->VulkanExtensionFeatures => .extensionFeatureBits

    // Returns the Vulkan queue family used for this kind of submission.
    //
    // The index refers to the selected adapter's `queueFamilies` from
    // [[Gpu.VulkanDevice.adapters]]. Kinds with the same family share a native queue on
    // this device.
    mtd const queueFamily(kind: QueueKind)->u32 => .queues[.kindQueue[cast(u32, kind)]].family

    // Returns backend limits not represented by the common feature record.
    mtd const maxDispatchGroups()->[3] u32        => .limits.maxComputeWorkGroupCount
    mtd const maxTextureDimension()->u32          => .limits.maxImageDimension2D
    mtd const availableMemory()->u64              => .memory.available()
    mtd const maximumAccelerationInstances()->u64 => .maxAccelerationInstances
    // Reports whether the driver identifies the adapter as a CPU implementation.
    mtd const usesSoftwareAdapter()->bool => .adapterType == .VK_PHYSICAL_DEVICE_TYPE_CPU

    // Reports whether the driver identifies the selected adapter as an integrated or discrete GPU.
    //
    // Use this to validate a borrowed device against [[Gpu.VulkanDeviceOptions.requireHardwareCompute]].
    mtd const hasHardwareCompute()->bool => isHardwareComputeAdapter(.adapterType)
    mtd const usesFallbackShaders()->bool         => .options.shaderFallbacks
    mtd const hasMemoryBudget()->bool             => .options.memoryBudget != 0

    // Reports and controls whether new uploads enter the asynchronous transfer batch.
    mtd const capturesTransfers()->bool => .captureTransfers

    // Orders the pending implicit uploads after these submissions without waiting on the CPU.
    //
    // Call before recording writes to resources previously used on another queue. Implicit uploads
    // run on the graphics queue and later submissions wait for their copies. Multiple calls retain
    // the latest ticket of each queue until the next nonempty upload batch is submitted. The graphics
    // queue already orders its own copies. Call on the submission owner with transfer capture off.
    mtd orderUploadsAfter(waits: [..] const SubmitTicket) fail
    {
        if .captureTransfers
        {
            fail Errors.BadParameterError{"implicit upload waits need transfer capture to be disabled"}
        }

        try .checkWaits(waits)
        for ticket in waits where ticket.isValid()
        {
            let queue = .kindQueue[cast(u32, ticket.queue)]
            if queue and ticket.value > .uploadWaits[queue].value
            {
                .uploadWaits[queue] = ticket
            }
        }
    }

    mtd setTransferCapture(enabled: bool)
    {
        .captureTransfers = enabled
    }

    mtd const transferSequence()->u64 => .streamDraft!.sequence

    mtd holdTransferBytes(bytes: #move Array!{u8})
    {
        .streamDraft!.payloads.add(#move bytes)
    }

    // Reports whether uploads or their deferred resource releases still need service.
    mtd const hasTransferWork()->bool
    {
        return not .streamBatches.isEmpty() or not .streamReleased.isEmpty() or
               not .imagePreparations.isEmpty() or not .imageRetirements.isEmpty() or
               .streamGarbage != 0
    }

    // Reports whether cached transfer staging still needs an idle cleanup pass.
    mtd const hasPendingStagingTrim()->bool => .streamStagingBytes > StreamStagingCacheBytes

    mtd const hasRetiringProxyWork()->bool
    {
        for recording in .retiredProxyRecordings where not recording.warmOnly
        {
            return true
        }

        return false
    }

    mtd const nativeAccelerationNeedsWarmup()->bool => .warmAcceleration
    mtd const accelerationIsWarming()->bool         => .accelerationWarmupStarted
    mtd const hasWarmedBottomStructures()->bool     => .accelerationWarmupBottoms

    mtd retainRetiredProxyRecording(recording: *VulkanProxyRecording)
    {
        .retiredProxyRecordings.add(recording)
    }

    mtd observePipelines(observer: maybe IPipelineObserver)
    {
        .pipelineObserver = observer
    }

    mtd const graphicsSubmitted()->u64 => Atomic.get(ref .queues[0].submitted)

    // Returns the last issued graphics ticket, or an empty ticket before the first submission.
    mtd const graphicsTicket()->SubmitTicket
    {
        let value = .graphicsSubmitted()
        return value ? SubmitTicket{.Graphics, value, .ticketIssuer} : SubmitTicket{}
    }
    mtd const graphicsCompleted()->u64 => Atomic.get(ref .queues[0].completed)

    mtd pollTicket(ticket: SubmitTicket)->bool fail
    {
        try .checkTicket(ticket)
        return not ticket.isValid() or try .waitQueueFor(.kindQueue[cast(u32, ticket.queue)], ticket.value, 0)
    }

    // Reports whether the ticket is empty or names an issued point on this device's timeline.
    mtd const ownsTicket(ticket: SubmitTicket)->bool
    {
        if not ticket.isValid()
        {
            return true
        }

        let kind = cast(u32, ticket.queue)
        return ticket.issuer != 0 and ticket.issuer == .ticketIssuer and kind < .kindQueue.count and
               ticket.value <= Atomic.get(ref .queues[.kindQueue[kind]].submitted)
    }

    internal mtd const checkTicket(ticket: SubmitTicket) fail
    {
        if not .ownsTicket(ticket)
        {
            fail Errors.BadParameterError{"the submission ticket names no issued work on this device"}
        }
    }

    internal mtd const checkWaits(waits: [..] const SubmitTicket) fail
    {
        for ticket in waits
        {
            try .checkTicket(ticket)
        }
    }

    // Opens a device as [[Gpu.VulkanDevice.open]] does, through `loader` in place of the loader of
    // the process when it is given: the tests lend devices to one another through theirs.
    // The device takes ownership of the supplied stores.
    func openObserved(options: VulkanDeviceOptions, shaderCache: maybe IShaderStore, directory: string = "", profile: maybe IDeviceProfile = null, loader: maybe *const Loader = null, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        => try openWithPresentation(options, shaderCache, directory, profile, loader, pipelineStore)

    // Opens a device with the specified stores, observer and loader and copies its startup validation report.
    // The report is available after both a successful and a failed initialization.
    func openObserved(options: VulkanDeviceOptions, shaderCache: maybe IShaderStore, startupValidation: *VulkanValidationReport,
                      directory: string = "", profile: maybe IDeviceProfile = null, loader: maybe *const Loader = null,
                      pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        => try openWithPresentation(options, shaderCache, directory, profile, loader, pipelineStore, startupValidation: startupValidation)

    private func allocate()->*VulkanDevice
    {
        // Entry points and native handles start clear. The work unit needs its own identity.
        let result = cast(*VulkanDevice, Memory.alloc(#sizeof(VulkanDevice), alignment: #alignof(VulkanDevice)))
        Memory.clear(result, #sizeof(VulkanDevice))
        Swag.init(ref result.pipelineSave, 1)
        return result
    }

    internal func openWithPresentation(options: VulkanDeviceOptions, shaderCache: maybe IShaderStore, directory: string = "",
                                       profile: maybe IDeviceProfile = null, loader: maybe *const Loader = null,
                                       pipelineStore: maybe IPipelineStore = null, presentation: maybe *const void = null,
                                       startupValidation: maybe *VulkanValidationReport = null)->*VulkanDevice fail
    {
        let result = allocate()
        defer #fail VulkanDevice.close(result)
        // Copy the log before failure cleanup closes the device.
        defer
        {
            if let report = startupValidation
            {
                deref report = result.validationReport()
            }
        }

        result.options          = VulkanDeviceSettings.from(options)
        result.shaderCache      = shaderCache
        result.pipelineStore    = pipelineStore
        result.pipelineProfile  = profile
        result.ticketIssuer     = try issueResourceId(0)
        result.parallelCommands = ParallelEncodeCommands
        result.cacheDirectory   = directory
        if directory.count
        {
            catch Directory.create(directory, true)
        }

        var stageStart = profile ? deviceProfileNow() : 0
        let endStage   = func|profile, ref stageStart|(name: string)
        {
            if let capture = profile
            {
                stageStart = capture.startup(name, stageStart)
            }
        }

        let windowRequirement = try result.createInstance(profile, loader, presentation != null)
        endStage("Create Vulkan instance")
        try result.pickPhysicalDevice(presentation, windowRequirement)
        endStage("Select graphics adapter")

        scope
        {
            // Launch the cache read as soon as the adapter is known, beside device creation.
            var pipelineData: PipelineCacheData
            var cacheRead:    Swag.Work
            if let store = result.pipelineStore
            {
                let cacheStore: IPipelineStore = store
                cacheRead.submit(func|cacheStore, key = result.pipelineCacheKey, profile, ref pipelineData|()
                {
                    let start = profile ? deviceProfileNow() : 0
                    pipelineData = catch cacheStore.load(key) orelse PipelineCacheData{}
                    discard (profile?.startup("Read Vulkan pipeline cache file", start) orelse 0)
                })
            }

            // The driver creates its D3D11 device beside the Vulkan one, on the same adapter.
            var composition: VulkanCompositionOpening
            #static if #os == Swag.TargetOs.Windows
            {
                if presentation
                {
                    composition.start(result.compositionLuid())
                }
            }

            try result.createDevice(presentation)
            endStage("Create graphics device and queues")
            result.pipelineLaneLimit = VulkanPipelineLane.defaultCount()
            result.imageExecutor.start("Prism Upload")
            let awaitingCache = cacheRead.isPending()
            cacheRead.wait()
            if awaitingCache
            {
                endStage("Wait for Vulkan pipeline cache file")
            }

            try result.createPipelineCache(pipelineData.bytes.toSlice())
            endStage("Create Vulkan pipeline cache")
            #static if #os == Swag.TargetOs.Windows
            {
                if presentation
                {
                    try result.openWindowsComposition(#move try composition.finish())
                    endStage("Open Windows composition")
                }
            }
        }

        try result.createTables()
        endStage("Create Vulkan descriptor tables")
        try result.createDefaults()
        endStage("Create default graphics resources")
        result.describe()
        return result
    }

    // Returns the shader cache of the driver that slowed the opening of this device, or an invalid value.
    mtd const slowDriverCache()->DriverShaderCache => .driverCache

    // Waits for the device, then releases every resource, the device and the instance.
    func close(device: *VulkanDevice)
        where ends device
    {
        Memory.delete(device)
    }

    // Polls the queues and releases their completed native resources.
    //
    // Call on the submission thread to reclaim memory before allocating replacements.
    mtd collectCompletedResources()
    {
        .collect(false)
    }

    // Returns the counters of the device.
    mtd stats()->VulkanDeviceStats
    {
        var result = .counters
        result.validationMessages = .validationLog.unexpected.load()
        result.allocatedBytes     = .memory.allocatedBytes
        result.usedBytes          = .memory.usedBytes
        result.peakAllocatedBytes = .memory.peakAllocatedBytes
        result.budgetDenials      = .memory.budgetDenials
        let shaders = (.shaderCache?.counts() orelse {0, 0})
        result.shaderCompiles   = shaders.compiled
        result.shadersFound     = shaders.found
        result.pendingPipelines = cast(u32, .cookJobs.count)
        return result
    }

    // Snapshots allocation counters on the device owner without polling queues or the driver.
    mtd const allocationStats()->VulkanAllocationStats
    {
        var result: #returntype
        result.heapCount = .memory.properties.memoryHeapCount
        for index in result.heapCount
        {
            result.heaps[index] = {.memory.committedByHeap[index], .memory.usedByHeap[index], .memory.retiringByHeap[index]}
        }

        let submitted = Swag.atomicLoad(cast #unconst (*u64, ref .streamSubmitted))
        for ref block in .streamChunks
        {
            let allocation = ref block.data.allocation
            let heap = ref result.heaps[allocation.heapIndex]
            if block.sequence <= .streamRetired
            {
                heap.streamStagingReusableBytes += allocation.size
            }
            else if block.sequence <= submitted
            {
                heap.streamStagingSubmittedBytes += allocation.size
            }
            else
            {
                heap.streamStagingQueuedBytes += allocation.size
            }
        }

        return result
    }

    // Returns a copy of the recent validation diagnostics and the counts since opening.
    // The snapshot can be taken while other threads deliver validation messages.
    mtd validationReport()->VulkanValidationReport => .validationLog.report()

    mtd opDrop()
    {
        .releaseAccelerationWarmup()
        .stopCooking()
        .reload.stop()
        defer .shaderCache?.release()
        defer .pipelineStore?.release()
        if .device != cast(VkDevice, 0)
        {
            .proxyExecutor.close()
            .drainStreamTransfers()
            .streamExecutor.close()
            .streamRetireExecutor.close()
            .observeStatus(.vkd.vkDeviceWaitIdle(.device), "vkDeviceWaitIdle")
            .destroyStreamRecordings()
            .collectRetiredProxyRecordings(true)
            for block in .streamChunks
            {
                .vkd.vkDestroyBuffer(.device, block.data.buffer, null)
                .memory.free(block.data.allocation)
            }

            .collectImagePreparations(true)
            .destroyEverything()
            .imageExecutor.close()
            #static if #os == Swag.TargetOs.Windows
            {
                .closeWindowsComposition()
            }

            .vkd.vkDestroyDevice(.device, null)
        }

        if .messenger != cast(VkDebugUtilsMessengerEXT, 0)
        {
            .vki.vkDestroyDebugUtilsMessengerEXT!(.instance, .messenger, null)
        }

        if .instance != cast(VkInstance, 0)
        {
            closeInstance(ref .vki, .instance)
        }

        #static if #os == Swag.TargetOs.Linux
        {
            if let library = .shaderMathLibrary
            {
                discard Linux.dlclose(library)
            }
        }
    }
}

private struct VulkanAdapterFeatureQuery
{
    core:             VkPhysicalDeviceFeatures
    version12:        VkPhysicalDeviceVulkan12Features
    version13:        VkPhysicalDeviceVulkan13Features
    depthClipControl: VkBool32
}

private struct VulkanRequiredFeature
{
    supported: VkBool32
    name:      string
}

internal impl VulkanDevice
{
    // Creates the instance, under the validation layer and its messenger when asked.
    mtd createInstance(profile: maybe IDeviceProfile, loader: maybe *const Loader, presentation: bool)->string fail
        where .loader keeps loader
    {
        var stageStart = profile ? deviceProfileNow() : 0
        catch { .loader = loader orelse try Loader.process() } as error
        {
            let message = Errors.mkString(Format.toString("The Vulkan loader % is unavailable (%)", LoaderLibraryName, Errors.message(error)))
            fail VulkanStartupError{message, reason: .NoLoader}
        }

        stageStart = profile?.startup("Load Vulkan runtime", stageStart) orelse 0
        let version = .loader.instanceVersion()
        if version < VK_API_VERSION_1_3
        {
            let message = Errors.mkString(Format.toString("Vulkan 1.3 is required. The Vulkan loader supports %.%", apiVersionMajor(version), apiVersionMinor(version)))
            fail VulkanStartupError{message, reason: .OldLoader, availableVersion: version}
        }

        let globalTable = .loader.globalTable
        if .options.validation
        {
            let layers = try enumerate!{VkLayerProperties}(func|globalTable|(count: *u32, items: maybe [*] VkLayerProperties)->VkResult => globalTable.vkEnumerateInstanceLayerProperties(count, items))
            for layer in layers where toString(layer.layerName) == ValidationLayerName
            {
                .validationLog.layerVersion = layer.specVersion
                .validationLog.layerImplementation = layer.implementationVersion
                break
            }

            if not .validationLog.layerVersion
            {
                fail Swag.SystemError{"the Khronos validation layer is not installed"}
            }
        }

        with var messengerInfo: VkDebugUtilsMessengerCreateInfoEXT
        {
            .messageSeverity = .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT
            .messageType     = .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT
            .pfnUserCallback = ref onValidationMessage
            .pUserData       = ref me.validationLog
        }

        with var application: VkApplicationInfo
        {
            .pApplicationName = "swag prism".buffer
            .pEngineName      = "prism".buffer
            .apiVersion       = VK_API_VERSION_1_3
        }

        // The names of the shader modules let a tool pick them, as the validation layer does to
        // instrument a few shaders only; a layer loaded from the environment reads them too.
        let extensions = try enumerate!{VkExtensionProperties}(func|globalTable|(count: *u32, items: maybe [*] VkExtensionProperties)->VkResult => globalTable.vkEnumerateInstanceExtensionProperties(null, count, items))
        for extension in extensions where toString(extension.extensionName) == VK_EXT_DEBUG_UTILS_EXTENSION_NAME
        {
            .debugNames = true
        }

        let layerNames:     [1] maybe [*] const u8 = [ValidationLayerName.buffer]
        var extensionNames: Array!{maybe [*] const u8}
        with var info:      VkInstanceCreateInfo
        {
            .pApplicationInfo = ref application
        }

        if .options.validation or .debugNames
        {
            extensionNames.add(VK_EXT_DEBUG_UTILS_EXTENSION_NAME.buffer)
        }

        // Diagnose a missing driver or device before reporting a missing window capability. A
        // loader with no driver may list no usable surface extensions.
        var windowRequirement = ""
        if presentation
        {
            #static if #os == Swag.TargetOs.Linux
            {
                if not hasExtension(extensions, VK_KHR_SURFACE_EXTENSION_NAME)
                {
                    windowRequirement = VK_KHR_SURFACE_EXTENSION_NAME
                }
                else if not hasExtension(extensions, VK_KHR_XCB_SURFACE_EXTENSION_NAME)
                {
                    windowRequirement = VK_KHR_XCB_SURFACE_EXTENSION_NAME
                }
                else
                {
                    extensionNames.add(VK_KHR_SURFACE_EXTENSION_NAME.buffer)
                    extensionNames.add(VK_KHR_XCB_SURFACE_EXTENSION_NAME.buffer)
                    .windowMaintenanceSurface = hasExtension(extensions, VK_KHR_GET_SURFACE_CAPABILITIES_2_EXTENSION_NAME) and
                                                hasExtension(extensions, VK_EXT_SURFACE_MAINTENANCE_1_EXTENSION_NAME)
                    if .windowMaintenanceSurface
                    {
                        extensionNames.add(VK_KHR_GET_SURFACE_CAPABILITIES_2_EXTENSION_NAME.buffer)
                        extensionNames.add(VK_EXT_SURFACE_MAINTENANCE_1_EXTENSION_NAME.buffer)
                    }
                }
            }
            else if #os != Swag.TargetOs.Windows
            {
                fail Swag.SystemError{"Vulkan presentation is unavailable on this platform"}
            }
        }

        info.enabledExtensionCount   = cast(u32, extensionNames.count)
        info.ppEnabledExtensionNames = extensionNames.buffer
        if .options.validation
        {
            info.pNext = ref messengerInfo
            info.enabledLayerCount   = 1
            info.ppEnabledLayerNames = layerNames.buffer
        }

        stageStart = profile?.startup("Query Vulkan instance capabilities", stageStart) orelse 0
        let probe  = DriverCacheProbe.start()
        let status = globalTable.vkCreateInstance(ref info, null, ref .instance)
        if status == .VK_ERROR_INCOMPATIBLE_DRIVER
        {
            fail VulkanStartupError{"No usable Vulkan driver could create a Vulkan 1.3 instance", reason: .NoDriver}
        }

        try check(status, "vkCreateInstance")
        .driverCache = probe.finish()
        stageStart = profile?.startup("Call vkCreateInstance", stageStart) orelse 0
        .vki       = try .loader.loadInstance(.instance)
        if .options.validation
        {
            try check(.vki.vkCreateDebugUtilsMessengerEXT!(.instance, ref messengerInfo, null, ref .messenger), "vkCreateDebugUtilsMessengerEXT")
        }

        discard (profile?.startup("Resolve Vulkan instance functions", stageStart) orelse 0)
        return windowRequirement
    }

    mtd supportsWindowQueue(physical: VkPhysicalDevice, family: u32, presentation: maybe *const void)->bool
    {
        if not presentation
        {
            return true
        }

        #static if #os == Swag.TargetOs.Linux
        {
            let drawable = cast(*const Env.XcbDrawable, presentation)
            return .vki.vkGetPhysicalDeviceXcbPresentationSupportKHR!(physical, family, drawable.connection, drawable.visual) != 0
        }
        else
        {
            discard physical
            discard family
            return #os == Swag.TargetOs.Windows
        }
    }

    private mtd const physicalDevices()->Array!{VkPhysicalDevice} fail
    {
        let instance         = .instance
        let enumerateDevices = .vki.vkEnumeratePhysicalDevices
        return try enumerate!{VkPhysicalDevice}(func|enumerateDevices, instance|(count, items) => enumerateDevices(instance, count, items))
    }

    private mtd const physicalAdapterId(physical: VkPhysicalDevice)->Guid128
    {
        var identity: VkPhysicalDeviceIDProperties
        var info = VkPhysicalDeviceProperties2{pNext: ref identity}
        .vki.vkGetPhysicalDeviceProperties2(physical, ref info)
        return Guid128.fromBytes(identity.deviceUUID)
    }

    // Ranks suitable adapters and records a prerequisite if no device qualifies.
    mtd pickPhysicalDevice(presentation: maybe *const void, windowRequirement: string) fail
    {
        let devices = try .physicalDevices()
        if not devices.count
        {
            fail VulkanStartupError{"The Vulkan driver found no physical device", reason: .NoDevice}
        }

        let wantedId         = .options.adapterId
        let chooseById       = not wantedId.isNull()
        let wantedName       = chooseById ? String{} : Env.variable("SWAG_VULKAN_ADAPTER")
        let preferences      = chooseById ? VulkanCoreRequirements.None : .options.preferredCoreFeatures
        var matchedSelection = false
        var best: VkPhysicalDevice
        var bestRank         = -1_s32
        var matchedAdapter   = false
        var newestVersion: u32
        var missing          = ""
        for physical in devices
        {
            var properties: VkPhysicalDeviceProperties
            .vki.vkGetPhysicalDeviceProperties(physical, ref properties)
            let matches = chooseById ?
                          properties.apiVersion >= VK_API_VERSION_1_1 and .physicalAdapterId(physical) == wantedId :
                          not wantedName.count or Utf8.contains(toString(properties.deviceName), wantedName.toString())
            if not matches
            {
                continue
            }

            matchedSelection = true
            if .options.requireHardwareCompute and not isHardwareComputeAdapter(properties.deviceType)
            {
                continue
            }

            matchedAdapter = true
            newestVersion  = Math.max(newestVersion, properties.apiVersion)
            if properties.apiVersion < VK_API_VERSION_1_3
            {
                continue
            }

            var rank = vulkanAdapterRank(properties.deviceType, preferences)
            if rank <= bestRank
            {
                continue
            }

            var requirement = windowRequirement
            if not requirement.count
            {
                let features = .queryAdapterFeatures(physical, properties.apiVersion)
                if preferences
                {
                    let matched = preferences & supportedVulkanCoreFeatures(ref features.core, ref features.version12)
                    rank = vulkanAdapterRank(properties.deviceType, matched)
                    if rank <= bestRank
                    {
                        continue
                    }
                }

                requirement = try .missingDeviceRequirement(physical, .physicalQueueFamilies(physical).toSlice(), presentation, ref features)
            }

            if requirement.count
            {
                if not missing.count
                {
                    missing = requirement
                }

                continue
            }

            best     = physical
            bestRank = rank
            .pipelineCacheKey = {vendor: properties.vendorID, device: properties.deviceID, driver: properties.driverVersion}
        }

        if best == cast(VkPhysicalDevice, 0)
        {
            if not matchedSelection
            {
                if chooseById
                {
                    let message = Errors.mkString(Format.toString("Vulkan found no adapter with UUID %", wantedId))
                    fail VulkanStartupError{message, reason: .NoAdapterId}
                }

                let message = Errors.mkString(Format.toString("Vulkan found no adapter whose name contains '%'", wantedName))
                fail VulkanStartupError{message, reason: .NoNamedAdapter}
            }

            if not matchedAdapter
            {
                fail VulkanStartupError{"Vulkan found no integrated or discrete GPU", reason: .NoHardwareDevice}
            }

            if newestVersion < VK_API_VERSION_1_3
            {
                let message = Errors.mkString(Format.toString("Vulkan 1.3 is required. The newest detected device supports %.%", apiVersionMajor(newestVersion), apiVersionMinor(newestVersion)))
                fail VulkanStartupError{message, reason: .OldDevice, availableVersion: newestVersion}
            }

            fail missingVulkanRequirement(missing)
        }

        .physical = best
        .selectedAdapterId = chooseById ? wantedId : .physicalAdapterId(best)
    }

    private mtd const physicalQueueFamilies(physical: VkPhysicalDevice)->Array!{VkQueueFamilyProperties}
    {
        var count: u32
        .vki.vkGetPhysicalDeviceQueueFamilyProperties(physical, ref count, null)
        var result: #returntype
        if count
        {
            result.resize(count)
            .vki.vkGetPhysicalDeviceQueueFamilyProperties(physical, ref count, result.buffer)
            result.resize(count)
        }

        return result
    }

    private mtd queueFamiliesFor(physical: VkPhysicalDevice, families: [..] const VkQueueFamilyProperties, presentation: maybe *const void)->VulkanQueueFamilies
    {
        let device = me
        return selectVulkanQueueFamilies(families, func|device, physical, presentation|(family)
                                         => device.supportsWindowQueue(physical, family, presentation))
    }

    // Reads core feature records from versions the physical adapter supports.
    private mtd queryAdapterFeatures(physical: VkPhysicalDevice, apiVersion: u32)->VulkanAdapterFeatureQuery
    {
        var result: #returntype
        if apiVersion < VK_API_VERSION_1_2
        {
            .vki.vkGetPhysicalDeviceFeatures(physical, ref result.core)
            return result
        }

        var clipControl: VkPhysicalDeviceDepthClipControlFeaturesEXT
        if apiVersion >= VK_API_VERSION_1_3
        {
            result.version12.pNext = ref result.version13
            result.version13.pNext = ref clipControl
        }

        var features = VkPhysicalDeviceFeatures2{pNext: ref result.version12}
        .vki.vkGetPhysicalDeviceFeatures2(physical, ref features)
        result.core             = features.features
        result.depthClipControl = clipControl.depthClipControl
        result.version12.pNext  = null
        result.version13.pNext  = null
        return result
    }

    // Reads extension feature bits independently of the options used to open a device.
    private mtd queryExtensionFeatures(physical: VkPhysicalDevice, extensions: *const Array!{VkExtensionProperties})->VulkanExtensionFeatures
    {
        var probe: VkPhysicalDeviceFeatures2
        var clip:  VkPhysicalDeviceDepthClipControlFeaturesEXT
        var mesh:  VkPhysicalDeviceMeshShaderFeaturesEXT
        var accel: VkPhysicalDeviceAccelerationStructureFeaturesKHR
        var query: VkPhysicalDeviceRayQueryFeaturesKHR
        var swap:  VkPhysicalDeviceSwapchainMaintenance1FeaturesEXT
        if hasExtension(deref extensions, VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME)
        {
            clip.pNext  = probe.pNext
            probe.pNext = ref clip
        }

        if hasExtension(deref extensions, VK_EXT_MESH_SHADER_EXTENSION_NAME)
        {
            mesh.pNext  = probe.pNext
            probe.pNext = ref mesh
        }

        if hasExtension(deref extensions, VK_KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME)
        {
            accel.pNext = probe.pNext
            probe.pNext = ref accel
        }

        if hasExtension(deref extensions, VK_KHR_RAY_QUERY_EXTENSION_NAME)
        {
            query.pNext = probe.pNext
            probe.pNext = ref query
        }

        if hasExtension(deref extensions, VK_EXT_SWAPCHAIN_MAINTENANCE_1_EXTENSION_NAME)
        {
            swap.pNext  = probe.pNext
            probe.pNext = ref swap
        }

        if probe.pNext
        {
            .vki.vkGetPhysicalDeviceFeatures2(physical, ref probe)
        }

        return {depthClipControl: clip.depthClipControl != 0, taskShader: mesh.taskShader != 0,
                meshShader: mesh.meshShader != 0, accelerationStructure: accel.accelerationStructure != 0,
                descriptorBindingAccelerationStructureUpdateAfterBind: accel.descriptorBindingAccelerationStructureUpdateAfterBind != 0,
                rayQuery: query.rayQuery != 0, swapchainMaintenance1: swap.swapchainMaintenance1 != 0}
    }

    // Returns the first unavailable prerequisite of a Vulkan 1.3 device.
    private mtd missingDeviceRequirement(physical: VkPhysicalDevice, families: [..] const VkQueueFamilyProperties,
                                         presentation: maybe *const void, features: *const VulkanAdapterFeatureQuery,
                                         knownExtensions: maybe *const Array!{VkExtensionProperties} = null)->string fail
    {
        let features12 = ref features.version12
        let features13 = ref features.version13
        let required: [?] VulkanRequiredFeature = [
            {features13.dynamicRendering,                              "dynamicRendering"},
            {features13.synchronization2,                              "synchronization2"},
            {features12.timelineSemaphore,                             "timelineSemaphore"},
            {features.depthClipControl,                                "depthClipControl"},
            {features12.runtimeDescriptorArray,                        "runtimeDescriptorArray"},
            {features12.descriptorBindingPartiallyBound,               "descriptorBindingPartiallyBound"},
            {features12.descriptorBindingVariableDescriptorCount,      "descriptorBindingVariableDescriptorCount"},
            {features12.descriptorBindingSampledImageUpdateAfterBind,  "descriptorBindingSampledImageUpdateAfterBind"},
            {features12.descriptorBindingStorageBufferUpdateAfterBind, "descriptorBindingStorageBufferUpdateAfterBind"},
            {features12.descriptorBindingUpdateUnusedWhilePending,     "descriptorBindingUpdateUnusedWhilePending"},
            {features12.shaderSampledImageArrayNonUniformIndexing,     "shaderSampledImageArrayNonUniformIndexing"},
            {features12.hostQueryReset,                                "hostQueryReset"}]
        for entry in required where not entry.supported
        {
            return entry.name
        }

        var queried: Array!{VkExtensionProperties}
        if not knownExtensions
        {
            queried = try .deviceExtensions(physical)
        }

        let extensions = knownExtensions orelse ref queried
        if not hasExtension(deref extensions, VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME)
        {
            return VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME
        }

        let chosen = .queueFamiliesFor(physical, families, presentation)
        if chosen.graphics == Swag.U32.Max
        {
            #static if #os == Swag.TargetOs.Linux
            {
                if presentation
                {
                    return "a graphics and compute queue that supports XCB presentation"
                }
            }

            return "a graphics and compute queue"
        }

        if (.options.requiredQueues & .DedicatedCompute) and chosen.compute == Swag.U32.Max
        {
            return "a dedicated compute queue family"
        }

        if (.options.requiredQueues & .DedicatedTransfer) and chosen.transfer == Swag.U32.Max
        {
            return "a dedicated transfer queue family"
        }

        let requiredCore = missingVulkanCoreRequirement(.options.requiredCoreFeatures, ref features.core, features12)
        if requiredCore.count
        {
            return requiredCore
        }

        if presentation
        {
            #static if #os == Swag.TargetOs.Windows
            {
                return .windowsCompositionRequirement(physical, deref extensions)
            }
            else
            {
                if not hasExtension(deref extensions, VK_KHR_SWAPCHAIN_EXTENSION_NAME)
                {
                    return VK_KHR_SWAPCHAIN_EXTENSION_NAME
                }
            }
        }

        return ""
    }

    // Creates the device with one queue of each distinct family Prism uses.
    mtd createDevice(presentation: maybe *const void = null) fail
    {
        var properties: VkPhysicalDeviceProperties
        .vki.vkGetPhysicalDeviceProperties(.physical, ref properties)
        .limits          = properties.limits
        .timestampPeriod = cast(f64, properties.limits.timestampPeriod)
        .adapterType     = properties.deviceType
        .name            = Format.toString("Vulkan %.% (%)", apiVersionMajor(properties.apiVersion), apiVersionMinor(properties.apiVersion), toString(properties.deviceName))
        .identity        = Format.toString("Vulkan %:%:% %", properties.vendorID, properties.deviceID, properties.driverVersion, toString(properties.deviceName))
        #static if #os == Swag.TargetOs.Linux
        {
            if .usesSoftwareAdapter()
            {
                var driver: VkPhysicalDeviceDriverProperties
                var info = VkPhysicalDeviceProperties2{pNext: ref driver}
                .vki.vkGetPhysicalDeviceProperties2(.physical, ref info)
                if driver.driverID == .VK_DRIVER_ID_MESA_LLVMPIPE
                {
                    // The LLVM JIT resolves shader math functions through the process symbol table.
                    // Vulkan loads the ICD locally, which can leave the ICD's libm outside that table.
                    .shaderMathLibrary = Linux.dlopen("libm.so.6".buffer, Linux.RTLD_NOW | Linux.RTLD_GLOBAL)
                    if not .shaderMathLibrary
                    {
                        fail Swag.SystemError{"cannot load libm for Lavapipe shaders"}
                    }
                }
            }
        }
        #static if #os == Swag.TargetOs.Windows
        {
            .warmAcceleration = properties.vendorID == 0x8086 and properties.deviceID == 0x7D55
        }

        let families = .physicalQueueFamilies(.physical)

        let chosen = .queueFamiliesFor(.physical, families.toSlice(), presentation)

        .windowPresentation = presentation != null
        var priority   = 1.0_f32
        var queueInfos: [3] VkDeviceQueueCreateInfo
        var queueCount = 0_u32
        for family in [chosen.graphics, chosen.compute, chosen.transfer] where family != Swag.U32.Max
        {
            queueInfos[queueCount] = {queueFamilyIndex: family, queueCount: 1, pQueuePriorities: ref priority}
            queueCount += 1
        }

        var supported: VkPhysicalDeviceFeatures
        .vki.vkGetPhysicalDeviceFeatures(.physical, ref supported)

        // The structures of an extension join the chain only when the device has the extension.
        let extensions    = try .deviceExtensions(.physical)
        let rayExtensions = .options.rayQueries and
                            hasExtension(extensions, VK_KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME) and
                            hasExtension(extensions, VK_KHR_RAY_QUERY_EXTENSION_NAME) and
                            hasExtension(extensions, VK_KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME)
        let meshExtension = hasExtension(extensions, VK_EXT_MESH_SHADER_EXTENSION_NAME)
        var probeQuery    = VkPhysicalDeviceRayQueryFeaturesKHR{}
        var probeAccel    = VkPhysicalDeviceAccelerationStructureFeaturesKHR{pNext: ref probeQuery}
        var probeMesh     = VkPhysicalDeviceMeshShaderFeaturesEXT{pNext: rayExtensions ? ref probeAccel : null}
        var probe13       = VkPhysicalDeviceVulkan13Features{}
        var probe12       = VkPhysicalDeviceVulkan12Features{pNext: ref probe13}
        probe13.pNext = meshExtension ? ref probeMesh : probeMesh.pNext

        var presentFeatures = VkPhysicalDeviceSwapchainMaintenance1FeaturesEXT{pNext: probe13.pNext}
        if .windowMaintenanceSurface and hasExtension(extensions, VK_EXT_SWAPCHAIN_MAINTENANCE_1_EXTENSION_NAME)
        {
            probe13.pNext = ref presentFeatures
        }

        var probe = VkPhysicalDeviceFeatures2{pNext: ref probe12}
        .vki.vkGetPhysicalDeviceFeatures2(.physical, ref probe)
        .windowPresentFences = presentFeatures.swapchainMaintenance1 != 0
        .deviceAddress       = probe12.bufferDeviceAddress != 0
        .multiDrawIndirect   = supported.multiDrawIndirect != 0
        .indirectCount       = supportsVulkanIndirectCount(ref supported, ref probe12)
        readVulkanShaderIntegerFeatures(ref .caps, ref probe.features, ref probe12)
        .storageImages = supported.shaderStorageImageExtendedFormats != 0 and
                         probe12.descriptorBindingStorageImageUpdateAfterBind != 0 and
                         probe12.shaderStorageImageArrayNonUniformIndexing != 0
        .rayQuery = rayExtensions and
                    .deviceAddress and
                    probeAccel.accelerationStructure != 0 and
                    probeAccel.descriptorBindingAccelerationStructureUpdateAfterBind != 0 and
                    probeQuery.rayQuery != 0
        #static if #os == Swag.TargetOs.Windows
        {
            // Arc 7D55 with driver 101.8860 leaves both the hit and miss unwritten in
            // the single-triangle query test (std.prism.074). Keep the software BVH
            // on this driver. A new driver must exercise the query test again.
            if properties.vendorID == 0x8086 and
               properties.deviceID == 0x7D55 and
               properties.driverVersion == (101 << 14 | 8860)
            {
                .rayQuery = false
            }
        }

        if .rayQuery
        {
            var accelProperties = VkPhysicalDeviceAccelerationStructurePropertiesKHR{}
            var properties2     = VkPhysicalDeviceProperties2{pNext: ref accelProperties}
            .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties2)
            .maxAccelerationInstances = accelProperties.maxInstanceCount
            .scratchAlignment         = Math.max(cast(u64, accelProperties.minAccelerationStructureScratchOffsetAlignment), 1)
        }

        .maintenance4 = probe13.maintenance4 != 0

        // Mesh pipelines need both stages: a task stage is optional in a pipeline, not in Gpu.
        // Their SPIR-V 1.6 sizes its workgroups with `LocalSizeId`, which needs `maintenance4`.
        .meshShaders = meshExtension and
                       probeMesh.taskShader != 0 and
                       probeMesh.meshShader != 0 and
                       probe13.maintenance4 != 0
        if .meshShaders
        {
            .meshLimits = {}
            var properties2 = VkPhysicalDeviceProperties2{pNext: ref .meshLimits}
            .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties2)
            .meshLimits.pNext = null
        }

        var clipControl = VkPhysicalDeviceDepthClipControlFeaturesEXT{depthClipControl: VK_TRUE}
        with var features13: VkPhysicalDeviceVulkan13Features
        {
            .pNext            = ref clipControl
            .dynamicRendering = VK_TRUE
            .synchronization2 = VK_TRUE
            .shaderDemoteToHelperInvocation = probe13.shaderDemoteToHelperInvocation
            .maintenance4     = probe13.maintenance4
        }

        with var features12: VkPhysicalDeviceVulkan12Features
        {
            .pNext = ref features13
            .timelineSemaphore                             = VK_TRUE
            .hostQueryReset                                = VK_TRUE
            .descriptorIndexing                            = probe12.descriptorIndexing
            .runtimeDescriptorArray                        = VK_TRUE
            .descriptorBindingPartiallyBound               = VK_TRUE
            .descriptorBindingVariableDescriptorCount      = VK_TRUE
            .descriptorBindingSampledImageUpdateAfterBind  = VK_TRUE
            .descriptorBindingStorageBufferUpdateAfterBind = VK_TRUE
            .descriptorBindingUpdateUnusedWhilePending     = VK_TRUE
            .shaderSampledImageArrayNonUniformIndexing     = VK_TRUE
            .shaderStorageBufferArrayNonUniformIndexing    = probe12.shaderStorageBufferArrayNonUniformIndexing
            .bufferDeviceAddress                           = probe12.bufferDeviceAddress
            .drawIndirectCount                             = me.indirectCount ? VK_TRUE : VK_FALSE
            .shaderBufferInt64Atomics                      = me.caps.bufferInt64Atomics ? VK_TRUE : VK_FALSE
            .shaderSharedInt64Atomics                      = me.caps.sharedInt64Atomics ? VK_TRUE : VK_FALSE
        }

        if .storageImages
        {
            features12.descriptorBindingStorageImageUpdateAfterBind = VK_TRUE
            features12.shaderStorageImageArrayNonUniformIndexing    = VK_TRUE
        }

        var rayQueryFeatures = VkPhysicalDeviceRayQueryFeaturesKHR{rayQuery: VK_TRUE}
        with var accelFeatures: VkPhysicalDeviceAccelerationStructureFeaturesKHR
        {
            .pNext = ref rayQueryFeatures
            .accelerationStructure = VK_TRUE
            .descriptorBindingAccelerationStructureUpdateAfterBind = VK_TRUE
        }

        if .rayQuery
        {
            clipControl.pNext = ref accelFeatures
        }

        var meshFeatures = VkPhysicalDeviceMeshShaderFeaturesEXT{pNext: clipControl.pNext, taskShader: VK_TRUE, meshShader: VK_TRUE}
        if .meshShaders
        {
            clipControl.pNext = ref meshFeatures
        }

        if .windowPresentFences
        {
            presentFeatures.pNext = clipControl.pNext
            clipControl.pNext     = ref presentFeatures
        }

        var features = VkPhysicalDeviceFeatures2{pNext: ref features12}
        features.features.samplerAnisotropy                 = supported.samplerAnisotropy
        features.features.multiDrawIndirect                 = supported.multiDrawIndirect
        features.features.drawIndirectFirstInstance         = supported.drawIndirectFirstInstance
        .caps.indirectFirstInstance                         = features.features.drawIndirectFirstInstance != 0
        features.features.pipelineStatisticsQuery           = supported.pipelineStatisticsQuery
        .caps.pipelineStatistics                            = supported.pipelineStatisticsQuery != 0
        features.features.fragmentStoresAndAtomics          = supported.fragmentStoresAndAtomics
        .caps.fragmentStores                                = supported.fragmentStoresAndAtomics != 0
        features.features.geometryShader                    = supported.geometryShader
        .primitiveIds                                       = supported.geometryShader != 0
        features.features.shaderInt64                       = .caps.shaderInt64 ? VK_TRUE : VK_FALSE
        features.features.vertexPipelineStoresAndAtomics    = supported.vertexPipelineStoresAndAtomics
        features.features.shaderStorageImageExtendedFormats = .storageImages ? VK_TRUE : VK_FALSE
        features.features.textureCompressionBC              = supported.textureCompressionBC
        features.features.textureCompressionASTC_LDR        = supported.textureCompressionASTC_LDR
        features.features.textureCompressionETC2            = supported.textureCompressionETC2

        // A block family counts when its feature is on and each of its formats samples with
        // filtering; the shorter families repeat their last format.
        let blockFeatures: [3] VkBool32 = [supported.textureCompressionBC, supported.textureCompressionASTC_LDR, supported.textureCompressionETC2]
        let blockFormats:  [3, 12] TextureFormat = [[.Bc1, .Bc1Srgb, .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc4, .Bc5, .Bc6hUfloat, .Bc6hSfloat, .Bc7, .Bc7Srgb],
                                                    [.Astc4x4, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb, .Astc4x4Srgb],
                                                    [.Etc2Rgb, .Etc2RgbSrgb, .Etc2Rgba, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb, .Etc2RgbaSrgb]]
        for family in 3
        {
            var usable = blockFeatures[family] != 0
            for format in blockFormats[family]
            {
                var formatProperties: VkFormatProperties
                .vki.vkGetPhysicalDeviceFormatProperties(.physical, vulkanFormat(format), ref formatProperties)
                let wanted = VkFormatFeatureFlagBits.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | .VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT | .VK_FORMAT_FEATURE_TRANSFER_DST_BIT |
                             .VK_FORMAT_FEATURE_TRANSFER_SRC_BIT
                usable = usable and (formatProperties.optimalTilingFeatures & wanted) == wanted
            }

            .blockFormats[family] = usable
        }

        .caps.maxSamplerAnisotropy = supported.samplerAnisotropy ? properties.limits.maxSamplerAnisotropy : 1

        var enabled: Array!{string}
        enabled.add(VK_EXT_DEPTH_CLIP_CONTROL_EXTENSION_NAME)
        #static if #os == Swag.TargetOs.Linux
        {
            if .windowPresentation
            {
                enabled.add(VK_KHR_SWAPCHAIN_EXTENSION_NAME)
            }
        }

        if .windowPresentFences
        {
            enabled.add(VK_EXT_SWAPCHAIN_MAINTENANCE_1_EXTENSION_NAME)
        }

        let khrCalibration = hasExtension(extensions, VK_KHR_CALIBRATED_TIMESTAMPS_EXTENSION_NAME)
        let calibration    = khrCalibration ? VK_KHR_CALIBRATED_TIMESTAMPS_EXTENSION_NAME :
                             VK_EXT_CALIBRATED_TIMESTAMPS_EXTENSION_NAME
        if hasExtension(extensions, calibration)
        {
            .timestampDomain = .findTimestampDomain(khrCalibration)
            if .timestampDomain != .VK_TIME_DOMAIN_DEVICE_KHR
            {
                enabled.add(calibration)
            }
        }

        if .rayQuery
        {
            enabled.add(VK_KHR_ACCELERATION_STRUCTURE_EXTENSION_NAME)
            enabled.add(VK_KHR_RAY_QUERY_EXTENSION_NAME)
            enabled.add(VK_KHR_DEFERRED_HOST_OPERATIONS_EXTENSION_NAME)
        }

        if .meshShaders
        {
            enabled.add(VK_EXT_MESH_SHADER_EXTENSION_NAME)
        }

        .memoryBudgets = hasExtension(extensions, VK_EXT_MEMORY_BUDGET_EXTENSION_NAME)
        if .memoryBudgets
        {
            enabled.add(VK_EXT_MEMORY_BUDGET_EXTENSION_NAME)
        }

        #static if #os == Swag.TargetOs.Windows
        {
            if .windowPresentation
            {
                enabled.add(VK_KHR_EXTERNAL_MEMORY_WIN32_EXTENSION_NAME)
                enabled.add(VK_KHR_EXTERNAL_SEMAPHORE_WIN32_EXTENSION_NAME)
            }
        }

        var nativeNames: Array!{maybe [*] const u8}
        nativeNames.reserve(enabled.count)
        for name in enabled
        {
            nativeNames.add(name.buffer)
        }

        with var info: VkDeviceCreateInfo
        {
            .pNext = ref features
            .queueCreateInfoCount    = queueCount
            .pQueueCreateInfos       = queueInfos.buffer
            .enabledExtensionCount   = cast(u32, nativeNames.count)
            .ppEnabledExtensionNames = nativeNames.buffer
        }

        try check(.vki.vkCreateDevice(.physical, ref info, null, ref .device), "vkCreateDevice")
        .enabledExtensionNames = #move enabled
        .extensionFeatureBits  = {depthClipControl: clipControl.depthClipControl != 0,
                                  taskShader: .meshShaders and meshFeatures.taskShader != 0,
                                  meshShader: .meshShaders and meshFeatures.meshShader != 0,
                                  accelerationStructure: .rayQuery and accelFeatures.accelerationStructure != 0,
                                  descriptorBindingAccelerationStructureUpdateAfterBind: .rayQuery and accelFeatures.descriptorBindingAccelerationStructureUpdateAfterBind != 0,
                                  rayQuery: .rayQuery and rayQueryFeatures.rayQuery != 0,
                                  swapchainMaintenance1: .windowPresentFences and presentFeatures.swapchainMaintenance1 != 0}
        .vkd = try .loader.loadDevice(.instance, .device)
        if .timestampDomain != .VK_TIME_DOMAIN_DEVICE_KHR
        {
            let name    = khrCalibration ? "vkGetCalibratedTimestampsKHR" : "vkGetCalibratedTimestampsEXT"
            let resolve = cast(DeviceResolver, unwrap .loader.resolveInstance(.instance, "vkGetDeviceProcAddr".buffer))
            .sampleCalibratedTimestamps = cast(maybe PFN_vkGetCalibratedTimestampsKHR, resolve(.device, name.buffer))
            if not .sampleCalibratedTimestamps
            {
                .timestampDomain = .VK_TIME_DOMAIN_DEVICE_KHR
            }
        }

        var memoryProperties: VkPhysicalDeviceMemoryProperties
        .vki.vkGetPhysicalDeviceMemoryProperties(.physical, ref memoryProperties)
        .memory = VulkanMemory{vkd: ref .vkd, device: .device, properties: memoryProperties, atomSize: properties.limits.nonCoherentAtomSize, deviceAddress: .deviceAddress, budget: .options.memoryBudget, renderReserve: .options.renderMemoryReserve}

        // Queues, each with its timeline and its command pool.
        for index in queueCount
        {
            .queues.add(VulkanQueue{family: queueInfos[index].queueFamilyIndex})
            let queue     = .queues.backPtr()
            let validBits = families[queue.family].timestampValidBits
            queue.graphics      = index == 0
            queue.timestampMask = validBits >= 64 ? Swag.U64.Max : (1_u64 << validBits) - 1
            .vkd.vkGetDeviceQueue(.device, queue.family, 0, ref queue.queue)

            var timelineInfo  = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
            var semaphoreInfo = VkSemaphoreCreateInfo{pNext: ref timelineInfo}
            try check(.vkd.vkCreateSemaphore(.device, ref semaphoreInfo, null, ref queue.timeline), "vkCreateSemaphore")
            var poolInfo = VkCommandPoolCreateInfo{flags: .VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT, queueFamilyIndex: queue.family}
            try check(.vkd.vkCreateCommandPool(.device, ref poolInfo, null, ref queue.pool), "vkCreateCommandPool")
        }

        let streamType = VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
        let streamInfo = VkSemaphoreCreateInfo{pNext: ref streamType}
        try check(.vkd.vkCreateSemaphore(.device, ref streamInfo, null, ref .streamTimeline), "vkCreateSemaphore")

        .kindQueue[0] = 0
        .kindQueue[1] = chosen.compute != Swag.U32.Max ? 1 : 0
        .kindQueue[2] = chosen.transfer != Swag.U32.Max ? (chosen.compute != Swag.U32.Max ? 2 : 1) : 0

        // Counts need not be contiguous: lavapipe offers 1 and 4, not 2.
        .sampleCounts = cast(u32, properties.limits.framebufferColorSampleCounts & properties.limits.framebufferDepthSampleCounts) | 1
    }

    mtd findTimestampDomain(khr: bool)->VkTimeDomainKHR
    {
        const HostDomain = #os == Swag.TargetOs.Windows ?
                           VkTimeDomainKHR.VK_TIME_DOMAIN_QUERY_PERFORMANCE_COUNTER_KHR :
                           VkTimeDomainKHR.VK_TIME_DOMAIN_CLOCK_MONOTONIC_KHR

        // The instance loader can resolve an entry point offered by another GPU.
        // Query the spelling advertised by this physical device.
        let name = khr ? "vkGetPhysicalDeviceCalibrateableTimeDomainsKHR" :
                   "vkGetPhysicalDeviceCalibrateableTimeDomainsEXT"
        let enumerate = cast(maybe PFN_vkGetPhysicalDeviceCalibrateableTimeDomainsKHR, .loader.resolveInstance(.instance, name.buffer))
        if not enumerate
        {
            return .VK_TIME_DOMAIN_DEVICE_KHR
        }

        var count: u32
        if enumerate(.physical, ref count, null) != .VK_SUCCESS or not count
        {
            return .VK_TIME_DOMAIN_DEVICE_KHR
        }

        var domains: Array!{VkTimeDomainKHR}
        domains.resize(count)
        if enumerate(.physical, ref count, domains.buffer) != .VK_SUCCESS
        {
            return .VK_TIME_DOMAIN_DEVICE_KHR
        }

        var host, device: bool
        for domain in domains.toSlice()[0 until count]
        {
            host   = host or domain == HostDomain
            device = device or domain == .VK_TIME_DOMAIN_DEVICE_KHR
        }

        return host and device ? HostDomain : .VK_TIME_DOMAIN_DEVICE_KHR
    }

    mtd createPipelineCache(data: [..] const u8) fail
    {
        let info = VkPipelineCacheCreateInfo{initialDataSize: data.count, pInitialData: data.buffer}
        try check(.vkd.vkCreatePipelineCache(.device, ref info, null, ref .pipelineCache), "vkCreatePipelineCache")
    }

    // Saves the pipeline cache, ignoring failures: the cache only saves time.
    mtd savePipelineCache()
    {
        if let store = .pipelineStore
        {
            var size: u64
            if .vkd.vkGetPipelineCacheData(.device, .pipelineCache, ref size, null) != .VK_SUCCESS or not size
            {
                return
            }

            let fill = func|device = me|(bytes: [..] u8)->u64 fail
            {
                var written = bytes.count
                try check(device.vkd.vkGetPipelineCacheData(device.device, device.pipelineCache, ref written, bytes.buffer), "vkGetPipelineCacheData")
                return written
            }

            catch store.save(.pipelineCacheKey, size, fill)
        }
    }

    // Fills the features the device reports.
    mtd describe()
    {
        var floatControls: VkPhysicalDeviceFloatControlsProperties
        var properties = VkPhysicalDeviceProperties2{pNext: ref floatControls}
        .vki.vkGetPhysicalDeviceProperties2(.physical, ref properties)
        .describeTargets()

        var fullColor: VkFormatProperties
        .vki.vkGetPhysicalDeviceFormatProperties(.physical, .VK_FORMAT_R32G32B32A32_SFLOAT, ref fullColor)
        var singleChannel: VkFormatProperties
        .vki.vkGetPhysicalDeviceFormatProperties(.physical, .VK_FORMAT_R16_SFLOAT, ref singleChannel)
        let blendable = VkFormatFeatureFlagBits.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT |
                        .VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT |
                        .VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT
        with let caps = ref .caps
        {
            .name                  = me.name
            .identity              = me.identity
            .compute               = true
            .maxDispatchGroups     = me.limits.maxComputeWorkGroupCount
            .float32Rte            = floatControls.shaderRoundingModeRTEFloat32 != 0
            .float32DenormPreserve = floatControls.shaderDenormPreserveFloat32 != 0
            .float32SignedZeroInfNanPreserve = floatControls.shaderSignedZeroInfNanPreserveFloat32 != 0
            .storageBuffers        = true
            caps.primitiveIds          = me.primitiveIds
            .maxStorageBufferBytes = me.limits.maxStorageBufferRange
            .indirect              = true
            caps.indirectCount         = me.indirectCount
            .maxIndirectDrawCount  = me.limits.maxDrawIndirectCount
            .timestamps            = me.queues[0].timestampMask != 0
            .calibratedTimestamps  = .timestamps and
                                     me.timestampDomain != .VK_TIME_DOMAIN_DEVICE_KHR and
                                     me.queues[me.kindQueue[1]].timestampMask == me.queues[0].timestampMask
            caps.deviceAddress                     = me.deviceAddress
            .asyncCompute                      = me.kindQueue[1] != 0
            .transferQueue                     = me.kindQueue[2] != 0
            .maxPushConstantBytes              = MaxPushConstantBytes
            .maxBindlessTextures               = me.tableSizes[cast(u32, DescriptorKind.Texture)]
            .maxBindlessSamplers               = me.tableSizes[cast(u32, DescriptorKind.Sampler)]
            .maxBindlessBuffers                = me.tableSizes[cast(u32, DescriptorKind.Buffer)]
            .volumeTextures                    = true
            .arrayTextures                     = true
            .sampledDepthSamples               = me.sampleCounts & cast(u32, me.sampledDepthAttachment.sampleCounts)
            .sampledDepth                      = .sampledDepthSamples != 0
            .dynamicFrontFace                  = true
            .dynamicDepthBias                  = true
            .maxColorImages                    = Math.min(MaxColorImages, me.limits.maxColorAttachments)
            .r16FloatBlend                     = singleChannel.optimalTilingFeatures & blendable == blendable
            .rgba32FloatBlend                  = fullColor.optimalTilingFeatures & blendable == blendable
            .storageTextures                   = me.storageImages
            caps.rayQuery                          = me.rayQuery
            .maxBindlessStorageTextures        = me.tableSizes[cast(u32, DescriptorKind.StorageTexture)]
            .maxBindlessAccelerationStructures = me.tableSizes[cast(u32, DescriptorKind.AccelerationStructure)]
            .bcTextures                        = me.blockFormats[0]
            .astcTextures                      = me.blockFormats[1]
            .etc2Textures                      = me.blockFormats[2]
            caps.meshShaders                       = me.meshShaders
            .maxMeshOutputVertices             = me.meshLimits.maxMeshOutputVertices
            .maxMeshOutputPrimitives           = me.meshLimits.maxMeshOutputPrimitives
            .maxMeshWorkGroupInvocations       = me.meshLimits.maxMeshWorkGroupInvocations
            .maxTaskWorkGroupInvocations       = me.meshLimits.maxTaskWorkGroupInvocations
            .maxTaskPayloadBytes               = me.meshLimits.maxTaskPayloadSize
            .maxMeshTaskGroups                 = Math.min(Math.min(me.meshLimits.maxTaskWorkGroupCount[0], me.meshLimits.maxTaskWorkGroupTotalCount),
                                                          Math.min(me.meshLimits.maxMeshWorkGroupCount[0], me.meshLimits.maxMeshWorkGroupTotalCount))
        }
    }

    // Returns the extensions the physical device offers.
    mtd deviceExtensions(physical: VkPhysicalDevice)->Array!{VkExtensionProperties} fail
    {
        let vki = ref .vki
        return try enumerate!{VkExtensionProperties}(func|enumerateExtensions = vki.vkEnumerateDeviceExtensionProperties, physical|(count: *u32, items: maybe [*] VkExtensionProperties)->VkResult => enumerateExtensions(physical, null, count, items))
    }

    // Destroys every resource the device still owns, after the device went idle.
    mtd destroyEverything()
    {
        let device: IDevice = me
        for ref record in .buffers where record.handleId
        {
            device.destroyBuffer({record.handleId})
        }

        for ref record in .textures where record.handleId
        {
            device.destroyTexture({record.handleId})
        }

        for ref record in .targets where record.handleId
        {
            device.destroyTarget({record.handleId})
        }

        for ref record in .pipelines where record.handleId
        {
            device.destroyPipeline({record.handleId})
        }

        for ref record in .samplers where record.handleId
        {
            device.destroySampler({record.handleId})
        }

        for ref record in .queryPools where record.handleId
        {
            device.destroyQueryPool({record.handleId})
        }

        for ref record in .structures where record.handleId
        {
            device.destroyAccelerationStructure({record.handleId})
        }

        for ref record in .heaps where record.handleId
        {
            device.destroyHeap({record.handleId})
        }

        .collect(true)
        for chunk in .chunks
        {
            .vkd.vkDestroyBuffer(.device, chunk.buffer, null)
            .memory.free(chunk.allocation)
        }

        .vkd.vkDestroyBuffer(.device, .readback.buffer, null)
        .memory.free(.readback.allocation)
        .destroyImage(ref .null2D)
        .vkd.vkDestroyBuffer(.device, .nullBuffer, null)
        .memory.free(.nullAllocation)
        .vkd.vkDestroySampler(.device, .repeatSampler, null)
        .vkd.vkDestroyDescriptorPool(.device, .bindlessPool, null)
        .bindless.destroy(.vkd, .device)
        if .pipelineCache != cast(VkPipelineCache, 0)
        {
            .savePipelineCache()
            .vkd.vkDestroyPipelineCache(.device, .pipelineCache, null)
        }

        for queue in .queues
        {
            .vkd.vkDestroyCommandPool(.device, queue.pool, null)
            for lane in queue.lanes
            {
                .vkd.vkDestroyCommandPool(.device, lane.pool, null)
            }

            .vkd.vkDestroySemaphore(.device, queue.timeline, null)
        }

        .vkd.vkDestroySemaphore(.device, .streamTimeline, null)
        .memory.release()
    }
}

// Reports whether `extensions` holds the extension `name`.
func hasExtension(extensions: Array!{VkExtensionProperties}, name: string)->bool
{
    for extension in extensions where toString(extension.extensionName) == name
    {
        return true
    }

    return false
}

impl VulkanDevice
{
    // Lists physical Vulkan adapters, headless prerequisites, available queue families,
    // advertised device extensions and physical limits without opening a logical device.
    //
    // The list includes unsuitable adapters. Use the `id` of a compatible adapter in
    // [[Gpu.VulkanDeviceOptions.adapterId]] to select it in [[Gpu.VulkanDevice.open]]. The
    // `headlessRequirement` includes the queue and core requirements supplied by the host.
    func adapters(requiredQueues: VulkanQueueRequirements = .None, requiredCoreFeatures: VulkanCoreRequirements = .None)->Array!{VulkanAdapter} fail
        => try adapters(options: {requiredQueues: requiredQueues, requiredCoreFeatures: requiredCoreFeatures})

    // Checks every adapter against the hardware, queue and core requirements in `options`.
    //
    // Pass the same options to [[Gpu.VulkanDevice.open]] when choosing an adapter from the list.
    // An empty `headlessRequirement` means the adapter meets those requirements.
    func adapters(options: VulkanDeviceOptions)->Array!{VulkanAdapter} fail
        => try inspectAdapters(options, null)

    internal func inspectAdapters(options: VulkanDeviceOptions, presentation: maybe *const void)->Array!{VulkanAdapter} fail
    {
        let probe = allocate()
        defer VulkanDevice.close(probe)
        probe.options.requiredQueues       = options.requiredQueues
        probe.options.requiredCoreFeatures = options.requiredCoreFeatures
        let windowRequirement = try probe.createInstance(null, null, presentation: presentation != null)
        let devices = try probe.physicalDevices()
        var result: #returntype
        result.reserve(devices.count)
        for physical in devices
        {
            var properties: VkPhysicalDeviceProperties
            probe.vki.vkGetPhysicalDeviceProperties(physical, ref properties)
            let features          = probe.queryAdapterFeatures(physical, properties.apiVersion)
            let id                = properties.apiVersion >= VK_API_VERSION_1_1 ? probe.physicalAdapterId(physical) : Guid128{}
            var families          = probe.physicalQueueFamilies(physical)
            var extensions        = try probe.deviceExtensions(physical)
            let extensionFeatures = properties.apiVersion >= VK_API_VERSION_1_1 ?
                                    probe.queryExtensionFeatures(physical, ref extensions) : VulkanExtensionFeatures{}
            let missingHardware = options.requireHardwareCompute and not isHardwareComputeAdapter(properties.deviceType)
            let admission = missingHardware ? "an integrated or discrete GPU" :
                            (properties.apiVersion < VK_API_VERSION_1_3 ? "Vulkan 1.3" : "")
            let headlessRequirement = admission.count ? admission :
                                      try probe.missingDeviceRequirement(physical, families.toSlice(), null, ref features, ref extensions)
            var presentationRequirement = ""
            if presentation
            {
                presentationRequirement = admission.count ? admission : windowRequirement
                if not presentationRequirement.count
                {
                    presentationRequirement = try probe.missingDeviceRequirement(physical, families.toSlice(), presentation,
                                                                                ref features, ref extensions)
                }
            }

            result.add(VulkanAdapter{id: id, name: String.from(toString(properties.deviceName)),
                                     kind: properties.deviceType, apiVersion: properties.apiVersion,
                                     vendorId: properties.vendorID, deviceId: properties.deviceID,
                                     headlessRequirement: String.from(headlessRequirement), queueFamilies: #move families,
                                     deviceExtensions: #move extensions, extensionFeatures: extensionFeatures,
                                     limits: properties.limits, coreFeatures: features.core,
                                     vulkan12Features: features.version12, vulkan13Features: features.version13,
                                     presentationChecked: presentation != null,
                                     presentationRequirement: String.from(presentationRequirement)})
        }

        return result
    }

    // Opens a Vulkan device using shader code compiled with the program.
    func open(options: VulkanDeviceOptions = {}, pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        => try openObserved(options, null, pipelineStore: pipelineStore)

    // Opens a headless Vulkan device and copies the diagnostics received through initialization.
    //
    // Set [[Gpu.VulkanDeviceOptions.validation]] to enable diagnostics. The supplied snapshot is
    // replaced on each attempt and remains available if opening the device raises a startup error.
    func open(options: VulkanDeviceOptions, startupValidation: *VulkanValidationReport,
              pipelineStore: maybe IPipelineStore = null)->*VulkanDevice fail
        => try openObserved(options, null, startupValidation, pipelineStore: pipelineStore)
}

// The driver must identify the adapter as a physical GPU to satisfy a strict compute request.
internal func isHardwareComputeAdapter(kind: VkPhysicalDeviceType)->bool
{
    return kind == .VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU or kind == .VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU
}
