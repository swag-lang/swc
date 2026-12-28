#global public

using Core

// Records a bounded sequence of named compute passes on a borrowed device.
//
// The passes share one graphics-queue command list. Declare all whole-buffer and
// whole-texture dependencies in their resting states. See [[Gpu.ComputeResourceTracker]]
// for supported aliases and states. The caller owns the buffers, textures, and descriptors.
// Keep them valid and their bindings unchanged until [[Gpu.ResidentCompute.wait]],
// [[Gpu.ResidentCompute.observeBuffer]] or [[Gpu.ResidentCompute.close]] completes.
// Close the windowless recorder before the device.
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
}

impl ResidentCompute
{
    // Borrows the device and sets the pass and declared-access limits for every recording.
    mtd open(device: IDevice, maxPasses = 128_u32, maxAccessesPerPass = 16_u32) fail
        where .device keeps device
        where .context keeps device
    {
        if .device
        {
            fail Errors.BadParameterError{"The resident compute recorder is already open"}
        }
        try .context.open(device)
        .device = device
        .maxPasses = maxPasses
        .maxAccessesPerPass = maxAccessesPerPass
    }

    // Adds a named pass with its complete resource declarations.
    //
    // A zero dimension adds no pass. A recording limit error preserves recorded passes.
    // A failure preparing the shader discards the pending recording as one unit.
    #[Swag.Macro]
    mtd dispatch!{P}(entry: #code, push: P, accesses: [..] const ComputeAccess,
                     width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchCode(Swag.shaderOf(entry, P), push, accesses, width, height, depth)
    }

    // Adds a pass with separately compiled code and its exact push record.
    mtd dispatchCode!{P}(shader: *const Swag.ShaderCode, push: P, accesses: [..] const ComputeAccess,
                         width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .context keeps shader
    {
        discard try .recordingDevice()
        if width == 0 or height == 0 or depth == 0
        {
            return
        }
        if .passes >= .maxPasses or accesses.count > .maxAccessesPerPass
        {
            fail Errors.BadParameterError{"The resident compute recording exceeds its pass or dependency limit"}
        }

        defer #fail .clear()
        .tracker.transition(ref .commands, accesses)
        try .context.dispatchCode(ref .commands, shader, push, width, height, depth)
        .passes += 1
    }

    // Discards pending passes. A submitted ticket still belongs to this recorder.
    mtd clear()
    {
        .tracker.clear()
        .commands.clear()
        .passes = 0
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
            try device.wait(.ticket)
            .ticket = {}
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
        .tracker.transition(ref .commands, [ComputeAccess.read(source)])
        .commands.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
        .commands.copyBuffer(source, offset, readback, 0, output.count)
        .commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))

        discard try .submitOn(device)
        try .wait()
        try device.invalidateBuffer(readback, 0, output.count)
        let returned = try device.mapBuffer(readback)
        if returned.count < output.count
        {
            fail Errors.InvalidFormatError{"The resident compute readback is incomplete"}
        }
        Slice.copy(output, returned[until output.count])
    }

    // Discards unsubmitted work and retires any ticket before releasing the cached pipelines.
    // The device remains owned by the caller.
    mtd close() fail
        where waits
    {
        defer
        {
            .context.close()
            deref me = {}
        }
        try .wait()
    }
}

private impl ResidentCompute
{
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

    mtd submitOn(device: IDevice)->SubmitTicket fail
    {
        if .commands.isEmpty()
        {
            return {}
        }
        .tracker.restore(ref .commands)
        defer .clear()
        .ticket = try device.submit({lists: [ref .commands]})
        return .ticket
    }
}
