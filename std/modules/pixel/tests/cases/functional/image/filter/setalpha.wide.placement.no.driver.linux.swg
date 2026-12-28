#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPremultipliedAlpha16Driver = "--pixel-wide-alpha-without-driver"

#premain
{
    if Env.hasArgument(NoPremultipliedAlpha16Driver)
    {
        for format in [PixelFormat.GrayAlpha16, .RGBA16]
        {
            let input = premultipliedAlpha16Input(format, 17, 9)
            var expected = input
            expected.setAlpha(73)
            var automatic = input
            Swag.require((expect automatic.setAlpha(73, .Auto)) == .Cpu)
            assertRearrangedImage(ref automatic, ref expected)
            automatic = input
            Swag.require((expect automatic.setChannel(.Alpha, .Color, 73, .Auto)) == .Cpu)
            assertRearrangedImage(ref automatic, ref expected)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        for format in [PixelFormat.GrayAlpha16, .RGBA16]
        {
            let input = premultipliedAlpha16Input(format, 17, 9)
            var forced = input
            let storage = forced.pixels.storage()
            requireError(try forced.setAlpha(73, .Gpu), Gpu.VulkanStartupError)
            requireError(try forced.setChannel(.Alpha, .Color, 73, .Gpu), Gpu.VulkanStartupError)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPremultipliedAlpha16Driver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
