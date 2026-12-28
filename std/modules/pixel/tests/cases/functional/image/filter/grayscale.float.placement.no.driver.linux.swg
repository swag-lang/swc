#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoFloatingGrayscaleDriver = "--pixel-floating-grayscale-without-driver"

#premain
{
    if Env.hasArgument(NoFloatingGrayscaleDriver)
    {
        for format in [PixelFormat.RGBF32, .RGBAF32]
        {
            let input = floatingGrayscaleInput(format, 17, 7)
            var expected = input
            expected.grayscale(0.37)
            var automatic = input
            Swag.require((expect automatic.grayscale(0.37, .Auto)) == .Cpu)
            assertRearrangedImage(ref automatic, ref expected)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        for format in [PixelFormat.RGBF32, .RGBAF32]
        {
            let input = floatingGrayscaleInput(format, 17, 7)
            var forced = input
            let storage = forced.pixels.storage()
            requireError(try forced.grayscale(0.37, .Gpu), Gpu.VulkanStartupError)
            assertRearrangedImage(ref forced, ref input)
            Swag.require(forced.pixels.storage() == storage)
        }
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoFloatingGrayscaleDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
