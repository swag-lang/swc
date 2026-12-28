#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPremultipliedGraphDriver = "--pixel-premultiplied-graph-without-driver"

#premain
{
    if Env.hasArgument(NoPremultipliedGraphDriver)
    {
        let input = premultipliedGraphInput(.BGRA8)
        let before = input
        let graph = premultipliedGraphPlan()
        let branches = eagerPremultipliedGraphBranches(ref input)
        let native = branches.base.mixed(branches.overlay, -1, 1, .SourceOver)
        var trace: ImageBatchTrace
        let automatic = expect graph.run(ref input, trace: ref trace)
        Swag.require(automatic.placement == .Cpu and trace.submissions == 0)
        assertExpandedStorage(ref automatic.image, ref native)
        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))

        let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                          uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
        let retried = expect graph.run(ref input, profile: ref profile, trace: ref trace)
        Swag.require(retried.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
        Swag.require(trace.fallbackError.value() is Gpu.VulkanStartupError)
        assertExpandedStorage(ref retried.image, ref native)
        assertExpandedStorage(ref input, ref before)
        Env.exit(0)
    }
}

#[Swag.TestTag("native.only")]
#test
{
    if Swag.jit()
    {
        return
    }

    var environment = Env.currentEnvironment()
    let unavailable = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", unavailable.toString())
    environment.set("VK_ICD_FILENAMES", unavailable.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPremultipliedGraphDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
