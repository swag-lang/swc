#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPremultipliedGrayscaleDriver = "--pixel-premultiplied-grayscale-without-driver"

#premain
{
    if Env.hasArgument(NoPremultipliedGrayscaleDriver)
    {
        for format in PremultipliedGrayscaleFormats
        {
            let input = premultipliedGrayscaleInput(format, 11, 3)
            var reference = input
            reference.grayscale(0.37)
            for placement in [Swag.ComputePlacement.Cpu, .Auto]
            {
                var image = input
                let storage = image.pixels.buffer
                Swag.require((expect image.grayscale(0.37, placement)) == .Cpu)
                assertExpandedStorage(ref image, ref reference)
                Swag.require(image.pixels.buffer == storage)
            }
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        for format in PremultipliedGrayscaleFormats
        {
            let input = premultipliedGrayscaleInput(format, 11, 3)
            var forced = input
            let storage = forced.pixels.buffer
            var failure: Swag.Error
            discard catch forced.grayscale(0.37, .Gpu) into failure
            Swag.require(failure.value() is Gpu.VulkanStartupError)
            assertExpandedStorage(ref forced, ref input)
            Swag.require(forced.pixels.buffer == storage)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPremultipliedGrayscaleDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
