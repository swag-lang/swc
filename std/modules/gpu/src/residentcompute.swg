#global public

using Core

private var g_ResidentGeneration: Swag.AtomicValue!{u64}

// Names typed storage owned by one open [[Gpu.ResidentCompute]] recorder.
// Closing the recorder invalidates every token it created.
#[Swag.Opaque]
struct ResidentBuffer!{T}
{
    generation: u64
    slot:       u32
    count:      u32
}

// Names a storage mip or a range of its layers on an open [[Gpu.ResidentCompute]] recorder.
// The recorder owns the descriptor. The caller keeps its texture alive through close.
#[Swag.Opaque]
struct ResidentMipBinding
{
    generation: u64
    texture:    TextureHandle
    level:      u32
    descriptor: Descriptor
    firstLayer: u32
    layerCount: u32
}

impl ResidentMipBinding
{
    // Descriptor-table index to pass to a storage image shader argument.
    mtd const index()->u32 => .descriptor.index

    // Declares a read of this storage image view.
    mtd const read()->ComputeAccess => .access(.ShaderRead)

    // Declares a write of this storage image view.
    mtd const write()->ComputeAccess => .access(.ShaderWrite)

    private mtd const access(state: ResourceState)->ComputeAccess
    {
        var change = Barrier.ofTexture(.texture, .ShaderRead, state)
        change.level = .level
        change.levelCount = 1
        change.face = .firstLayer
        change.faceCount = .layerCount
        return {change, .descriptor, .generation}
    }
}

// Arguments of a named [[Gpu.ResidentCompute.transform]] shader.
struct ResidentTransform!{S, T}
{
    public readonly
    {
        input:       Canvas.ConstElements!{S}
        output:      Canvas.Elements!{T}
        inputCount:  u32
        outputCount: u32
    }
}

private struct ResidentObservation
{
    source:       BufferHandle
    sourceOffset: u64
    output:       [..] u8
}

// Records a bounded sequence of named compute passes on a borrowed device.
//
// The passes share one graphics-queue command list. Declare all whole-buffer and
// whole-texture dependencies in their resting states. See [[Gpu.ComputeResourceTracker]]
// for supported aliases and states. Keep manually bound resources and descriptors valid and
// their bindings unchanged until [[Gpu.ResidentCompute.wait]],
// [[Gpu.ResidentCompute.observeBuffer]], [[Gpu.ResidentCompute.observePair]] or
// [[Gpu.ResidentCompute.close]] completes.
// The recorder owns the typed buffers it allocates. [[Gpu.ResidentCompute.bindMip]] can bind
// individual storage mips with checked access declarations. Close the recorder before the device.
#[Swag.Opaque, Swag.NoCopy]
struct ResidentCompute
{
    device:             maybe IDevice
    context:            ComputeContext
    commands:           CommandList
    tracker:            ComputeResourceTracker
    ticket:             SubmitTicket
    passes:             u32
    maxPasses:          u32
    maxAccessesPerPass:  u32
    buffers:            Array!{CollectiveBuffer}
    mipBindings:        Array!{Descriptor}
    generation:         u64
    maxBuffers:         u32
    trace:              maybe *ComputeCommandTrace
    measureGpu:         bool
    timer:              ComputeTimestampSample
}

impl ResidentCompute
{
    // Borrows the device. Pass and access limits apply per recording; the buffer limit applies until close.
    //
    // An optional trace must live through close. Each recording replaces it when its first pass
    // or observation is added. Kernel entries are visible while recording; submission snapshots
    // the complete command list before releasing it, including on failure. The submission stage
    // has one successful submission while its ticket is pending, or zero when submission fails.
    // Waiting updates that snapshot in place. Copy the trace to retain it across another recording.
    // Set measureGpu with a trace to time the submission. Its timing remains pending until wait.
    mtd open(device: IDevice, maxPasses = 128_u32, maxAccessesPerPass = 16_u32, maxBuffers = 64_u32,
             trace: maybe *ComputeCommandTrace = null, measureGpu = false) fail
        where .device keeps device
        where .context keeps device
        where .trace keeps trace
    {
        if .device
        {
            fail Errors.BadParameterError{"The resident compute recorder is already open"}
        }
        let generation = try nextResidentGeneration()
        try .context.open(device)
        .device = device
        .maxPasses = maxPasses
        .maxAccessesPerPass = maxAccessesPerPass
        .maxBuffers = maxBuffers
        .generation = generation
        .trace = trace
        .measureGpu = measureGpu
        if let report = trace
        {
            report.setup(device.features(), .measureGpu)
        }
    }

