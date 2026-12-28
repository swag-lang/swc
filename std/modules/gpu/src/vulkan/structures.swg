#global internal

using Core, Core.Math, Vulkan

// The geometries of one build of an acceleration structure, and the primitive count of each.
struct VulkanBuildInput
{
    geometries: Array!{VkAccelerationStructureGeometryKHR}
    ranges:     Array!{VkAccelerationStructureBuildRangeInfoKHR}
    counts:     Array!{u32}
}

// A buffer with an aligned address for one or more acceleration builds.
struct VulkanBuildScratch
{
    raw:     VulkanRawBuffer
    address: u64
}

public struct VulkanProxyRecording
{
    work:        Swag.Work
    profile:     DeviceProfileWork
    sample:      ProxyBuildSample
    pool:        VkCommandPool
    commands:    VkCommandBuffer
    fence:       VkFence
    timestamps:  VkQueryPool
    submittedNs: u64
    submitted:   bool
    warmOnly:    bool
    inputs:      Array!{VulkanBuildInput}
    builds:      Array!{VkAccelerationStructureBuildGeometryInfoKHR}
    scratch:     VulkanBuildScratch
    error:       Swag.Error
    retired:     Array!{VulkanProxyResources}
}

struct VulkanProxyResources
{
    bottom:    AccelerationStructureHandle
    positions: BufferHandle
    indices:   BufferHandle
}

// Owns a private command buffer and its inputs until the driver's first build barrier returns.
// Recording primes the builder without submitting any GPU work.
#[Swag.NoCopy]
struct VulkanAccelerationWarmup
{
    work:      Swag.Work
    pool:      VkCommandPool
    commands:  VkCommandBuffer
    vertices:  BufferHandle
    indices:   BufferHandle
    instances: BufferHandle
    bottom:    AccelerationStructureHandle
    top:       AccelerationStructureHandle
    inputs:    [2] VulkanBuildInput
    builds:    [2] VkAccelerationStructureBuildGeometryInfoKHR
}

// Returns the Vulkan format of the positions an acceleration structure reads.
func structureVertexFormat(format: VertexFormat)->VkFormat
{
    switch format
    {
    case .Float2: return .VK_FORMAT_R32G32_SFLOAT
    case .Float3: return .VK_FORMAT_R32G32B32_SFLOAT
    case .Float4: return .VK_FORMAT_R32G32B32A32_SFLOAT
    default:      return .VK_FORMAT_UNDEFINED
    }
}

impl VulkanProxyRecording
{
    // Keeps the finished geometry and its source buffers until the recording retires.
    public mtd keepGeometry(bottom: AccelerationStructureHandle, positions, indices: BufferHandle)
    {
        .retired.add({bottom, positions, indices})
    }

    // Reports a memory refusal during recording or submission, before the GPU accepted work.
    public mtd const hasRetryableFailure()->bool
    {
        if .work.isPending() or .submitted
        {
            return false
        }

        if .error.value() is ResultError as native
        {
            return native.result == .VK_ERROR_OUT_OF_HOST_MEMORY or native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY
        }

        return false
    }

    public mtd const measurements()->ProxyBuildSample => .sample
}

impl VulkanDevice
{
    public mtd markAccelerationBuilt(handle: AccelerationStructureHandle) fail
    {
        (try .structure(handle)).built = true
    }

