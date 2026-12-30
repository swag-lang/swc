#global internal
#global namespace Diagnostics

using Core

// Controlled faults and scheduling conditions that the cross-module renderer tests need to reproduce.
// Calls run on the device owner, with no callers changing the same state concurrently.
#[Swag.NoDoc]
public func withholdPipelineLayout(device: *VulkanDevice, handle: PipelineHandle)->u64 fail
{
    let pipeline = try device.pipeline(handle)
    let layout   = cast(u64, pipeline.layout)
    pipeline.layout = cast(Vulkan.VkPipelineLayout, 0)
    return layout
}

#[Swag.NoDoc]
public func restorePipelineLayout(device: *VulkanDevice, handle: PipelineHandle, layout: u64) fail
{
    (try device.pipeline(handle)).layout = cast(Vulkan.VkPipelineLayout, layout)
}

#[Swag.NoDoc]
public func setCookFailure(device: *VulkanDevice, handle: PipelineHandle, error: maybe any, stageError = false) fail
{
    let pipeline = try device.pipeline(handle)
    pipeline.stageError = stageError
    pipeline.cookError.capture(error)
}

#[Swag.NoDoc]
public func hasCookFailure(device: *VulkanDevice, handle: PipelineHandle)->bool fail => not (try device.pipeline(handle)).cookError.isEmpty()

#[Swag.NoDoc]
public func setCookStageError(device: *VulkanDevice, handle: PipelineHandle, value: bool) fail
{
    (try device.pipeline(handle)).stageError = value
}

// A job identity remains comparable after the device adopts or drops the job.
#[Swag.NoDoc]
public struct PreparedCompute
{
    job: maybe *VulkanPreparedPipeline
}

#[Swag.NoDoc]
public func findBuiltCompute(device: *VulkanDevice, name: string)->PreparedCompute
{
    for job in device.preparedJobs where job.compute and job.state.name == name and job.built
    {
        return PreparedCompute{job}
    }

    Swag.require(false, Format.toString("no prepared compute pipeline named %", name))
    return {}
}

#[Swag.NoDoc]
public func setComputeBuilt(device: *VulkanDevice, prepared: PreparedCompute, built: bool)
{
    for job in device.preparedJobs where job == prepared.job
    {
        job.built = built
        return
    }
}

#[Swag.NoDoc]
public func setComputeStarted(device: *VulkanDevice, prepared: PreparedCompute, started: bool)
{
    Sync.scopedLock(ref device.pipelineLock)
    for job in device.preparedJobs where job == prepared.job
    {
        job.started = started
        return
    }
}

// Places a compute job on the shared workers so a gate can hold it before compilation.
#[Swag.NoDoc]
public func startGatedCompute(device: *VulkanDevice, desc: ComputePipelineDesc, gate: *Sync.Event)->PreparedCompute
{
    let lanes = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    let job    = unwrap device.queueComputePipeline(desc)
    let result = PreparedCompute{job}
    setComputeStarted(device, result, true)
    device.setPipelineConcurrency(lanes)
    job.work.submit(func|job, gate|()
    {
        gate.wait()
        job.run()
    },
                    .Background)
    return result
}

#[Swag.NoDoc]
public func waitForGatedCompute(prepared: PreparedCompute)->void => (unwrap prepared.job).work.wait()

// Occupies one already idle lane while the test waits for a different lane to do work.
#[Swag.NoDoc, Swag.NoCopy]
public struct BlockedPipelineLane
{
    item: VulkanPreparedPipeline
}

#[Swag.NoDoc]
public func setFirstLaneBlocked(device: *VulkanDevice, blocked: maybe *BlockedPipelineLane)
{
    Sync.scopedLock(ref device.pipelineLock)
    device.pipelineLanes[0].prepared = blocked ? ref blocked.item : null
}

#[Swag.NoDoc]
public func waitForEssentialMaterialCooks(device: *VulkanDevice)
{
    for job in device.cookJobs where job.essential
    {
        job.wait()
    }
}

