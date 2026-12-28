#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoWeightedGrayDriver = "--pixel-weighted-gray-without-driver"

#premain
{
    if Env.hasArgument(NoWeightedGrayDriver)
    {
        let input = weightedGrayInput()
        let expectedFit = input.fittedInside(13, 14, .Hamming)
        let expectedCover = input.covered(13, 14, .Area)
        let fit = expect input.fittedInside(13, 14, .Hamming, .Auto)
        let cover = expect input.covered(13, 14, .Area, .Auto)
        Swag.require(fit.placement == .Cpu and cover.placement == .Cpu)
        assertRearrangedImage(ref fit.image, ref expectedFit)
        assertRearrangedImage(ref cover.image, ref expectedCover)

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        var forced = input
        let storage = forced.pixels.storage()
        requireError(try forced.resize(19, 11, .Bilinear, .Gpu), Gpu.VulkanStartupError)
        requireError(try forced.fitInside(13, 14, .Hamming, .Gpu), Gpu.VulkanStartupError)
        requireError(try forced.cover(13, 14, .Area, .Gpu), Gpu.VulkanStartupError)
        assertRearrangedImage(ref forced, ref input)
        Swag.require(forced.pixels.storage() == storage)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoWeightedGrayDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
