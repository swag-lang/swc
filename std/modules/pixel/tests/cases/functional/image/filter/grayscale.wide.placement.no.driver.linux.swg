#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoWideGrayscaleDriver = "--pixel-grayscale-without-driver"

#premain
{
    if Env.hasArgument(NoWideGrayscaleDriver)
    {
        let input = wideGrayscaleInput(.RGBA16, 11, 3)
        var reference = input
        reference.grayscale(0.37)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var image = input
            Swag.require((expect image.grayscale(0.37, placement)) == .Cpu)
            assertExpandedStorage(ref image, ref reference)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        var forced = input
        var failure: Swag.Error
        discard catch forced.grayscale(0.37, .Gpu) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError)
        assertExpandedStorage(ref forced, ref input)
        Env.exit(0)
    }
}

#[Swag.TestTag("native.only")]
#test
{
    var environment = Env.currentEnvironment()
    let unavailable = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", unavailable.toString())
    environment.set("VK_ICD_FILENAMES", unavailable.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoWideGrayscaleDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
