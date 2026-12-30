#global #[Swag.StrictSafety]

#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoGrayKernelDriver = "--pixel-gray-kernel-without-driver"

#premain
{
    if Env.hasArgument(NoGrayKernelDriver)
    {
        let input = grayKernelTestImage(.GrayAlpha16, 11, 5)
        let kernel = Image.Kernel.GaussianBlur5x5
        var native = input
        native.applyKernel(kernel)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var image = input
            Swag.require((expect image.applyKernel(kernel, placement)) == .Cpu)
            assertExpandedStorage(ref image, ref native)
        }

        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))
        var forced = input
        let storage = cast(u64, forced.pixels.buffer)
        var failure: Swag.Error
        discard catch forced.applyKernel(kernel, .Gpu) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError and cast(u64, forced.pixels.buffer) == storage)
        assertExpandedStorage(ref forced, ref input)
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
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoGrayKernelDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
