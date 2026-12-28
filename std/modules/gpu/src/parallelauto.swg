#global internal

using Core

// The lease closes owned devices after the scope releases its compute context.
struct ParallelAutoLease
{
    device:  IDevice
    release: maybe func||()
}

#[Swag.NoCopy]
struct ParallelAutoScope
{
    late acquire: func||()->ParallelAutoLease fail
    release:      maybe func||()
    compute:      ComputeContext
    startupError: Swag.Error
    device:       maybe IDevice
    timing:       bool
    startupNs:    u64
}

private tls var ActiveParallelAutoScope: maybe *ParallelAutoScope

// Counters from the calling thread's active Auto scope.
public struct ParallelAutoComputeStats
{
    public readonly
    {
        state:      Swag.ParallelAutoFillState
        deviceName: String
        compute:    ComputeContextStats
        startupNs:  u64                 // Last measured acquisition of the device and context.
    }
}

// Copies the active scope's counters and device name without opening a device.
public func parallelAutoComputeStats()->ParallelAutoComputeStats
{
    if let session = ActiveParallelAutoScope
    {
        var result: ParallelAutoComputeStats = {state: session.state(), compute: session.compute.stats(), startupNs: session.startupNs}
        if let device = session.device
        {
            result.deviceName = device.features().name
        }
        return result
    }
    return {}
}


// Shares a lazily opened device and its cached pipelines over one synchronous scope.
//
// Portable loops use this scope when [[Swag.setParallelComputeProfile]] or
// [[Swag.setParallelFillProfile]] selects hardware. A scope belongs
// to the calling thread. An owned scope keeps its first chosen adapter or its startup error.
// Start a new scope to probe again. A supplied hardware device is borrowed until the body returns;
// keep it open and use it only from this thread while the scope is active.
// Enable `timing` to record startup in [[Gpu.parallelAutoComputeStats]].
public func withParallelAutoCompute(body: func||() fail, device: maybe *VulkanDevice = null, timing = false) fail
{
    let acquire = func|device|()->ParallelAutoLease fail
    {
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail VulkanStartupError{"Auto parallel compute needs an integrated or discrete GPU", reason: .NoHardwareDevice}
            }
            return {device: borrowed}
        }

        let owned = try VulkanDevice.open({requireHardwareCompute: true})
        let release = func|owned|() { VulkanDevice.close(owned) }
        return {device: owned, release: release}
    }

    let invoke = func|ref body|(_: *ParallelAutoScope) fail { try body() }
    try withParallelAutoScope(acquire, invoke, timing)
}

func withParallelAutoScope(acquire: func||()->ParallelAutoLease fail, body: func||(*ParallelAutoScope) fail, timing = false) fail
{
    // Give each nested invocation its own session. Restore the caller's
    // thread-local state before any release hook runs or the session is freed.
    let context   = Swag.getContext()
    let allocator = unwrap (context.defaultAllocator orelse context.allocator)
    let session   = Memory.new!{ParallelAutoScope}(allocator)
    defer Memory.delete(session, allocator)
    session.acquire = acquire
    session.timing  = timing

    let previous = ActiveParallelAutoScope
    ActiveParallelAutoScope = session
    defer
    {
        ActiveParallelAutoScope = previous
        session.close()
    }

    try body(session)
}

private impl ParallelAutoScope
{
    mtd const state(shader: maybe *const Swag.Shader.Code = null)->Swag.ParallelAutoFillState
    {
        if not .startupError.isEmpty()
        {
            return .Unavailable
        }
        if .device
        {
            let ready = shader ? .compute.cachedPipeline(shader).isValid() : .compute.stats().pipelinesCreated != 0
            return ready ? .PipelineReady : .DeviceReady
        }
        return .Cold
    }

