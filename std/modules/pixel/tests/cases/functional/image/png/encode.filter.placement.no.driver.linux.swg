#global if #os == Swag.TargetOs.Linux
#global private

using Core

const NoPngEncodeFilterDriver = "--pixel-png-encode-without-driver"

#premain
{
    if Env.hasArgument(NoPngEncodeFilterDriver)
    {
        let image = pngFilterPlacementImage(.RGB8, 17, 9)
        let native = expect Png.encodeToBytes(image)
        var encoded = expect Png.encodeWithPlacement(image, {filterPlacement: .Auto})
        let bytes = encoded.moveToArray()
        Swag.require(Slice.equals(bytes.toSlice(), native.toSlice()))
        let maps = expect File.readAllText("/proc/self/maps")
        Swag.require(not Utf8.contains(maps.toString(), "libvulkan.so"))

        var failure: Swag.Error
        discard catch Png.encodeWithPlacement(image, {filterPlacement: .Gpu}) into failure
        Swag.require(failure.value() is Gpu.VulkanStartupError)
        Env.exit(0)
    }
}

// Only the native test binary can launch itself as the no-driver peer.
#[Swag.TestTag("native.only")]
#test
{
    var environment = Env.currentEnvironment()
    let unavailable = Path.combine(Env.executablePath(), "no-pixel-test-icd.json")
    environment.set("VK_DRIVER_FILES", unavailable.toString())
    environment.set("VK_ICD_FILENAMES", unavailable.toString())
    environment.remove("VK_ADD_DRIVER_FILES")
    let result = expect Env.runProcess({fileName: Env.executablePath(), arguments: [NoPngEncodeFilterDriver],
                                        environment: ref environment, standardOutput: .Pipe, standardError: .Pipe})
    Swag.require(result.exitCode() == 0, result.standardError())
}
