#global if #command == Swag.CompilerCommand.Test
#global internal

using Core, Core.Math

// Tolerance of the floating-point comparisons of the tests.
const Tolerance = 0.0001

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases" or Path.fileName(directory) == "helpers"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases or helpers")
    return ""
}

// Returns the path of the fixture `fileName` under the test data directory.
func testFixturePath(fileName: string, loc = #callerlocation)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let fixtureRoot   = Path.combine(testSourceRoot(loc), "fixtures")
    let extensionRoot = Path.combine(fixtureRoot, String.toLower(extension[1 to]))
    let path          = Path.combine(extensionRoot, fileName)
    Swag.require(File.exists(path))
    return path
}

// Requires `actual` to equal `expected` within [[Tolerance]].
func requireVector(actual, expected: Vector3)
{
    Swag.require(actual.isEqualEpsilon(expected, Tolerance))
}

// Requires every element of `actual` to equal that of `expected` within `tolerance`.
func requireMatrix(actual, expected: Matrix4x4, tolerance: f32 = cast(f32, Tolerance))
{
    for row in 4
    {
        for column in 4
        {
            Swag.require(Math.abs(actual.m[row, column] - expected.m[row, column]) <= tolerance)
        }
    }
}

// Returns the message of the failure that decoding `bytes` from memory reports.
func decodeBytesFailure(bytes: [..] const u8, options: ImportOptions = {}, baseDirectory: maybe string = null)->String
{
    var error: Swag.Error
    discard catch Scene.decode(bytes, "", baseDirectory, options) into error
    Swag.require(error.value() != null)
    return Errors.message(error.value())
}

// Returns the message of the failure that decoding the glTF document `json` reports.
func decodeFailure(json: string, options: ImportOptions = {}, baseDirectory: maybe string = null)->String
{
    return decodeBytesFailure(json, options, baseDirectory)
}

// Returns the bytes of the values of `values`.
func bytesOf(values: [..] const f32)->[..] const u8
{
    return Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(f32))
}

// Returns texel `x` of row `row` of an RGBAF32 image read from a texture, row zero being the
// first row of the texture.
func texelAt(image: Pixel.Image, x, row: s32)->Vector4
{
    Swag.require(image.pixelFormat == .RGBAF32 and x < image.width and row < image.height)
    let texels = cast([*] const f32, image.pixels.toSlice().buffer)
    let index  = cast(u64, (image.height - 1 - row) * image.width + x) * 4
    return {texels[index], texels[index + 1], texels[index + 2], texels[index + 3]}
}

// Requires texel `x` of row `row` of `image` to equal `expected` within [[Tolerance]], relative
// to the magnitude of each channel above one.
func requireTexel(image: Pixel.Image, x, row: s32, expected: Vector4, tolerance: f32 = cast(f32, Tolerance))
{
    let actual = texelAt(image, x, row)
    let values: [4] f32 = [actual.x - expected.x, actual.y - expected.y, actual.z - expected.z, actual.w - expected.w]
    let scales: [4] f32 = [expected.x, expected.y, expected.z, expected.w]
    for index in 4
    {
        if Math.abs(values[index]) > tolerance * Math.max(Math.abs(scales[index]), 1)
        {
            Console.printf("texel (%, %): % % % % expected % % % %\n", x, row, actual.x, actual.y, actual.z, actual.w, expected.x, expected.y, expected.z, expected.w)
            Swag.require(false, "a texel differs from its expected value")
        }
    }
}

// Reports whether submitting `commands` to `device` fails.
func failsToSubmit(device: Prism.IDevice, commands: *const Prism.CommandList)->bool
{
    var error: Swag.Error
    discard catch device.submit(commands) into error
    return error.value() != null
}

// Opens the Vulkan device under the Khronos validation layer, which must be installed.
func openTestDevice()->*Prism.VulkanDevice
{
    return expect Prism.VulkanDevice.open({validation: true})
}

// Requires that the validation layer reported nothing, then closes the device.
func closeTestDevice(device: *Prism.VulkanDevice)
{
    let messages = device.stats().validationMessages
    Prism.VulkanDevice.close(device)
    Swag.require(messages == 0, "the Vulkan validation layer reported messages")
}
