#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoImageComputeDriverPeer = "--pixel-compute-without-driver"

#premain
{
    if Env.hasArgument(NoImageComputeDriverPeer)
    {
        const Input = [9_u8, 41_u8, 88_u8, 3_u8, 255_u8, 127_u8, 0_u8, 0_u8]
        var image = Image.create(2, 1, .RGBA8, Input)
        var failure: Swag.Error
        discard catch image.invert(.Gpu) into failure
        if failure.value() is Gpu.VulkanStartupError as unavailable
        {
            Swag.require(unavailable.reason == .NoDriver or unavailable.reason == .NoLoader or unavailable.reason == .NoDevice)
        }
        else
        {
            Swag.require(false, "expected a typed Vulkan startup error")
        }
        Swag.require(Slice.equals(image.pixels.toSlice(), Input))

        let actual = expect image.invert(.Auto)
        Swag.require(actual == .Cpu)
        const Expected = [246_u8, 214_u8, 167_u8, 3_u8, 0_u8, 128_u8, 255_u8, 0_u8]
        Swag.require(Slice.equals(image.pixels.toSlice(), Expected))
        Env.exit(0)
    }
}

#test
{
    if Swag.jit()
    {
        return
    }

    var environment     = Env.currentEnvironment()
    let missingManifest = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", missingManifest.toString())
    environment.set("VK_ICD_FILENAMES", missingManifest.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    environment.remove("DISPLAY")
    environment.remove("WAYLAND_DISPLAY")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoImageComputeDriverPeer],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
