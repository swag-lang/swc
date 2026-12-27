#global internal

using Core

// Metrics for an acceleration structure batch.
struct ProxyBuildSample
{
    count:        u64
    triangles:    u64
    fastBuilds:   u64
    opaqueBuilds: u64
    budgetNs:     f64
    admissionNs:  f64
    predictedNs:  f64
    elapsedNs:    f64
    gpuTimed:     bool
}

// Captures startup intervals and independent worker spans. The receiver lives until work drains.
interface IDeviceProfile
{
    mtd startup(name: string, start: u64)->u64
    mtd begin(name: string, pipeline: bool)->DeviceProfileWork
    mtd finish(work: DeviceProfileWork, asset: string, proxyBatch: ProxyBuildSample)
}

// One worker span. The session identifies the recording that was active when the span began.
struct DeviceProfileWork
{
    profile:  maybe IDeviceProfile
    session:  u64
    start:    u64
    name:     string = ""
    pipeline: bool
}

impl DeviceProfileWork
{
    mtd const finish(asset: string = "", proxyBatch: ProxyBuildSample = {})
    {
        .profile?.finish(deref me, asset, proxyBatch)
    }
}

// Returns the CPU monotonic clock in nanoseconds.
func deviceProfileNow()->u64 => monotonicTicksToNanoseconds(Time.monotonicTicks())
