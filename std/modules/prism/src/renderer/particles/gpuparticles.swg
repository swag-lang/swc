#global public

using Core, Core.Math

// Owns a fixed-capacity sprite simulation on a compute-capable Vulkan device.
//
// Keep the device alive until the system is released, and use it from the device's submission
// thread. The same system can be borrowed by several [[Prism.RenderView]] draws. Submit a step
// once for the simulation, before drawing those views.
#[Swag.Opaque, Swag.NoCopy]
struct GpuParticleSystem
{
    internal
    {
        device:      maybe *VulkanDevice
        lists:       [2] GpuParticleList
        active:      u32
        capacity:    u32
        bounds:      Bounds
        initialized: bool
    }

    private
    {
        reset:    PipelineHandle
        pipeline: PipelineHandle
        frames:   FrameRing
        uploads:  [FrameRing.MaxFramesInFlight] GpuParticleBuffer
    }
}

impl GpuParticleSystem
{
    // Reports whether the device can simulate and draw GPU sprites.
    //
    // Each view additionally needs ordered alpha capture at its internal resolution. See
    // [[Prism.RenderView.gpuParticles]] for the composition requirements.
    func isSupported(device: IDevice)->bool
    {
        let features = device.features()
        return device is VulkanDevice and features.storageBuffers and features.indirect and
               features.maxPushConstantBytes >= #sizeof(Shading.GpuParticleStep) and
               features.maxStorageBufferBytes >= #sizeof(Shading.GpuParticleState) and
               AlphaResources.supports(features, 1, 1)
    }

