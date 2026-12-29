#global #[Swag.StrictSafety]
#global public

using Core

// Metrics for an acceleration structure batch.
struct ProxyBuildSample
{
    public count:        u64
    public triangles:    u64
    public fastBuilds:   u64
    public opaqueBuilds: u64
    public budgetNs:     f64
    public admissionNs:  f64
    public predictedNs:  f64
    public elapsedNs:    f64
    public gpuTimed:     bool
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
    public profile:  maybe IDeviceProfile
    public session:  u64
    public start:    u64
    public name:     string = ""
    public pipeline: bool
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
