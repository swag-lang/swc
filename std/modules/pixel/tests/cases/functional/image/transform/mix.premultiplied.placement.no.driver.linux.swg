#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPremultipliedMixDriver = "--pixel-premultiplied-mix-without-driver"

#premain
{
    if Env.hasArgument(NoPremultipliedMixDriver)
    {
        let base = premultipliedMixInput(.RGBA8, 17, 9, 0x7AC12D01)
        let overlay = premultipliedMixInput(.BGRA8, 7, 5, 0x190E47B)
        let expected = base.mixed(overlay, -2, 1, .SourceOver)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var image = base
            Swag.require((expect image.mix(overlay, -2, 1, .SourceOver, placement)) == .Cpu)
            assertExpandedStorage(ref image, ref expected)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        var forced = base
        let storage = forced.pixels.buffer
        var failure: Swag.Error
        discard catch forced.mix(overlay, -2, 1, .SourceOver, .Gpu) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError and forced.pixels.buffer == storage)
        assertExpandedStorage(ref forced, ref base)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPremultipliedMixDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
