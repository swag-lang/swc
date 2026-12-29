#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoWideHistogramDriver = "--pixel-histogram-width-without-driver"

#premain
{
    if Env.hasArgument(NoWideHistogramDriver)
    {
        let input = wideHistogramInput(.RGB16, 11, 5)
        let options = ImageHistogramOptions{thresholds: {0.25, 0.75}}
        let reference = input.histogram(options)
        let automatic = expect input.histogram(options, .Auto)
        Swag.require(automatic.placement == .Cpu)
        assertHistogramsMatch(ref automatic.histogram, ref reference)

        var accumulated = ImageHistogram.create(.RGB16, options.thresholds)
        let added = expect accumulated.add(ref input, {}, .Auto)
        Swag.require(added.completed and added.placement == .Cpu)
        assertHistogramsMatch(ref accumulated, ref reference)

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        var failure: Swag.Error
        discard catch accumulated.add(ref input, {}, .Gpu) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError)
        assertHistogramsMatch(ref accumulated, ref reference)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoWideHistogramDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