    // The device thread snapshots the live handles. Only the worker touches this command pool
    // until recording ends, including the build barrier that can invoke the driver compiler.
    public mtd recordProxyBuilds(handles: [..] const AccelerationStructureHandle, sample: ProxyBuildSample, profile: maybe IDeviceProfile, warmOnly = false)->*VulkanProxyRecording fail
    {
        if not handles.count
        {
            fail Errors.BadParameterError{"a proxy build batch needs at least one acceleration structure"}
        }

        let recording = Memory.new!{VulkanProxyRecording}()
        defer #fail
        {
            recording.profile.finish()
            .releaseProxyRecording(recording)
        }
        recording.sample   = sample
        recording.warmOnly = warmOnly
        if not warmOnly
        {
            recording.profile = profile?.begin("Complete proxy acceleration batch", false) orelse DeviceProfileWork{}
        }

        recording.inputs.reserve(handles.count)
        recording.builds.reserve(handles.count)
        var scratchBytes = 0_u64
        for handle in handles
        {
            let structure = try .structure(handle)
            let bytes     = structure.scratchBytes
            if bytes > Swag.U64.Max - scratchBytes
            {
                fail Errors.BadParameterError{"the proxy batch scratch size cannot be represented"}
            }

            var input = try .buildInput(structure, 0, true)
            if structure.flags.has(.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT_KHR)
            {
                recording.sample.fastBuilds += 1
            }

            if structure.geometries.count == 1 and structure.geometries[0].opaque
            {
                recording.sample.opaqueBuilds += 1
            }

            with var build: VkAccelerationStructureBuildGeometryInfoKHR
            {
                .type                      = .VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR
                .flags                     = structure.flags
                .mode                      = .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
                .dstAccelerationStructure  = structure.structure
                .geometryCount             = cast(u32, input.geometries.count)
                .pGeometries               = input.geometries.buffer
                .scratchData.deviceAddress = scratchBytes
            }

            recording.builds.add(build)
            recording.inputs.add(#move input)
            scratchBytes += bytes
        }

        recording.scratch = try .createBuildScratch(scratchBytes)
        for ref build in recording.builds
        {
            build.scratchData.deviceAddress += recording.scratch.address
        }

        if not .proxyExecutor.isStarted()
        {
            .proxyExecutor.start("Prism Proxy")
        }

        let device = me
        recording.work.submit(func|recording, device, profile|()
        {
            let name = not recording.warmOnly ? "Record and submit proxy acceleration" :
                              (recording.sample.fastBuilds ? "Prewarm fast-build proxy acceleration" : "Prewarm fast-trace proxy acceleration")
            let worker = profile?.begin(name, false) orelse DeviceProfileWork{}
            defer worker.finish()
            catch device.buildProxies(recording, profile) as error
            {
                recording.error.capture(error)
            }
        },
                              executor: ref .proxyExecutor)
        return recording
    }

    mtd buildProxies(recording: *VulkanProxyRecording, profile: maybe IDeviceProfile) fail
    {
        // The calibration batch can hit cold driver compilation. Time its native calls separately.
        let warmOnly = recording.warmOnly
        let stages   = recording.sample.predictedNs == 0 ? profile : null
        let pool     = VkCommandPoolCreateInfo{queueFamilyIndex: .queues[0].family}
        try check(.vkd.vkCreateCommandPool(.device, ref pool, null, ref recording.pool), "vkCreateCommandPool")
        let allocate = VkCommandBufferAllocateInfo{commandPool: recording.pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
        try check(.vkd.vkAllocateCommandBuffers(.device, ref allocate, ref recording.commands), "vkAllocateCommandBuffers")

        let commands = recording.commands
        let begin    = VkCommandBufferBeginInfo{flags: .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT}
        if not warmOnly and .queues[0].timestampMask
        {
            let info = VkQueryPoolCreateInfo{queryType: .VK_QUERY_TYPE_TIMESTAMP, queryCount: 2}
            var pool: VkQueryPool
            if .vkd.vkCreateQueryPool(.device, ref info, null, ref pool) == .VK_SUCCESS
            {
                recording.timestamps = pool
            }
        }

        try check(.vkd.vkBeginCommandBuffer(commands, ref begin), "vkBeginCommandBuffer")
        let timed = recording.timestamps != cast(VkQueryPool, 0)
        if timed
        {
            .vkd.vkCmdResetQueryPool(commands, recording.timestamps, 0, 2)
        }

        let before = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                      srcAccessMask: .VK_ACCESS_2_MEMORY_WRITE_BIT,
                                      dstStageMask: .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
                                      dstAccessMask: .VK_ACCESS_2_SHADER_READ_BIT}
        var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref before}
        .vkd.vkCmdPipelineBarrier2(commands, ref dependency)

        // The builds share a command and use disjoint scratch ranges.
        var ranges: Array!{maybe *const VkAccelerationStructureBuildRangeInfoKHR}
        for ref input in recording.inputs
        {
            ranges.add(input.ranges.buffer)
        }

        if timed
        {
            .vkd.vkCmdWriteTimestamp2(commands, .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, recording.timestamps, 0)
        }

        scope
        {
            let name  = warmOnly ? "Encode proxy warmup build" : "Encode proxy acceleration builds"
            let stage = stages?.begin(name, false) orelse DeviceProfileWork{}
            defer stage.finish()
            .vkd.vkCmdBuildAccelerationStructuresKHR!(commands, cast(u32, recording.builds.count), recording.builds.buffer, ranges.buffer)
        }

        let after = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
                                     srcAccessMask: .VK_ACCESS_2_ACCELERATION_STRUCTURE_WRITE_BIT_KHR,
                                     dstStageMask: .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                     dstAccessMask: .VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR}
        dependency.pMemoryBarriers = ref after
        scope
        {
            let name  = warmOnly ? "Encode proxy warmup barrier" : "Encode proxy acceleration barrier"
            let stage = stages?.begin(name, false) orelse DeviceProfileWork{}
            defer stage.finish()
            .vkd.vkCmdPipelineBarrier2(commands, ref dependency)
        }

