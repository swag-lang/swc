#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

const NoBinaryGridDriverPeer = "--binary-grid-without-vulkan-driver"

#premain
{
    if Env.hasArgument(NoBinaryGridDriverPeer)
    {
        autoFloatFixture(65, false)
        autoFloatGridFixture(17, 13)
        autoFloatBinaryGridFixture(17, 13)
        let profile = mapFixtureProfile()
        Swag.setParallelComputeProfile(ref profile)
        let run = func||() fail
        {
            var trace: Swag.ParallelPlacementTrace
            let tiny = func||() fail { autoBinaryGridFixture(3, 3) }
            try Swag.traceParallelPlacement(ref trace, tiny)
            Swag.require(trace.decision.reason == .SmallHostWork and not trace.attempted)
            autoFloatFixture(7, true)
            autoFloatGridFixture(3, 3)
            autoFloatBinaryGridFixture(3, 3)
            autoFloatVolumeFixture(2, 3, 2, true)
            let maps = try File.readAllText("/proc/self/maps")
            Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))

            let large = func||() fail { autoBinaryGridFixture(17, 15) }
            try Swag.traceParallelPlacement(ref trace, large)
            Swag.require(trace.decision.reason == .GpuFailed and trace.attempted)
            if trace.gpuFailure.value() is VulkanStartupError as unavailable
            {
                Swag.require(unavailable.reason == .NoDriver or unavailable.reason == .NoLoader or unavailable.reason == .NoDevice)
            }
            else
            {
                Swag.require(false, "Expected a Vulkan startup error")
            }
            autoBinaryGridFixture(1, 247)
            Swag.require(parallelAutoComputeStats().state == .Unavailable)
            Swag.require(parallelAutoComputeStats().compute.submissions == 0)
        }

        expect withParallelAutoCompute(run)
        let strict = func||() fail
        {
            var trace: Swag.ParallelPlacementTrace
            let pair = func||() fail { autoFloatFixture(65, true) }
            try Swag.traceParallelPlacement(ref trace, pair)
            Swag.require(trace.attempted and trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
            Swag.require(trace.gpuFailure.value() is VulkanStartupError)
            let single = func||() fail { autoFloatFixture(65, false) }
            try Swag.traceParallelPlacement(ref trace, single)
            Swag.require(not trace.attempted and trace.decision.reason == .GpuFailed)
            Swag.require(parallelAutoComputeStats().compute.submissions == 0)
        }
        expect withParallelAutoCompute(strict)
        let grid = func||() fail
        {
            var trace: Swag.ParallelPlacementTrace
            let map = func||() fail { autoFloatGridFixture(17, 13) }
            try Swag.traceParallelPlacement(ref trace, map)
            Swag.require(trace.attempted and trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
            Swag.require(trace.gpuFailure.value() is VulkanStartupError)
            Swag.require(parallelAutoComputeStats().compute.submissions == 0)
        }
        expect withParallelAutoCompute(grid)
        let grids = func||() fail
        {
            var trace: Swag.ParallelPlacementTrace
            let map = func||() fail { autoFloatBinaryGridFixture(17, 13) }
            try Swag.traceParallelPlacement(ref trace, map)
            Swag.require(trace.attempted and trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
            Swag.require(trace.gpuFailure.value() is VulkanStartupError)
            Swag.require(parallelAutoComputeStats().compute.submissions == 0)
        }
        expect withParallelAutoCompute(grids)
        let volume = func||() fail
        {
            var trace: Swag.ParallelPlacementTrace
            let map = func||() fail { autoFloatVolumeFixture(5, 7, 9, true) }
            try Swag.traceParallelPlacement(ref trace, map)
            Swag.require(trace.attempted and trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
            Swag.require(trace.gpuFailure.value() is VulkanStartupError)
            Swag.require(parallelAutoComputeStats().compute.submissions == 0)
        }
        expect withParallelAutoCompute(volume)
        Env.exit(0)
    }
}

// Only the native test binary can launch itself as the no-driver peer.
#[Swag.TestTag("native.only")]
#test
{
    var environment = Env.currentEnvironment()
    let missingManifest = Path.combine(Env.executablePath(), "no-binary-grid-icd.json")
    environment.set("VK_DRIVER_FILES", missingManifest.toString())
    environment.set("VK_ICD_FILENAMES", missingManifest.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    environment.remove("DISPLAY")
    environment.remove("WAYLAND_DISPLAY")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoBinaryGridDriverPeer],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