#[Swag.NoDoc]
public func setAsyncCompute(device: *VulkanDevice, value: bool)
{
    device.caps.asyncCompute = value
}

#[Swag.NoDoc]
public func setIndirectFirstInstance(device: *VulkanDevice, value: bool)
{
    device.caps.indirectFirstInstance = value
}

#[Swag.NoDoc]
public func setIndirectCount(device: *VulkanDevice, value: bool)
{
    device.caps.indirectCount = value
}

#[Swag.NoDoc]
public func limitIndirectDraws(device: *VulkanDevice, value: u32)->u32
{
    let previous = device.limits.maxDrawIndirectCount
    device.limits.maxDrawIndirectCount = value
    device.caps.maxIndirectDrawCount = value
    return previous
}

#[Swag.NoDoc]
public func setMeshTaskGroups(device: *VulkanDevice, value: u32)
{
    device.caps.maxMeshTaskGroups = value
}

#[Swag.NoDoc]
public func limitTaskWorkGroups(device: *VulkanDevice, value: u32)->u32
{
    let previous = device.meshLimits.maxTaskWorkGroupTotalCount
    device.meshLimits.maxTaskWorkGroupTotalCount = value
    device.describe()
    return previous
}

#[Swag.NoDoc]
public func setStorageBufferLimit(device: *VulkanDevice, value: u64)
{
    device.caps.maxStorageBufferBytes = value
}

#[Swag.NoDoc]
public func setStorageBufferLimit(device: *CpuDevice, value: u64)
{
    device.caps.maxStorageBufferBytes = value
}

#[Swag.NoDoc]
public func setDispatchGroupLimit(device: *VulkanDevice, x, y: u32)
{
    device.limits.maxComputeWorkGroupCount[0] = x
    device.limits.maxComputeWorkGroupCount[1] = y
}

#[Swag.NoDoc]
public func setAccelerationInstanceLimit(device: *VulkanDevice, value: u64)
{
    device.maxAccelerationInstances = value
}

#[Swag.NoDoc]
public func setParallelEncodingThreshold(device: *VulkanDevice, value: u64)
{
    device.parallelCommands = value
}

#[Swag.NoDoc]
public func measuredMemoryBudget(device: *const VulkanDevice)->bool => device.memoryBudgets

#[Swag.NoDoc]
public func allocationCount(device: *const VulkanDevice)->u64 => device.memory.allocations

#[Swag.NoDoc]
public func setRenderMemoryReserve(device: *VulkanDevice, value: u64)
{
    device.memory.renderReserve = value
}

// Substitutes the command-pool entry point while reproducing a recording error.
#[Swag.NoDoc]
public func exchangeCommandPoolEntry(device: *VulkanDevice, entry: Vulkan.PFN_vkCreateCommandPool)->Vulkan.PFN_vkCreateCommandPool
{
    return device.vkd.exchangeCommandPoolEntry(entry)
}

// Holds the graphics queue at a timeline wait while the test submits more work.
#[Swag.NoDoc]
public func withGatedGraphicsQueue(device: *VulkanDevice, action: func||()) fail
{
    let timeline = Vulkan.VkSemaphoreTypeCreateInfo{semaphoreType: .VK_SEMAPHORE_TYPE_TIMELINE}
    let create = Vulkan.VkSemaphoreCreateInfo{pNext: ref timeline}
    var gate: Vulkan.VkSemaphore
    try Vulkan.check(device.vkd.vkCreateSemaphore(device.device, ref create, null, ref gate), "vkCreateSemaphore (test gate)")
    defer device.vkd.vkDestroySemaphore(device.device, gate, null)
    let queue = device.queues[0].queue
    let wait = Vulkan.VkSemaphoreSubmitInfo{semaphore: gate, value: 1, stageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT}
    let submission = Vulkan.VkSubmitInfo2{waitSemaphoreInfoCount: 1, pWaitSemaphoreInfos: ref wait}
    scope
    {
        Sync.scopedLock(ref device.submitLock)
        try Vulkan.check(device.vkd.vkQueueSubmit2(queue, 1, ref submission, cast(Vulkan.VkFence, 0)), "vkQueueSubmit2 (test gate)")
    }

    action()
    let signal = Vulkan.VkSemaphoreSignalInfo{semaphore: gate, value: 1}
    try Vulkan.check(device.vkd.vkSignalSemaphore(device.device, ref signal), "vkSignalSemaphore (test gate)")
    Sync.scopedLock(ref device.submitLock)
    try Vulkan.check(device.vkd.vkQueueWaitIdle(queue), "vkQueueWaitIdle (test gate)")
}

