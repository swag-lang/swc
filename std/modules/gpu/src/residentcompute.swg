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

// Records a bounded sequence of named compute passes on a borrowed device.
//
// The passes share one graphics-queue command list. Declare all whole-buffer and
// whole-texture dependencies in their resting states. See [[Gpu.ComputeResourceTracker]]
// for supported aliases and states. Keep manually bound resources and descriptors valid and
// their bindings unchanged until [[Gpu.ResidentCompute.wait]],
// [[Gpu.ResidentCompute.observeBuffer]] or [[Gpu.ResidentCompute.close]] completes.
// The recorder owns the typed buffers it allocates. Close the recorder before the device.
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
    generation:         u64
    maxBuffers:         u32
    trace:              maybe *ComputeCommandTrace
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
    mtd open(device: IDevice, maxPasses = 128_u32, maxAccessesPerPass = 16_u32, maxBuffers = 64_u32,
             trace: maybe *ComputeCommandTrace = null) fail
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
        if let report = trace
        {
            report.setup(device.features())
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

    // Typed observation has the same copy, wait, and publication contract as observeBuffer.
    mtd observe!{T}(buffer: ResidentBuffer!{T}, output: [..] T) fail
        where waits
    {
        discard try .recordingDevice()
        let resource = try .residentStorage(buffer)
        if output.count != buffer.count
        {
            fail Errors.BadParameterError{"The resident compute output length differs from its buffer"}
        }
        try .observeBuffer(resource.handle, 0, Slice.asMutableBytes(output))
    }

    // Adds a named pass with its complete resource declarations.
    //
    // A zero dimension adds no pass. A recording limit error preserves recorded passes.
    // A failure preparing the shader discards the pending recording as one unit.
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

        .beginRecordingTrace(device)
        defer #fail .clear()
        .tracker.transition(ref .commands, accesses)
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
            report.setup((unwrap .device).features())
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
                report.advance(.Complete)
            }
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
        .tracker.transition(ref .commands, [ComputeAccess.read(source)])
        .commands.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
        .commands.copyBuffer(source, offset, readback, 0, output.count)
        .commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))

        discard try .submitOn(device)
        try .wait()
        if let report = .trace
        {
            report.advance(.Readback)
        }
        try device.invalidateBuffer(readback, 0, output.count)
        let returned = try device.mapBuffer(readback)
        if returned.count < output.count
        {
            fail Errors.InvalidFormatError{"The resident compute readback is incomplete"}
        }
        Slice.copy(output, returned[until output.count])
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
                for storage in .buffers
                {
                    storage.release(device)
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
    while true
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
            report.setup(device.features())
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
        if let report = .trace
        {
            report.capture(ref .commands)
            report.advance(.Submission)
        }
        .ticket = try device.submit({lists: [ref .commands]})
        if let report = .trace
        {
            report.advance(.Submission, submissions: 1)
        }
        return .ticket
    }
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
