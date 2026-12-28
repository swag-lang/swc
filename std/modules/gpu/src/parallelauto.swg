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
    acquire:      func||()->ParallelAutoLease fail
    release:      maybe func||()
    compute:      ComputeContext
    startupError: Swag.Error
    ready:        bool
}

tls private var ActiveParallelAutoScope: maybe *ParallelAutoScope

// Shares a lazily opened device and its cached affine-fill pipeline over one synchronous scope.
//
// Auto fills use this scope when [[Swag.setParallelFillProfile]] selects hardware. A scope belongs
// to the calling thread. An owned scope keeps its first chosen adapter or its startup error.
// Start a new scope to probe again. A supplied hardware device is borrowed until the body returns;
// keep it open and use it only from this thread while the scope is active.
public func withParallelAutoCompute(body: func||() fail, device: maybe *VulkanDevice = null) fail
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
    try withParallelAutoScope(acquire, invoke)
}

func withParallelAutoScope(acquire: func||()->ParallelAutoLease fail, body: func||(*ParallelAutoScope) fail) fail
{
    var session = ParallelAutoScope{acquire: acquire}
    let previous = ActiveParallelAutoScope
    ActiveParallelAutoScope = ref session
    defer
    {
        ActiveParallelAutoScope = previous
        session.close()
    }

    try body(ref session)
}

private impl ParallelAutoScope
{
    mtd prepare() fail
    {
        if .ready
        {
            return
        }

        try .startupError.raise()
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
        .ready   = true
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
        if not session.startupError.isEmpty()
        {
            return .Unavailable
        }
        if session.ready
        {
            return session.compute.stats().pipelinesCreated != 0 ? .PipelineReady : .DeviceReady
        }
    }
    return .Cold
}