    // Copies a nonempty host slice into a new typed buffer.
    mtd upload!{T}(source: [..] const T)->ResidentBuffer!{T} fail
    {
        return try .createBuffer!{T}(source.count, source)
    }

    // Allocates a nonempty buffer of numbers or SIMD values, optionally initialized from data.
    //
    // The device snapshots data during this call. Elements after data start at zero.
    // The buffer can be reused across recordings and is released at close.
    mtd createBuffer!{T}(count: u64, data: [..] const T = [])->ResidentBuffer!{T} fail
    {
        let device = try .recordingDevice()
        if count == 0 or count > Swag.U32.Max
        {
            fail Errors.BadParameterError{"The resident compute buffer needs between 1 and 2^32 - 1 elements"}
        }
        if data.count > count
        {
            fail Errors.BadParameterError{"The initial data exceeds the resident compute buffer length"}
        }
        if .buffers.count >= .maxBuffers
        {
            fail Errors.BadParameterError{"The resident compute recorder exceeds its buffer limit"}
        }
        let bytes = try computeStorageSize(device.features(), count, #sizeof(T))
        let storage = try createCollectiveBuffer(device, bytes, .Storage | .CopySource, Slice.asBytes(data))
        let slot = cast(u32, .buffers.count)
        .buffers.add(storage)
        return {.generation, slot, cast(u32, count)}
    }

    // Binds one valid storage mip of a borrowed texture in its resting ShaderRead state.
    //
    // Each binding spans all layers, faces and depth slices. Up to 128 bindings can be held
    // through close, which releases their descriptors and invalidates their tokens. Keep the
    // texture alive until close. Use the existing whole-resource API for other views.
    mtd bindMip(texture: TextureHandle, level: u32)->ResidentMipBinding fail
    {
        let device = try .storageBindingDevice()
        let descriptor = try device.createStorageTextureDescriptor(texture, level)
        .mipBindings.add(descriptor)
        return {.generation, texture, level, descriptor}
    }

    // Binds exactly one mip and layer of a borrowed storage 2D array as a 2D image.
    //
    // Pass the index to `Swag.Shader.image2D` with the texture's format. Shader coordinates
    // are local to the 2D image. Dependencies from the token cover only that mip and layer
    // unless another declaration or a pending write requires a containing scope. The same
    // 128-binding budget, lifetime and shader metadata checks as [[Gpu.ResidentCompute.bindMip]] apply.
    mtd bindLayer(texture: TextureHandle, level, layer: u32)->ResidentMipBinding fail
        => try .bindLayerRange(texture, level, layer, 1)

    // Binds a nonempty contiguous layer range at one mip of a borrowed storage 2D array.
    //
    // A one-layer range is a 2D storage image. Larger ranges are 2D array storage images
    // whose shader layer zero is `firstLayer`. Use the corresponding image dimension and
    // texture format in the shader. A known mismatch in shader dimension is rejected before recording.
    // Dependencies retain their range when disjoint or identical. Overlapping unequal ranges
    // can promote that pass's dependencies to the whole mip. The same binding budget, lifetime
    // and shader metadata checks as [[Gpu.ResidentCompute.bindMip]] apply.
    mtd bindLayerRange(texture: TextureHandle, level, firstLayer, layerCount: u32)->ResidentMipBinding fail
    {
        let device = try .storageBindingDevice()
        let descriptor = try createStorageTextureLayers(device, texture, level, firstLayer, layerCount)
        .mipBindings.add(descriptor)
        return {.generation, texture, level, descriptor, firstLayer, layerCount}
    }

    private mtd const storageBindingDevice()->IDevice fail
    {
        let device = try .recordingDevice()
        if .mipBindings.count >= 128
        {
            fail Errors.BadParameterError{"The resident compute recorder exceeds its storage image binding limit"}
        }
        return device
    }

    // Runs one invocation per output element, with automatically ordered input and output buffers.
    //
    // The named shader takes a [[Gpu.ResidentTransform]] of the buffers' element types. It must
    // guard trailing invocations and stay within the two supplied lengths. The compiled effects
    // must resolve to these two bindings. Source and destination must be disjoint.
    #[Swag.Macro]
    mtd transform!{S, T}(entry: #code, input: ResidentBuffer!{S}, output: ResidentBuffer!{T}) fail
    {
        try .transformCode(Swag.Shader.of!{ResidentTransform!{S, T}, .Compute}(entry), input, output)
    }

    // Observes an entire typed buffer through [[Gpu.ResidentCompute.observeBuffer]].
    //
    // The destination must have the buffer's element count.
    mtd observe!{T}(buffer: ResidentBuffer!{T}, output: [..] T) fail
        where waits
    {
        discard try .recordingDevice()
        let source = try .observationBuffer(buffer, output.count)
        try .observeBuffer(source, 0, Slice.asMutableBytes(output))
    }

    // Observes a typed range whose first element is at `first` and whose length is the destination's count.
    //
    // The buffer must belong to this recorder and the range must fit it. An empty destination at
    // or before the buffer end submits and retires any pending passes without copying. An error
    // leaves the destination unchanged.
    mtd observe!{T}(buffer: ResidentBuffer!{T}, first: u64, output: [..] T) fail
        where waits
    {
        discard try .recordingDevice()
        let range = try .residentRange(buffer, first, output.count)
        try .observeBuffer(range.handle, range.byteOffset, Slice.asMutableBytes(output))
    }

    // Replaces a typed range starting at element `first` with a snapshot of `source`.
    //
    // The buffer must belong to this recorder and the range must fit it. The recorder needs an
    // empty command list and any outstanding ticket retired. An empty source at or before the
    // buffer end performs no write. Later submissions see the updated contents.
    mtd update!{T}(buffer: ResidentBuffer!{T}, first: u64, source: [..] const T) fail
    {
        let device = try .recordingDevice()
        if not .commands.isEmpty()
        {
            fail Errors.BadParameterError{"Updating a resident compute buffer requires an empty recording"}
        }
        let range = try .residentRange(buffer, first, source.count)
        if source.count
        {
            try device.writeBufferRanges(range.handle, [BufferWrite{range.byteOffset, Slice.asBytes(source)}])
        }
    }

    // Observes two typed outputs through one combined readback and wait.
    //
    // This overload reads two distinct buffers from this recorder and returns them to their
    // resting read states. Each destination matches the element type and full length of its
    // buffer. Destinations must be disjoint. An error leaves both unchanged.
    mtd observePair!{A, B}(first: ResidentBuffer!{A}, firstOutput: [..] A,
                          second: ResidentBuffer!{B}, secondOutput: [..] B) fail
        where waits
    {
        let device = try .recordingDevice()
        let left = try .observationBuffer(first, firstOutput.count)
        let right = try .observationBuffer(second, secondOutput.count)
        if left == right
        {
            fail Errors.BadParameterError{"A resident compute pair needs two distinct source buffers"}
        }

        try .observePairOn(device, {left, 0, Slice.asMutableBytes(firstOutput)},
                           {right, 0, Slice.asMutableBytes(secondOutput)})
    }

    // Observes two typed ranges in one combined readback.
    //
    // Each starting position is an element index, and each destination supplies the range length.
    // The source ranges can overlap within one resident buffer. The host destinations must be
    // disjoint. An empty range at or before its buffer end adds no copy. When both ranges are
    // empty, the call still retires pending passes. An error leaves both destinations unchanged.
    mtd observePair!{A, B}(first: ResidentBuffer!{A}, firstElement: u64, firstOutput: [..] A,
                          second: ResidentBuffer!{B}, secondElement: u64, secondOutput: [..] B) fail
        where waits
    {
        let device = try .recordingDevice()
        let left = try .residentRange(first, firstElement, firstOutput.count)
        let right = try .residentRange(second, secondElement, secondOutput.count)
        try .observePairOn(device, {left.handle, left.byteOffset, Slice.asMutableBytes(firstOutput)},
                           {right.handle, right.byteOffset, Slice.asMutableBytes(secondOutput)})
    }

    // Adds a named pass with its complete resource declarations.
    //
    // A zero dimension adds no pass. A recording limit error preserves recorded passes.
    // A failure preparing the shader discards the pending recording as one unit.
    // With checked storage image declarations, every shader image must use a declared binding
    // with complete resource metadata and a matching access. A mismatch preserves recorded passes.
    #[Swag.Macro]
    mtd dispatch!{P}(entry: #code, push: P, accesses: [..] const ComputeAccess,
                     width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchCode(Swag.Shader.of!{P, .Compute}(entry), push, accesses, width, height, depth)
    }

    // Adds a pass with separately compiled code and its exact push record.
    mtd dispatchCode!{P}(shader: *const Swag.ShaderCode, push: P, accesses: [..] const ComputeAccess,
                         width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .context keeps shader
    {
        let device = try .recordingDevice()
        if width == 0 or height == 0 or depth == 0
        {
            return
        }
        if .passes >= .maxPasses or accesses.count > .maxAccessesPerPass
        {
            fail Errors.BadParameterError{"The resident compute recording exceeds its pass or dependency limit"}
        }

        let preciseMips = try checkResidentMipAccesses(shader, ref push, accesses, .generation)
        .beginRecordingTrace(device)
        defer #fail .clear()
        .tracker.transitionScopes(ref .commands, accesses, preciseMips)
        try .context.dispatchCode(ref .commands, shader, push, width, height, depth)
        .passes += 1
        if let report = .trace
        {
            let last = .commands.commands.count - 1
            report.addKernel(shader, [width, height, depth], .commands.commands[last].groups, last)
            report.advance(.Recorded)
        }
    }

    // Discards pending passes and their trace. A submitted ticket still belongs to this recorder.
    mtd clear()
    {
        if let report = .trace where not .commands.isEmpty()
        {
            report.setup((unwrap .device).features(), .measureGpu)
        }
        .clearRecording()
    }

    // Submits the recorded passes and returns the ticket without waiting.
    //
    // An empty recording returns a zero ticket. After a successful nonempty submission,
    // call [[Gpu.ResidentCompute.wait]] to retire its ticket before recording again.
    // A failed submission discards its recording.
    mtd submit()->SubmitTicket fail
    {
        let device = try .recordingDevice()
        return try .submitOn(device)
    }

    // Waits for the last submitted ticket and permits recording again.
    mtd wait() fail
        where waits
    {
        if .ticket.isValid()
        {
            let device = unwrap .device
            if let report = .trace
            {
                report.advance(.Wait, waits: 1)
            }
            try device.wait(.ticket)
            .ticket = {}
            if let report = .trace
            {
                .timer.read(device, report)
                report.advance(.Complete)
            }
            .timer.release(device)
        }
    }

    // Submits the entire recording with a final buffer copy, then waits and publishes the bytes.
    //
    // Source is a resting-state buffer created with CopySource usage. The source returns to its
    // resting state, so later recordings can use it again. An error leaves output unchanged.
    // Empty output adds no copy and still submits and retires the pending passes.
    mtd observeBuffer(source: BufferHandle, offset: u64, output: [..] u8) fail
        where waits
    {
        let device = try .recordingDevice()
        if output.count == 0
        {
            discard try .submitOn(device)
            try .wait()
            return
        }
        if not source.isValid() or offset > Swag.U64.Max - output.count
        {
            fail Errors.BadParameterError{"The resident compute observation has an invalid source range"}
        }

        let readback = try device.createBuffer({size: output.count, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        .beginRecordingTrace(device)
        .recordObservationCopy(source, offset, readback, 0, output.count)
        let returned = try .readObservation(device, readback, output.count)
        Slice.copy(output, returned)
        if let report = .trace
        {
            report.advance(.Complete)
        }
    }

    // Discards unsubmitted work and retires any ticket before releasing the cached pipelines.
    // The device remains owned by the caller. A submitted snapshot survives close.
    mtd close() fail
        where waits
    {
        .clear()
        defer
        {
            if let device = .device
            {
                .timer.release(device)
                for storage in .buffers
                {
                    storage.release(device)
                }
                for descriptor in .mipBindings
                {
                    device.destroyDescriptor(deref descriptor)
                }
            }
            .context.close()
            deref me = {}
        }
        try .wait()
    }
}

// Assigns an open recorder an identity even when its storage is later reused.
private func nextResidentGeneration()->u64 fail
{
    for
    {
        let generation = g_ResidentGeneration.load()
        if generation == Swag.U64.Max
        {
            fail Swag.SystemError{"The resident compute recorder identities are exhausted"}
        }
        let next = generation + 1
        if g_ResidentGeneration.compareExchange(generation, next) == generation
        {
            return next
        }
    }
}

private impl ResidentCompute
{
    mtd const residentStorage!{T}(buffer: ResidentBuffer!{T})->CollectiveBuffer fail
    {
        if buffer.generation == 0 or buffer.generation != .generation or buffer.slot >= .buffers.count
        {
            fail Errors.BadParameterError{"The typed buffer does not belong to this resident compute recorder"}
        }
        return .buffers[buffer.slot]
    }

    mtd const observationBuffer!{T}(buffer: ResidentBuffer!{T}, count: u64)->BufferHandle fail
    {
        let storage = try .residentStorage(buffer)
        if count != buffer.count
        {
            fail Errors.BadParameterError{"The resident compute output length differs from its buffer"}
        }
        return storage.handle
    }

    mtd const residentRange!{T}(buffer: ResidentBuffer!{T}, first, count: u64)->struct { handle: BufferHandle, byteOffset: u64 } fail
    {
        let storage = try .residentStorage(buffer)
        let length = cast(u64, buffer.count)
        if first > length or count > length - first
        {
            fail Errors.BadParameterError{"The typed range exceeds its resident compute buffer"}
        }
        // Allocation already checked length times element size. Every validated endpoint fits.
        return {storage.handle, first * #sizeof(T)}
    }

    mtd observePairOn(device: IDevice, left, right: ResidentObservation) fail
        where waits
    {
        if observationOutputsOverlap(left.output, right.output)
        {
            fail Errors.BadParameterError{"The resident compute observation outputs overlap"}
        }
        let first = left.output.count
        let second = right.output.count
        if first > Swag.U64.Max - second
        {
            fail Errors.BadParameterError{"The resident compute pair exceeds the readback size limit"}
        }

        let size = first + second
        if size == 0
        {
            discard try .submitOn(device)
            try .wait()
            return
        }

        let readback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        .beginRecordingTrace(device)
        if first and second and left.source == right.source
        {
            .tracker.transitionBufferToCopySource(ref .commands, left.source)
            .commands.copyBuffer(left.source, left.sourceOffset, readback, 0, first)
            .commands.copyBuffer(right.source, right.sourceOffset, readback, first, second)
            .commands.barrier(Barrier.ofBuffer(left.source, .CopySource, .AnyRead))
        }
        else
        {
            if first
            {
                .recordObservationCopy(left.source, left.sourceOffset, readback, 0, first)
            }
            if second
            {
                .recordObservationCopy(right.source, right.sourceOffset, readback, first, second)
            }
        }

        let returned = try .readObservation(device, readback, size)
        let firstResult = returned[until first]
        let secondResult = returned[first to]
        if first
        {
            Slice.copy(left.output, firstResult)
        }
        if second
        {
            Slice.copy(right.output, secondResult)
        }
        if let report = .trace
        {
            report.advance(.Complete)
        }
    }

    mtd recordObservationCopy(source: BufferHandle, sourceOffset: u64, readback: BufferHandle, readbackOffset, size: u64)
    {
        .tracker.transitionBufferToCopySource(ref .commands, source)
        .commands.copyBuffer(source, sourceOffset, readback, readbackOffset, size)
        .commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))
    }

    mtd readObservation(device: IDevice, readback: BufferHandle, size: u64)->[..] const u8 fail
        where waits
    {
        discard try .submitOn(device)
        try .wait()
        if let report = .trace
        {
            report.advance(.Readback)
        }
        try device.invalidateBuffer(readback, 0, size)
        let returned = try device.mapBuffer(readback)
        if returned.count < size
        {
            fail Errors.InvalidFormatError{"The resident compute readback is incomplete"}
        }
        return returned[until size]
    }

    mtd transformCode!{S, T}(shader: *const Swag.ShaderCode, input: ResidentBuffer!{S}, output: ResidentBuffer!{T}) fail
        where .context keeps shader
    {
        discard try .recordingDevice()
        let source = try .residentStorage(input)
        let target = try .residentStorage(output)
        if source.handle == target.handle
        {
            fail Errors.BadParameterError{"Resident compute transform buffers must be disjoint"}
        }
        try checkResidentEffects!{S, T}(shader)
        let args = ResidentTransform!{S, T}{try Canvas.ConstElements!{S}.fromDescriptor(source.descriptor),
                                          try Canvas.Elements!{T}.fromDescriptor(target.descriptor),
                                          input.count, output.count}
        try .dispatchCode(shader, args, [ComputeAccess.read(source.handle), ComputeAccess.write(target.handle)], output.count)
    }

    mtd const recordingDevice()->IDevice fail
        where result from .device
    {
        if .ticket.isValid()
        {
            fail Errors.BadParameterError{"The resident compute ticket has not been retired"}
        }
        if let device = .device
        {
            return device
        }
        fail Errors.BadParameterError{"The resident compute recorder is closed"}
    }

    mtd beginRecordingTrace(device: IDevice)
    {
        if let report = .trace where .commands.isEmpty()
        {
            report.setup(device.features(), .measureGpu)
        }
    }

    mtd clearRecording()
    {
        .tracker.clear()
        .commands.clear()
        .passes = 0
    }

    mtd submitOn(device: IDevice)->SubmitTicket fail
    {
        if .commands.isEmpty()
        {
            return {}
        }
        .tracker.restore(ref .commands)
        defer .clearRecording()
        defer #fail .timer.release(device)
        if let report = .trace
        {
            report.capture(ref .commands)
            report.advance(.Submission)
            .ticket = try .timer.submit(device, ref .commands, report)
            report.advance(.Submission, submissions: 1)
        }
        else
        {
            .ticket = try device.submit({lists: [ref .commands]})
        }
        return .ticket
    }
}


// Compare byte spans without adding to their start addresses.
private func observationOutputsOverlap(first, second: [..] const u8)->bool
{
    if not first.count or not second.count
    {
        return false
    }
    let left = cast(u64, first.buffer)
    let right = cast(u64, second.buffer)
    return left <= right ? right - left < first.count : left - right < second.count
}

// Checks that the shader's complete descriptor effects fit the typed binding contract.
private func checkResidentEffects!{S, T}(shader: *const Swag.ShaderCode) fail
{
    if not shader.hasResourceInfo
    {
        fail Errors.BadParameterError{"A resident compute transform needs complete shader resource metadata"}
    }

    const InputOffset  = #offsetof(ResidentTransform!{S, T}.input)
    const OutputOffset = #offsetof(ResidentTransform!{S, T}.output)
    for resource in shader.resources
    {
        let input = resource.descriptorOffset == InputOffset and resource.kind == .ReadBuffer and
                    resource.stride == #sizeof(S) and resource.access == .Read
        let output = resource.descriptorOffset == OutputOffset and resource.kind == .Buffer and resource.stride == #sizeof(T)
        if resource.set != 0 or resource.binding != 2 or not (input or output)
        {
            fail Errors.BadParameterError{"A resident compute transform uses a resource outside its typed bindings"}
        }
    }
}

// Checks reflected descriptor indices against the recorder's validated storage mip bindings.
private func checkResidentMipAccesses!{P}(shader: *const Swag.ShaderCode, push: *const P,
                                          accesses: [..] const ComputeAccess, generation: u64)->bool fail
{
    var precise = false
    for use in accesses where use.change.resource == .Texture and use.change.levelCount == 1
    {
        if use.mipGeneration != generation or not use.mipDescriptor.isValid() or use.mipDescriptor.kind != .StorageTexture
        {
            fail Errors.BadParameterError{"The storage mip does not belong to this resident compute recorder"}
        }
        precise = true
    }
    if not precise
    {
        return false
    }
    if not shader.hasResourceInfo
    {
        fail Errors.BadParameterError{"Resident compute storage mips require complete shader resource metadata"}
    }

    let bytes = Swag.makeSlice(cast([*] const u8, push), #sizeof(P))
    for resource in shader.resources
    {
        if resource.kind == .Texture
        {
            fail Errors.BadParameterError{"Shader samples require whole-texture dependencies"}
        }
        if resource.kind != .Image
        {
            continue
        }
        let offset = cast(u64, resource.descriptorOffset)
        if resource.set != 0 or resource.binding != cast(u32, DescriptorKind.StorageTexture) or resource.stride != 0 or
           offset + #sizeof(u32) > shader.constantSize or offset + #sizeof(u32) > bytes.count
        {
            fail Errors.BadParameterError{"The shader storage image has no exact resident mip binding"}
        }

        let descriptor = Slice.loadAt!{u32}(bytes, offset)
        let writes = (resource.access & (Swag.Shader.Access.Write | .Atomic)) != 0
        var declared = false
        for use in accesses where use.mipDescriptor.index == descriptor and use.mipDescriptor.isValid()
        {
            // A restricted view proves its dimension. A whole mip can have any storage dimension.
            let layers = use.change.faceCount
            if layers and resource.dimension != .Unknown
            {
                let dimension = layers == 1 ? Swag.Shader.ImageDimension.Image2D : .Image2DArray
                if resource.dimension != dimension
                {
                    fail Errors.BadParameterError{"The shader storage image dimension does not match the resident layer view"}
                }
            }

            if not writes or use.change.after.isWrite()
            {
                declared = true
                break
            }
        }
        if not declared
        {
            fail Errors.BadParameterError{"The shader uses a storage mip without a matching access declaration"}
        }
    }

    return true
}