    // Allocates a system for up to `capacity` sprites, between 1 and 65,536 inclusive.
    //
    // Fails if the device lacks GPU sprite support, a buffer would exceed its storage limit,
    // or the pipeline or device storage cannot be created.
    func create(device: IDevice, capacity: u32)->GpuParticleSystem fail
    {
        if not capacity or capacity > ParticleSprite.MaxPerView
        {
            fail Errors.BadParameterError{"a GPU particle system needs a capacity between 1 and 65536"}
        }

        let bytes = cast(u64, capacity) * #sizeof(Shading.GpuParticleState)
        if not isSupported(device) or bytes > device.features().maxStorageBufferBytes
        {
            fail Errors.BadParameterError{"the device cannot support this GPU particle capacity"}
        }

        var result: GpuParticleSystem
        if device is VulkanDevice as vulkan
        {
            result.device = vulkan
        }

        result.capacity = capacity
        result.frames   = FrameRing.create()
        for ref list in result.lists
        {
            list.records = try GpuParticleBuffer.create(device, bytes, .Device)
            list.counts  = try GpuParticleBuffer.create(device, Shading.GpuParticleControlWords * #sizeof(u32),
                                                       .Device, .Storage | .Indirect)
        }

        result.reset    = try gpuParticlePipeline(device, GpuParticleResetSource, "particle-pool-reset", #sizeof(Shading.GpuParticleReset))
        result.pipeline = try gpuParticlePipeline(device, GpuParticleStepSource, "particle-simulation", #sizeof(Shading.GpuParticleStep))
        return #move result
    }

    // Enqueues a simulation step with a batch of new sprites, sampled wind and acceleration.
    //
    // The step ages resident sprites and reclaims those that expire before admitting spawns.
    // The GPU admits the first new sprites that fit, in batch order. Sprites whose lifetime
    // ends within the step are skipped. Pass zero seconds to emit without aging.
    // The caller uploads the spawn batch and may reuse its slice when this call returns.
    // The simulation state stays on the device. Spawn upload slots may wait for a previous use
    // when the device falls behind.
    //
    // Time is in seconds, drag is the response to air velocity per second, and acceleration
    // is in meters per second squared. Use the same render-world origin for the spawns and
    // the wind sample. Fails if the step or any spawn is invalid, the batch exceeds capacity,
    // the system is released, or recording or submission fails.
    mtd advance(seconds: f32, wind: WindSample, drag: f32, acceleration: Vector3,
                spawns: [..] const ParticleSpawn = []) fail
    {
        if not .device or spawns.count > .capacity
        {
            fail Errors.BadParameterError{"the GPU particle system needs a live device and a spawn batch within its capacity"}
        }

        try validateParticleStep(seconds, drag, acceleration)
        var spawnCount = 0_u64
        for ref spawn in spawns
        {
            discard try spawn.finalRadius()
            if spawn.lifetime > seconds
            {
                spawnCount += 1
            }
        }

        if not spawnCount and (not .initialized or seconds == 0)
        {
            return
        }

        let device: IDevice = .device
        var upload: Descriptor
        if spawnCount
        {
            let slot    = try .frames.begin(device)
            let staging = ref .uploads[slot]
            let size    = spawnCount * #sizeof(Shading.GpuParticleState)
            if staging.size < size
            {
                let count = Math.min(cast(u64, .capacity), Math.max(256_u64, 1_u64 << (64 - Math.leadingZeros(spawnCount - 1))))
                let grown = try GpuParticleBuffer.create(device, count * #sizeof(Shading.GpuParticleState), .Upload)
                staging.release(device)
                deref staging = grown
            }

            let bytes   = try device.mapBuffer(staging.buffer)
            let records = cast([*] Shading.GpuParticleState, bytes.buffer)
            var index = 0_u64
            for ref spawn in spawns where spawn.lifetime > seconds
            {
                let sprite   = ref spawn.sprite
                let velocity = spawn.velocity
                records[index] = {[sprite.position.x, sprite.position.y, sprite.position.z, sprite.radius],
                                  [sprite.color.x, sprite.color.y, sprite.color.z, sprite.color.w],
                                  [sprite.emission, sprite.softDistance, sprite.radius * spawn.radiusScale, spawn.lifetime],
                                  [velocity.x, velocity.y, velocity.z, 0]}
                index += 1
            }

            try device.flushBuffer(staging.buffer, 0, size)
            upload = staging.descriptor
        }

        let next   = 1 - .active
        let input  = ref .lists[.active]
        let output = ref .lists[next]
        let sample = deref cast(*const Shading.WindSample, cast(*const void, ref wind))
        var push   = Shading.GpuParticleStep{sample, [acceleration.x, acceleration.y, acceleration.z, 0],
                                            seconds, Math.min(drag * seconds, 1), .capacity,
                                            input.records.descriptor.index, input.counts.descriptor.index,
                                            output.records.descriptor.index, output.counts.descriptor.index}
        var commands: CommandList
        commands.barriers([Barrier.ofBuffer(output.records.buffer, .AnyRead, .ShaderWrite),
                           Barrier.ofBuffer(output.counts.buffer, .AnyRead, .ShaderWrite)])
        commands.setPipeline(.reset)
        commands.setPushConstants(Shading.GpuParticleReset{push.outputCounts})
        commands.dispatch(1)
        let countsWritten = Barrier.ofBuffer(output.counts.buffer, .ShaderWrite, .ShaderWrite)
        commands.barrier(countsWritten)

        commands.setPipeline(.pipeline)
        if .initialized
        {
            commands.setPushConstants(push)
            commands.dispatchIndirect(input.counts.buffer, GpuParticleDispatchOffset)
        }

        if spawnCount
        {
            if .initialized
            {
                commands.barriers([Barrier.ofBuffer(output.records.buffer, .ShaderWrite, .ShaderWrite), countsWritten])
            }

            push.input      = upload.index
            push.spawnCount = cast(u32, spawnCount)
            commands.setPushConstants(push)
            let group = Shading.GpuParticleGroup
            commands.dispatch((push.spawnCount + group - 1) / group)
        }

        commands.barriers([Barrier.ofBuffer(output.records.buffer, .ShaderWrite, .AnyRead),
                           Barrier.ofBuffer(output.counts.buffer, .ShaderWrite, .AnyRead)])
        let ticket = try device.submit({lists: [ref commands]})
        if spawnCount
        {
            .frames.track(ticket)
        }

        .active      = next
        .initialized = true
    }

    // Sets a conservative render-world box for this effect. An empty box uses the full view.
    //
    // Include the complete sprite billboards, including growth and motion through the next draw.
    // The box is shared by every camera and is used to cull the effect and crop alpha work.
    // A nonempty box with unordered or nonfinite corners fails.
    mtd setBounds(bounds: Bounds) fail
    {
        if bounds.isEmpty()
        {
            .bounds = {}
            return
        }

        for point in [bounds.min, bounds.max]
        {
            if not (Math.isFinite(point.x) and Math.isFinite(point.y) and Math.isFinite(point.z))
            {
                fail Errors.BadParameterError{"GPU particle bounds need finite corners"}
            }
        }

        if bounds.min.y > bounds.max.y or bounds.min.z > bounds.max.z
        {
            fail Errors.BadParameterError{"GPU particle bounds need ordered corners"}
        }

        .bounds = bounds
    }

    // Discards the sprites for subsequent draws and steps. Already submitted views can finish.
    mtd clear()
    {
        .initialized = false
    }

    // Releases the storage and pipeline while the device is live, also done at scope exit.
    mtd release() => .opDrop()

    mtd opDrop()
    {
        if .device
        {
            let device: IDevice = .device
            catch .frames.waitIdle(device)
            for ref upload in .uploads
            {
                upload.release(device)
            }

            for ref list in .lists
            {
                list.records.release(device)
                list.counts.release(device)
            }

            device.destroyPipeline(.pipeline)
            device.destroyPipeline(.reset)
            .device      = null
            .capacity    = 0
            .initialized = false
        }
    }

    internal mtd const validateDevice(device: IDevice) fail
    {
        if device is VulkanDevice as vulkan where vulkan == .device
        {
            return
        }

        fail Errors.BadParameterError{"GPU particles require the same live device as the renderer"}
    }
}

internal struct GpuParticleList
{
    records: GpuParticleBuffer
    counts:  GpuParticleBuffer
}

internal struct GpuParticleBuffer
{
    buffer:     BufferHandle
    descriptor: Descriptor
    size:       u64
}

internal impl GpuParticleBuffer
{
    func create(device: IDevice, size: u64, memory: MemoryKind, usage: BufferUsage = .Storage)->GpuParticleBuffer fail
    {
        let buffer = try device.createBuffer({size, usage, memory}, [])
        defer #fail device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        return {buffer, descriptor, size}
    }

    mtd release(device: IDevice)
    {
        if .buffer.isValid()
        {
            device.destroyDescriptor(.descriptor)
            device.destroyBuffer(.buffer)
            deref me = {}
        }
    }
}

#assert(#sizeof(WindSample) == #sizeof(Shading.WindSample))
#assert(#sizeof(Shading.GpuParticleState) == 64)
#assert(#sizeof(ParticleRecord) == #sizeof(Shading.ParticleRecord))

internal const GpuParticleWindSource = #run swagFile("windfield.swg", #include("../shaders/windfield.swg"))
internal const ParticleRecordSource  = #run swagFile("particlerecord.swg", #include("shaders/particlerecord.swg"))
internal const GpuParticleSource     = #run swagFile("gpuparticles.swg", #include("shaders/gpuparticles.swg"))
internal const GpuParticleDispatchOffset = cast(u64, Shading.GpuParticleDispatchWord) * #sizeof(u32)
private const GpuParticleResetSource = #run kept(swagStage("resetGpuParticlePool", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))
private const GpuParticleStepSource  = #run kept(swagStage("stepGpuParticles", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))

internal func gpuParticlePipeline(device: IDevice, source, name: string, pushBytes: u32)->PipelineHandle fail
{
    // The current Vulkan stage loader recognizes Swag in either shader slot.
    return try device.createComputePipeline({shaders: {swagCompute: source, glslCompute: source, name: name}, pushConstantBytes: pushBytes})
}
