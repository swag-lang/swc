#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPackedAlpha16ConversionDriver = "--pixel-wide-alpha-conversion-without-driver"

#premain
{
    if Env.hasArgument(NoPackedAlpha16ConversionDriver)
    {
        for format in [PixelFormat.GrayAlpha16, .RGBA16]
        {
            let input = packedAlpha16Input(format, 17, 9)
            let expected = input.convertedAlphaTo(.Straight)
            let result = expect input.convertedAlphaTo(.Straight, .Auto)
            Swag.require(result.placement == .Cpu)
            assertRearrangedImage(ref result.image, ref expected)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        for format in [PixelFormat.GrayAlpha16, .RGBA16]
        {
            let input = packedAlpha16Input(format, 17, 9)
            var forced = input
            let storage = forced.pixels.storage()
            requireError(try forced.convertAlphaTo(.Straight, .Gpu), Gpu.VulkanStartupError)
            requireError(try forced.convertedAlphaTo(.Straight, .Gpu), Gpu.VulkanStartupError)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPackedAlpha16ConversionDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