// Substitutes the queue submission entry point while reproducing a transfer submission error.
#[Swag.NoDoc]
public func exchangeQueueSubmitEntry(device: *VulkanDevice, entry: Vulkan.PFN_vkQueueSubmit2)->Vulkan.PFN_vkQueueSubmit2
{
    return device.vkd.exchangeQueueSubmitEntry(entry)
}

// Substitutes the image creation entry point while reproducing a preparation error.
#[Swag.NoDoc]
public func exchangeImageCreateEntry(device: *VulkanDevice, entry: Vulkan.PFN_vkCreateImage)->Vulkan.PFN_vkCreateImage
{
    return device.vkd.exchangeImageCreateEntry(entry)
}

private impl Vulkan.DeviceTable
{
    mtd exchangeImageCreateEntry(entry: Vulkan.PFN_vkCreateImage)->Vulkan.PFN_vkCreateImage
    {
        let previous = .vkCreateImage
        .vkCreateImage = entry
        return previous
    }

    mtd exchangeCommandPoolEntry(entry: Vulkan.PFN_vkCreateCommandPool)->Vulkan.PFN_vkCreateCommandPool
    {
        let previous = .vkCreateCommandPool
        .vkCreateCommandPool = entry
        return previous
    }

    mtd exchangeQueueSubmitEntry(entry: Vulkan.PFN_vkQueueSubmit2)->Vulkan.PFN_vkQueueSubmit2
    {
        let previous = .vkQueueSubmit2
        .vkQueueSubmit2 = entry
        return previous
    }
}

#[Swag.NoDoc]
public func submitTransferWork(device: *VulkanDevice, work: *Swag.Work, run: func||())
{
    if not device.streamExecutor.isStarted()
    {
        device.streamExecutor.start()
    }

    work.submit(run, executor: ref device.streamExecutor)
}

// Queues work ahead of image jobs, so a test can hold their native destruction.
#[Swag.NoDoc]
public func submitImageWork(device: *VulkanDevice, work: *Swag.Work, run: func||())
{
    work.submit(run, executor: ref device.imageExecutor)
}

#[Swag.NoDoc]
public func shaderSourcePaths(folder: string)->Array!{String} fail
{
    var result: #returntype
    for file in try readShaderFiles(folder)
    {
        result.add(file.path)
    }

    return result
}

#[Swag.NoDoc]
public func waitForShaderSave(device: *VulkanDevice, timeout: Time.Duration)->bool fail
{
    return try device.reload.saved.waitFor(timeout)
}

#[Swag.NoDoc]
public func hasWaitingShaderReload(device: *VulkanDevice)->bool => device.reload.hasWaiting

#[Swag.NoDoc]
public func checkEmbeddedSources(device: *VulkanDevice)->struct {tracked: u64, mismatches: Array!{String}}
{
    let reload = ref device.reload
    Sync.scopedLock(ref reload.lock)
    reload.place()
    var result: #returntype
    for file in reload.embedded where not Utf8.startsWith(file.name, SwagGeneratedFilePrefix)
    {
        result.tracked += 1
        if file.file == Swag.U32.Max or reload.files[file.file].text != file.text
        {
            result.mismatches.add(file.name)
        }
    }

    return result
}
