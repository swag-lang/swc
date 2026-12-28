#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoImageGraphDriver = "--pixel-image-graph-without-driver"

#premain
{
    if Env.hasArgument(NoImageGraphDriver)
    {
        let graph = imageGraphPlan()
        let input = imageGraphFixture(.RGB8)
        let expected = eagerImageGraph(ref input)
        var trace: ImageBatchTrace
        let native = expect graph.run(ref input, trace: ref trace)
        Swag.require(native.placement == .Cpu and trace.submissions == 0)
        assertExpandedStorage(ref native.image, ref expected)
        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))

        var failure: Swag.Error
        discard catch graph.run(ref input, .Gpu, trace: ref trace) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError and trace.submissions == 0)

        let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1, gpuUnitsPerMs: 100_000,
                                          uploadBytesPerMs: 100_000, downloadBytesPerMs: 100_000}
        let retried = expect graph.run(ref input, profile: ref profile, trace: ref trace)
        Swag.require(retried.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
        Swag.require(trace.fallbackError.value() is Gpu.VulkanStartupError)
        assertExpandedStorage(ref retried.image, ref expected)
        Env.exit(0)
    }
}

// Only the native test binary can launch itself as the no-driver peer.
#[Swag.TestTag("native.only")]
#test
{
    var environment = Env.currentEnvironment()
    let unavailable = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", unavailable.toString())
    environment.set("VK_ICD_FILENAMES", unavailable.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoImageGraphDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
