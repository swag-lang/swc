#global #[Swag.StrictSafety]
#global namespace Swag

// Measured rates for the specific workload and device. An Auto call with no profile uses CPU.
public struct ComputeProfile
{
    nativeUnitsPerMs:   u64     // Work units completed by the native implementation per millisecond.
    gpuUnitsPerMs:      u64     // Work units completed by the GPU per millisecond.
    uploadBytesPerMs:   u64     // Host-to-device transfer rate.
    downloadBytesPerMs: u64     // Device-to-host transfer rate.
    startupUs:          u64     // Cost of opening an eligible device.
    pipelineUs:         u64     // Cost per uncached pipeline.
    submitWaitUs:       u64     // Cost of submitting the workload and waiting for its result.
    smallHostUnits:     u64     // Host work at or below this size always stays on CPU.
    deviceBudgetBytes:  u64     // Budget for this workload; zero leaves budgeting to the device.
}

// Expected work and transfers. Device-resident input or output contributes zero transfer bytes.
public struct ComputeWork
{
    nativeUnits:    u64
    gpuUnits:       u64
    uploadBytes:    u64
    downloadBytes:  u64
    deviceBytes:    u64
    pipelineMisses: u32
    deviceOpen:     bool
    gpuLegal:       bool
}

// The first condition that decided placement.
public enum ComputePlacementReason
{
    RequestedCpu
    RequestedGpu
    NoProfile
    Unsupported
    SmallHostWork
    MemoryBudget
    MissingTiming
    NativeCost
    GpuCost
    GpuFailed
}

// Placement with the reason and, when costs can be compared, estimated time to usable output.
public struct ComputeDecision
{
    placement: ComputePlacement
    reason:    ComputePlacementReason
    nativeUs:  f64
    gpuUs:     f64
}

// Selects an implementation without running the workload or opening a device.
//
// An explicit CPU or GPU request is returned without checking the profile or GPU legality;
// the caller remains responsible for handling a device or workload that cannot run.
// Auto selects the GPU only when its estimate is strictly less than 80% of the CPU estimate.
// The estimates in the result are zero when the decision does not compare costs.
public func chooseCompute(requested: ComputePlacement, work: ComputeWork, profile: maybe *const ComputeProfile = null)->ComputeDecision
{
    if requested == .Cpu
    {
        return {.Cpu, .RequestedCpu}
    }

    if requested == .Gpu
    {
        return {.Gpu, .RequestedGpu}
    }

    if not profile
    {
        return {.Cpu, .NoProfile}
    }

    if not work.gpuLegal
    {
        return {.Cpu, .Unsupported}
    }

    if (work.uploadBytes != 0 or work.downloadBytes != 0) and work.nativeUnits <= profile.smallHostUnits
    {
        return {.Cpu, .SmallHostWork}
    }

    if profile.deviceBudgetBytes != 0 and work.deviceBytes > profile.deviceBudgetBytes
    {
        return {.Cpu, .MemoryBudget}
    }

    if profile.nativeUnitsPerMs == 0 or
       profile.gpuUnitsPerMs == 0 or
       (work.uploadBytes != 0 and profile.uploadBytesPerMs == 0) or
       (work.downloadBytes != 0 and profile.downloadBytesPerMs == 0)
    {
        return {.Cpu, .MissingTiming}
    }

    let nativeUs = costMicroseconds(work.nativeUnits, profile.nativeUnitsPerMs)
    let startup  = work.deviceOpen ? 0.0 : cast(f64, profile.startupUs)
    let gpuUs    = startup + cast(f64, profile.submitWaitUs) + cast(f64, work.pipelineMisses) * cast(f64, profile.pipelineUs) +
                   costMicroseconds(work.gpuUnits, profile.gpuUnitsPerMs) +
                   costMicroseconds(work.uploadBytes, profile.uploadBytesPerMs) +
                   costMicroseconds(work.downloadBytes, profile.downloadBytesPerMs)
    if gpuUs < nativeUs * 0.8
    {
        return {.Gpu, .GpuCost, nativeUs, gpuUs}
    }

    return {.Cpu, .NativeCost, nativeUs, gpuUs}
}

private func costMicroseconds(units, ratePerMs: u64)->f64
{
    return units == 0 ? 0.0 : cast(f64, units) * 1_000.0 / cast(f64, ratePerMs)
}