        if timed
        {
            .vkd.vkCmdWriteTimestamp2(commands, .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, recording.timestamps, 1)
        }

        scope
        {
            let name  = warmOnly ? "End proxy warmup command buffer" : "End proxy command buffer"
            let stage = stages?.begin(name, false) orelse DeviceProfileWork{}
            defer stage.finish()
            try check(.vkd.vkEndCommandBuffer(commands), "vkEndCommandBuffer")
        }

        if warmOnly
        {
            return
        }

        let fence: VkFenceCreateInfo = {}
        try check(.vkd.vkCreateFence(.device, ref fence, null, ref recording.fence), "vkCreateFence")
        scope
        {
            let stage = stages?.begin("Submit proxy command buffer", false) orelse DeviceProfileWork{}
            defer stage.finish()
            try .submitPrivateGraphics(commands, recording.fence)
            recording.submittedNs = deviceProfileNow()
            recording.submitted   = true
        }
    }

    mtd proxyFenceStatus(fence: VkFence)->VkResult
    {
        let status = .vkd.vkGetFenceStatus(.device, fence)
        .observeStatus(status, "vkGetFenceStatus")
        return status
    }

    public mtd proxyRecordingComplete(recording: *VulkanProxyRecording)->bool fail
    {
        if recording.work.isPending()
        {
            return false
        }

        defer #fail recording.profile.finish()
        try recording.error.raise()

        let status = .proxyFenceStatus(recording.fence)
        if status == .VK_NOT_READY
        {
            return false
        }

        try check(status, "vkGetFenceStatus")
        .measureProxyBatch(recording)
        recording.profile.finish(proxyBatch: recording.sample)
        return true
    }

    mtd measureProxyBatch(recording: *VulkanProxyRecording)
    {
        if recording.timestamps != cast(VkQueryPool, 0)
        {
            var times: [2] u64
            let result = .vkd.vkGetQueryPoolResults(.device, recording.timestamps, 0, 2, #sizeof(times), ref times[0], #sizeof(u64), .VK_QUERY_RESULT_64_BIT)
            if result == .VK_SUCCESS
            {
                let mask  = .queues[0].timestampMask
                let start = times[0] & mask
                let end   = times[1] & mask
                let ticks = end >= start ? end - start : mask - start + end + 1
                recording.sample.elapsedNs = cast(f64, Math.max(ticks, 1)) * .timestampPeriod
                recording.sample.gpuTimed  = true
                return
            }
        }

        // A queue without timestamps still gives an upper bound after submission, without
        // charging the driver compilation and recording that may precede the submission.
        recording.sample.elapsedNs = cast(f64, Math.max(deviceProfileNow() - recording.submittedNs, 1))
    }

    public mtd releaseProxyRecording(recording: *VulkanProxyRecording, completed = false)
    {
        if not completed
        {
            recording.work.wait()
            if recording.submitted
            {
                .observeStatus(.vkd.vkWaitForFences(.device, 1, ref recording.fence, VK_TRUE, Swag.U64.Max), "vkWaitForFences")
            }
        }

        .vkd.vkDestroyQueryPool(.device, recording.timestamps, null)
        .vkd.vkDestroyFence(.device, recording.fence, null)
        .vkd.vkDestroyCommandPool(.device, recording.pool, null)
        .destroyBuildScratch(recording.scratch)
        Memory.delete(recording)
    }

    // Collects batches abandoned when a renderer unloads a scene. The native objects and their
    // handles stay live until the worker and any GPU work that it submitted have finished.
    mtd collectRetiredProxyRecordings(all: bool)
    {
        var index = 0_u64
        while index < .retiredProxyRecordings.count
        {
            let recording = .retiredProxyRecordings[index]
            if not all and
               (recording.work.isPending() or
                (recording.submitted and .proxyFenceStatus(recording.fence) != .VK_SUCCESS))
            {
                index += 1
                continue
            }

            let device: IDevice = me
            for resources in recording.retired
            {
                device.destroyAccelerationStructure(resources.bottom)
                device.destroyBuffer(resources.positions)
                device.destroyBuffer(resources.indices)
            }

            .releaseProxyRecording(recording, true)
            .retiredProxyRecordings.removeAt(index)
        }
    }

    mtd submitPrivateGraphics(buffer: VkCommandBuffer, fence: VkFence) fail
    {
        let commands = VkCommandBufferSubmitInfo{commandBuffer: buffer}
        let submit   = VkSubmitInfo2{commandBufferInfoCount: 1, pCommandBufferInfos: ref commands}
        Sync.scopedLock(ref .submitLock)
        let status = .vkd.vkQueueSubmit2(.queues[0].queue, 1, ref submit, fence)
        if status == .VK_ERROR_DEVICE_LOST
        {
            .reportLoss("vkQueueSubmit2 (acceleration)", 0, 0)
        }

        try check(status, "vkQueueSubmit2")
    }

    // Prime the streamed bottom-level builder after the presenter has drawn a frame. The
    // recording goes on the same executor as real proxies and retires without GPU submission.
    public mtd prepareStreamedProxyWarmup(preferFastBuild: bool, profile: maybe IDeviceProfile) fail
        where ends .retiredProxyRecordings
    {
        if not .warmAcceleration or
           not .rayQuery or
           .proxyExecutor.isStarted() or
           .proxyWarmupAttempted
        {
            return
        }

        .proxyWarmupAttempted = true
        let device: IDevice = me
        let triangle        = try .createWarmupTriangle(preferFastBuild)
        defer #fail
        {
            device.destroyAccelerationStructure(triangle.bottom)
            device.destroyBuffer(triangle.positions)
            device.destroyBuffer(triangle.indices)
        }

        let recording = try .recordProxyBuilds([triangle.bottom], {}, profile, warmOnly: true)
        recording.retired.add(triangle)
        .retiredProxyRecordings.add(recording)
    }

    mtd createWarmupTriangle(preferFastBuild: bool)->VulkanProxyResources fail
    {
        let device:   IDevice = me
        let vertices: [9] f32 = [0, 0, 0, 1, 0, 0, 0, 1, 0]
        let bytes             = Swag.makeSlice(cast([*] const u8, ref vertices[0]), #sizeof(vertices))
        let positions         = try device.createBuffer({size: bytes.count, usage: .AccelerationInput, memory: .Upload}, bytes)
        defer #fail device.destroyBuffer(positions)

        let indices: [3] u32 = [0, 1, 2]
        let indexBytes       = Swag.makeSlice(cast([*] const u8, ref indices[0]), #sizeof(indices))
        let indexBuffer      = try device.createBuffer({size: indexBytes.count, usage: .AccelerationInput, memory: .Upload}, indexBytes)
        defer #fail device.destroyBuffer(indexBuffer)

        let geometries: [1] AccelerationGeometry = [{vertexBuffer: positions, vertexCount: 3, indexBuffer: indexBuffer, indexCount: 3}]
        let bottom = try .createStructure({level: .Bottom, geometries: geometries, preferFastBuild: preferFastBuild})
        return {bottom, positions, indexBuffer}
    }

    // Starts the driver's first BLAS and TLAS recording away from the render thread.
    public mtd prepareAccelerationWarmup(observer: maybe IPipelineObserver, preferFastBuild = false, topOnly = false) fail
    {
        if not .warmAcceleration or
           .accelerationWarmup or
           (.accelerationWarmupStarted and (topOnly or .accelerationWarmupBottoms)) or
           not .rayQuery or
           not Swag.workerCount()
        {
            return
        }

        .accelerationWarmupStarted = true
        .accelerationWarmupBottoms = not topOnly
        let warmup = Memory.new!{VulkanAccelerationWarmup}()
        .accelerationWarmup = warmup
        defer #fail .releaseAccelerationWarmup()

        let device: IDevice = me
        let triangle        = try .createWarmupTriangle(preferFastBuild)
        warmup.vertices = triangle.positions
        warmup.indices  = triangle.indices
        warmup.bottom   = triangle.bottom

        let instance  = AccelerationInstance.from(Matrix4x4.createTranslation({}), device.accelerationStructureAddress(warmup.bottom))
        let placement = Swag.makeSlice(cast([*] const u8, ref instance), #sizeof(instance))
        warmup.instances = try device.createBuffer({size: placement.count, usage: .AccelerationInput, memory: .Upload}, placement)
        warmup.top       = try .createStructure({level: .Top, instanceBuffer: warmup.instances, maxInstances: 1, preferFastBuild: true})

        // Snapshot the build inputs before queueing work. The recording thread only reads the
        // private command pool, these snapshots and the device's immutable Vulkan entry points.
        for handle, index in [warmup.bottom, warmup.top]
        {
            let structure = try .structure(handle)
            try .ensureBuildScratch(structure)
            warmup.inputs[index] = try .buildInput(structure, 0, true)
            let input = ref warmup.inputs[index]
            with ref warmup.builds[index]
            {
                .type                      = index == 0 ? VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR : .VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR
                .flags                     = structure.flags
                .mode                      = .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
                .dstAccelerationStructure  = structure.structure
                .geometryCount             = cast(u32, input.geometries.count)
                .pGeometries               = input.geometries.buffer
                .scratchData.deviceAddress = structure.scratch.address
            }
        }

        var pool = VkCommandPoolCreateInfo{queueFamilyIndex: .queues[0].family}
        try check(.vkd.vkCreateCommandPool(.device, ref pool, null, ref warmup.pool), "vkCreateCommandPool")
        var allocate = VkCommandBufferAllocateInfo{commandPool: warmup.pool, level: .VK_COMMAND_BUFFER_LEVEL_PRIMARY, commandBufferCount: 1}
        try check(.vkd.vkAllocateCommandBuffers(.device, ref allocate, ref warmup.commands), "vkAllocateCommandBuffers")

        let vkd = ref .vkd
        warmup.work.submit(func|warmup, vkd, observer, topOnly|()
        {
            let started  = observer?.begin("Ray tracing acceleration structures", false) orelse 0
            var recorded = false
            defer observer?.finish(started, recorded)

            var begin: VkCommandBufferBeginInfo
            if vkd.vkBeginCommandBuffer(warmup.commands, ref begin) != .VK_SUCCESS
            {
                return
            }

            var barrier = VkMemoryBarrier2{srcStageMask: .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
                                           srcAccessMask: .VK_ACCESS_2_ACCELERATION_STRUCTURE_WRITE_BIT_KHR,
                                           dstStageMask: .VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR,
                                           dstAccessMask: .VK_ACCESS_2_ACCELERATION_STRUCTURE_READ_BIT_KHR}
            var dependency = VkDependencyInfo{memoryBarrierCount: 1, pMemoryBarriers: ref barrier}
            let first      = topOnly ? 1_u32 : 0_u32
            for index in first until 2
            {
                let ranges: [1] maybe *const VkAccelerationStructureBuildRangeInfoKHR = [warmup.inputs[index].ranges.buffer]
                vkd.vkCmdBuildAccelerationStructuresKHR!(warmup.commands, 1, ref warmup.builds[index], ranges.buffer)
                vkd.vkCmdPipelineBarrier2(warmup.commands, ref dependency)
            }

            recorded = vkd.vkEndCommandBuffer(warmup.commands) == .VK_SUCCESS
        })
    }

    // Lets an interactive frame use the software hierarchy until hardware recording is ready.
    public mtd accelerationReady()->bool
    {
        if not .accelerationWarmup
        {
            return true
        }

        if .accelerationWarmup.work.isPending()
        {
            return false
        }

        .releaseAccelerationWarmup()
        return true
    }

    mtd releaseAccelerationWarmup()
    {
        let warmup = .accelerationWarmup
        if not warmup
        {
            return
        }

        warmup.work.wait()
        .vkd.vkDestroyCommandPool(.device, warmup.pool, null)
        let device: IDevice = me
        device.destroyAccelerationStructure(warmup.top)
        device.destroyAccelerationStructure(warmup.bottom)
        device.destroyBuffer(warmup.instances)
        device.destroyBuffer(warmup.indices)
        device.destroyBuffer(warmup.vertices)
        .accelerationWarmup = null
        Memory.delete(warmup)
    }

    mtd structure(handle: AccelerationStructureHandle)->*VulkanStructure fail
    {
        if let record = findResource(ref .structures, handle.id)
        {
            return record
        }

        fail Errors.BadParameterError{"the acceleration structure handle names no structure of this device"}
    }

    // Returns the device address of `offset` bytes into a buffer created with `AccelerationInput`.
    mtd inputAddress(handle: BufferHandle, offset: u64)->u64 fail
    {
        let buffer = try .buffer(handle)
        if not buffer.usage.has(.AccelerationInput) or offset >= buffer.size
        {
            fail Errors.BadParameterError{"an acceleration structure reads a buffer without the usage AccelerationInput, or past its end"}
        }

        return buffer.address + offset
    }

    // Describes the geometries of `structure` for a build of `instanceCount` instances, zero for
    // the most a top level holds; with `addresses`, the buffers are read where they are now.
    mtd buildInput(structure: *const VulkanStructure, instanceCount: u32, addresses: bool)->VulkanBuildInput fail
    {
        var result: VulkanBuildInput
        if structure.level == .Top
        {
            let count = instanceCount ? instanceCount : structure.maxInstances
            if count > structure.maxInstances
            {
                fail Errors.BadParameterError{"a build of a top level holds more instances than the structure was created for"}
            }

            var geometry = VkAccelerationStructureGeometryKHR{geometryType: .VK_GEOMETRY_TYPE_INSTANCES_KHR}
            geometry.geometry.instances = VkAccelerationStructureGeometryInstancesDataKHR{}
            if addresses
            {
                geometry.geometry.instances.data.deviceAddress = try .inputAddress(structure.instanceBuffer, structure.instanceOffset)
            }

            result.geometries.add(geometry)
            result.ranges.add(VkAccelerationStructureBuildRangeInfoKHR{primitiveCount: count})
            result.counts.add(count)
            return result
        }

        for part in structure.geometries
        {
            let triangles = part.indexBuffer.isValid() ? part.indexCount / 3 : part.vertexCount / 3
            with var data: VkAccelerationStructureGeometryTrianglesDataKHR
            {
                .vertexFormat = structureVertexFormat(part.vertexFormat)
                .vertexStride = part.vertexStride
                .maxVertex    = part.vertexCount ? part.vertexCount - 1 : 0
                .indexType    = part.indexBuffer.isValid() ? (part.indexFormat == .U16 ? .VK_INDEX_TYPE_UINT16 : .VK_INDEX_TYPE_UINT32) : .VK_INDEX_TYPE_NONE_KHR
            }

            if addresses
            {
                data.vertexData.deviceAddress = try .inputAddress(part.vertexBuffer, part.vertexOffset)
                if part.indexBuffer.isValid()
                {
                    data.indexData.deviceAddress = try .inputAddress(part.indexBuffer, part.indexOffset)
                }
            }

            var geometry = VkAccelerationStructureGeometryKHR{geometryType: .VK_GEOMETRY_TYPE_TRIANGLES_KHR}
            geometry.geometry.triangles = data
            if part.opaque
            {
                geometry.flags = .VK_GEOMETRY_OPAQUE_BIT_KHR
            }

            result.geometries.add(geometry)
            result.ranges.add(VkAccelerationStructureBuildRangeInfoKHR{primitiveCount: triangles})
            result.counts.add(triangles)
        }

        return result
    }

    // Creates an acceleration structure and its storage. The build obtains scratch when recorded.
    mtd createStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail
    {
        if not .rayQuery
        {
            fail Swag.SystemError{"the Vulkan device has no ray queries"}
        }

        var structure: VulkanStructure
        defer #fail .destroyStructureNow(ref structure)
        structure.level       = desc.level
        structure.allowUpdate = desc.allowUpdate
        structure.state       = .AccelerationRead
        if desc.level == .Top
        {
            if not desc.maxInstances or desc.instanceOffset % 16
            {
                fail Errors.BadParameterError{"a top level holds at least one instance, from an offset that is a multiple of 16"}
            }

            if desc.maxInstances > .maxAccelerationInstances
            {
                fail Errors.BadParameterError{"the top-level instance capacity exceeds the Vulkan device limit"}
            }

            discard try .inputAddress(desc.instanceBuffer, desc.instanceOffset)
            structure.instanceBuffer = desc.instanceBuffer
            structure.instanceOffset = desc.instanceOffset
            structure.maxInstances   = desc.maxInstances
        }
        else
        {
            if not desc.geometries.count
            {
                fail Errors.BadParameterError{"a bottom level holds at least one geometry"}
            }

            for part in desc.geometries
            {
                let format = structureVertexFormat(part.vertexFormat)
                if format == .VK_FORMAT_UNDEFINED
                {
                    fail Errors.BadParameterError{"acceleration structures require floating-point positions"}
                }

                var properties: VkFormatProperties
                .vki.vkGetPhysicalDeviceFormatProperties(.physical, format, ref properties)
                if not (properties.bufferFeatures & .VK_FORMAT_FEATURE_ACCELERATION_STRUCTURE_VERTEX_BUFFER_BIT_KHR)
                {
                    fail Errors.BadParameterError{"the Vulkan device does not build acceleration structures from positions of this format"}
                }

                discard try .inputAddress(part.vertexBuffer, part.vertexOffset)
                if part.indexBuffer.isValid()
                {
                    discard try .inputAddress(part.indexBuffer, part.indexOffset)
                }
            }

            structure.geometries.add(desc.geometries)
        }

        var flags = desc.preferFastBuild ? VkBuildAccelerationStructureFlagBitsKHR.VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_BUILD_BIT_KHR : .VK_BUILD_ACCELERATION_STRUCTURE_PREFER_FAST_TRACE_BIT_KHR
        if desc.allowUpdate
        {
            flags |= .VK_BUILD_ACCELERATION_STRUCTURE_ALLOW_UPDATE_BIT_KHR
        }

        structure.flags = flags
        let input = try .buildInput(ref structure, 0, false)
        let type  = desc.level == .Top ? VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR : .VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR
        with var info: VkAccelerationStructureBuildGeometryInfoKHR
        {
            .type          = type
            .flags         = flags
            .mode          = .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
            .geometryCount = cast(u32, input.geometries.count)
            .pGeometries   = input.geometries.buffer
        }

        var sizes: VkAccelerationStructureBuildSizesInfoKHR
        .vkd.vkGetAccelerationStructureBuildSizesKHR!(.device, .VK_ACCELERATION_STRUCTURE_BUILD_TYPE_DEVICE_KHR, ref info, input.counts.buffer, ref sizes)

        // Ray queries also read the bottom levels referenced by the top, without their handles.
        // Both levels are traversed on graphics and compute, synchronized through the top.
        let families = .graphicsComputeFamilies()
        structure.concurrent = families[0] != families[1]
        let storage = try .createRawBuffer(sizes.accelerationStructureSize, .VK_BUFFER_USAGE_ACCELERATION_STRUCTURE_STORAGE_BIT_KHR | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Device, concurrentRead: structure.concurrent)
        structure.buffer      = storage.buffer
        structure.allocation  = storage.allocation
        structure.storageSize = sizes.accelerationStructureSize

        let required = Math.max(Math.max(sizes.buildScratchSize, desc.allowUpdate ? sizes.updateScratchSize : 0), 1)
        let mask     = .scratchAlignment - 1
        if required > Swag.U64.Max - mask
        {
            fail Errors.BadParameterError{"the acceleration build scratch size cannot be represented"}
        }

        structure.scratchBytes = (required + mask) & ~mask
        var createInfo = VkAccelerationStructureCreateInfoKHR{buffer: storage.buffer, size: sizes.accelerationStructureSize, type: type}
        try check(.vkd.vkCreateAccelerationStructureKHR!(.device, ref createInfo, null, ref structure.structure), "vkCreateAccelerationStructureKHR")
        var addressInfo = VkAccelerationStructureDeviceAddressInfoKHR{accelerationStructure: structure.structure}
        structure.address = .vkd.vkGetAccelerationStructureDeviceAddressKHR!(.device, ref addressInfo)
        structure.live    = true

        let id = try allocate(ref .structures, ref .freeStructures)
        structure.handleId = id
        .structures[resourceSlot(id) - 1] = #move structure
        return {id}
    }

    // Creates scratch with space to align the base. Each requested range is already aligned.
    private mtd createBuildScratch(bytes: u64)->VulkanBuildScratch fail
    {
        let mask = .scratchAlignment - 1
        let raw  = try .createRawBuffer(bytes + mask, .VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | .VK_BUFFER_USAGE_SHADER_DEVICE_ADDRESS_BIT, .Device)
        var info = VkBufferDeviceAddressInfo{buffer: raw.buffer}
        let base = .vkd.vkGetBufferDeviceAddress(.device, ref info)
        return {raw, (base + mask) & ~mask}
    }

    // Ordinary builds retain scratch for subsequent builds and updates. Reserve it on the device
    // thread before encoding can run in parallel.
    mtd ensureBuildScratch(structure: *VulkanStructure) fail
    {
        if structure.scratch.raw.buffer == cast(VkBuffer, 0)
        {
            structure.scratch = try .createBuildScratch(structure.scratchBytes)
        }
    }

    private mtd destroyBuildScratch(scratch: VulkanBuildScratch)
    {
        .vkd.vkDestroyBuffer(.device, scratch.raw.buffer, null)
        .memory.free(scratch.raw.allocation)
    }

    // Destroys the objects of a structure that was never handed out.
    mtd destroyStructureNow(structure: *VulkanStructure)
    {
        if structure.structure != cast(VkAccelerationStructureKHR, 0)
        {
            .vkd.vkDestroyAccelerationStructureKHR!(.device, structure.structure, null)
        }

        .vkd.vkDestroyBuffer(.device, structure.buffer, null)
        .memory.free(structure.allocation)
        .destroyBuildScratch(structure.scratch)
    }

    // Queues the objects of a structure for destruction once the GPU no longer uses them.
    mtd destroyStructure(handle: AccelerationStructureHandle)
    {
        let owned   = catch .structure(handle)
        {
            return
        }
        var garbage = VulkanGarbage{structure: owned.structure}
        garbage.buffers.add(owned.buffer)
        garbage.allocations.add(owned.allocation)
        if owned.scratch.raw.buffer != cast(VkBuffer, 0)
        {
            garbage.buffers.add(owned.scratch.raw.buffer)
            garbage.allocations.add(owned.scratch.raw.allocation)
        }

        .discardLater(#move garbage)
        deref owned = {}
        .freeStructures.add(resourceSlot(handle.id))
    }
}

impl VulkanEncoder
{
    // Records the build or the update of an acceleration structure. The list moved what the build
    // reads and writes, and [[Gpu.VulkanDevice.recordList]] checked and marked the build.
    mtd buildStructure(command: Command) fail
    {
        let device    = .device
        let structure = try device.structure(command.structure)
        let update    = command.keep
        let input     = try device.buildInput(structure, command.count, true)
        let type      = structure.level == .Top ? VkAccelerationStructureTypeKHR.VK_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL_KHR : .VK_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL_KHR
        with var info: VkAccelerationStructureBuildGeometryInfoKHR
        {
            .type                     = type
            .flags                    = structure.flags
            .mode                     = update ? .VK_BUILD_ACCELERATION_STRUCTURE_MODE_UPDATE_KHR : .VK_BUILD_ACCELERATION_STRUCTURE_MODE_BUILD_KHR
            .srcAccelerationStructure = update ? structure.structure : cast(VkAccelerationStructureKHR, 0)
            .dstAccelerationStructure = structure.structure
            .geometryCount            = cast(u32, input.geometries.count)
            .pGeometries              = input.geometries.buffer
        }

        info.scratchData.deviceAddress = structure.scratch.address
        let ranges: [1] maybe *const VkAccelerationStructureBuildRangeInfoKHR = [input.ranges.buffer]
        device.vkd.vkCmdBuildAccelerationStructuresKHR!(.commands, 1, ref info, ranges.buffer)
    }
}