    mtd prepare() fail
    {
        if .device
        {
            return
        }

        try .startupError.raise()
        let started = .timing ? Time.monotonicTicks() : 0
        defer if .timing { .startupNs = monotonicTicksToNanoseconds(Time.monotonicTicks() - started) }
        let lease = catch .acquire() as error
        {
            if error is VulkanStartupError
            {
                .startupError.capture(error)
            }
            fail error
        }

        // Release an owned device if opening the context fails.
        defer #fail if let release = lease.release { release() }
        try .compute.open(lease.device)
        .release = lease.release
        .device  = lease.device
    }

    mtd close()
    {
        .compute.close()
        if let release = .release
        {
            release()
        }
    }
}

func parallelAutoFill(values: [..] u32, first, base, factor: u32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelFillWithContext(ref session.compute, values, first, base, factor)
        return
    }

    try parallelFillHardware(values, first, base, factor)
}

func parallelAutoFillState()->Swag.ParallelAutoFillState
{
    if let session = ActiveParallelAutoScope
    {
        return session.state()
    }
    return .Cold
}

func parallelAutoTransform(shader: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32,
                           first: u32, scalar: u32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelTransformWithContext(ref session.compute, shader, values, source, first, scalar)
        return
    }

    try parallelTransformHardware(shader, values, source, first, scalar)
}

func parallelAutoTransformState(shader: *const Swag.Shader.Code)->Swag.ParallelAutoFillState
{
    if let session = ActiveParallelAutoScope
    {
        return session.state(shader)
    }
    return .Cold
}

func parallelAutoGridTransform(shader: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32,
                               width, height, scalar: u32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelGridTransformWithContext(ref session.compute, shader, values, source, width, height, scalar)
        return
    }

    try parallelGridTransformHardware(shader, values, source, width, height, scalar)
}

func parallelAutoBinaryGrid(shader: *const Swag.Shader.Code, values: [..] u32, left, right: [..] const u32,
                            width, height: u32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelBinaryGridWithContext(ref session.compute, shader, values, left, right, width, height)
        return
    }

    try parallelBinaryGridTransformHardware(shader, values, left, right, width, height)
}

func parallelAutoFloatBinaryGrid(shader: *const Swag.Shader.Code, values: [..] f32, left, right: [..] const f32,
                                 width, height: u32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelBinaryGridWithContext(ref session.compute, shader, values, left, right, width, height)
        return
    }

    try parallelFloatBinaryGridTransformHardware(shader, values, left, right, width, height)
}

func parallelAutoFloatTransform(shader: *const Swag.Shader.Code, values: [..] f32, left, right: [..] const f32,
                                first: u32, scalar: f32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        if right.count
        {
            try parallelBinaryTransformWithContext(ref session.compute, shader, values, left, right, first)
        }
        else
        {
            try parallelTransformWithContext(ref session.compute, shader, values, left, first, scalar)
        }
        return
    }

    if right.count
    {
        try parallelFloatBinaryTransformHardware(shader, values, left, right, first)
    }
    else
    {
        try parallelFloatTransformHardware(shader, values, left, first, scalar)
    }
}

func parallelAutoFloatGridTransform(shader: *const Swag.Shader.Code, values: [..] f32, source: [..] const f32,
                               width, height: u32, scalar: f32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        try parallelGridTransformWithContext(ref session.compute, shader, values, source, width, height, scalar)
        return
    }

    try parallelFloatGridTransformHardware(shader, values, source, width, height, scalar)
}

func parallelAutoFloatVolume(shader: *const Swag.Shader.Code, values: [..] f32, left, right: [..] const f32,
                             width, height, depth: u32, scalar: f32) fail
{
    if let session = ActiveParallelAutoScope
    {
        try session.prepare()
        if right.count
        {
            try parallelFloatBinaryVolumeWithContext(ref session.compute, shader, values, left, right, width, height, depth)
        }
        else
        {
            try parallelVolumeTransformWithContext(ref session.compute, shader, values, left, width, height, depth, scalar)
        }
        return
    }

    if right.count
    {
        try parallelFloatBinaryVolumeTransformHardware(shader, values, left, right, width, height, depth)
    }
    else
    {
        try parallelFloatVolumeTransformHardware(shader, values, left, width, height, depth, scalar)
    }
}
