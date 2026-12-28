#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoImageBatchGrayscaleDriver = "--pixel-image-batch-grayscale-without-driver"

#premain
{
    if Env.hasArgument(NoImageBatchGrayscaleDriver)
    {
        let batch = imageBatchGrayscalePlan(0.37)
        let input = imageBatchGrayscaleInput(.BGRA8)
        let source = input
        let expected = eagerImageBatchGrayscale(ref input, 0.37)
        let counts = expected.histogram()
        var trace: ImageBatchTrace
        let local = expect batch.runWithHistogram(ref input, trace: ref trace)
        Swag.require(local.placement == .Cpu and trace.submissions == 0)
        assertRearrangedImage(ref local.image, ref expected)
        assertHistogramsMatch(ref local.histogram, ref counts)
        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))

        let profile = imageBatchGrayscaleProfile()
        let retried = expect batch.runWithHistogram(ref input, profile: ref profile, trace: ref trace)
        Swag.require(retried.placement == .Cpu and trace.decision.reason == .GpuFailed and trace.submissions == 0)
        Swag.require(trace.fallbackError.value() is Gpu.VulkanStartupError)
        assertRearrangedImage(ref retried.image, ref expected)
        assertHistogramsMatch(ref retried.histogram, ref counts)
        assertRearrangedImage(ref input, ref source)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoImageBatchGrayscaleDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
