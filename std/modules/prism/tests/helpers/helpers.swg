#global internal

using Core, Core.Math, Gpu.Vulkan

// Tolerance of the floating-point comparisons of the tests.
const Tolerance = 0.0001_f32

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

// Returns a renderer on `device` already lit by the studio, which its first frame would otherwise
// bake, so that what a test counts after its creation comes from the frames and the scene alone.
func studioRenderer(device: Prism.IDevice)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(device, {quality: .Reference})
    expect result.setEnvironment(Prism.Environment.studioImage(), Prism.Renderer.StudioOptions)
    return result
}

// States that the test at `location` stops before its checks because this machine lacks what they
// need: an optional device feature, or worker threads. A passing run that skipped says so.
func reportSkippedCase(location = #callerlocation)
{
    Console.printf("SKIPPED %:%: this machine lacks what the test needs\n", location.fileName, location.lineStart + 1)
}

// Returns once the file system dates a new write later than one made before the call, whatever the
// granularity of its times, so that what a test wrote before and after are ordered.
func waitForFileClock()
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-file-clock-%", Guid128.random()))
    defer catch File.delete(path.toString())
    discard expect File.writeAllText(path.toString(), "before")
    let since = (expect File.info(path.toString())).lastWriteTime
    Threading.waitUntil("the file system clock advances", func|path = ref path, since|()->bool
    {
        discard expect File.writeAllText(path.toString(), "after")
        return (expect File.info(path.toString())).lastWriteTime > since
    })
}

// Returns the path of the fixture `fileName` under the test data directory.
func testFixturePath(fileName: string, loc = #callerlocation)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let path = Path.combine(testSourceRoot(loc), "fixtures", String.toLower(extension[1 to]), fileName)
    Swag.require(File.exists(path))
    return path
}

// Requires the counts every viewer reports for a scene.
func requireCounts(scene: Scene, nodes, meshes, materials, images: u64, triangles: u64)
{
    Swag.require(scene.nodes.count == nodes)
    Swag.require(scene.meshes.count == meshes)
    Swag.require(scene.materials.count == materials)
    Swag.require(scene.images.count == images)
    Swag.require(scene.triangleCount() == triangles)
}

// Requires the world-space box of `scene` to match the one the file declares.
func requireBounds(scene: Scene, min, max: Vector3)
{
    let bounds = scene.bounds()
    Swag.require(bounds.min.isEqualEpsilon(min, 0.001))
    Swag.require(bounds.max.isEqualEpsilon(max, 0.001))
}

// Returns the index of the material named `name`.
func materialNamed(scene: Scene, name: string)->u64
{
    for material, index in scene.materials where material.name == name
    {
        return index
    }

    Swag.require(false)
    return 0
}

// Requires `actual` to equal `expected` within [[Tolerance]].
func requireVector(actual, expected: Vector3)
{
    Swag.require(actual.isEqualEpsilon(expected, Tolerance))
}

// Requires `actual` to equal `expected` within the tolerance of the tests.
func requireNear(actual, expected: f32)
{
    Swag.require(Math.isEqualEpsilon(actual, expected, cast(f32, Tolerance)))
}

// Requires every element of `actual` to equal that of `expected` within `tolerance`.
func requireMatrix(actual, expected: Matrix4x4, tolerance: f32 = Tolerance)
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
func requireTexel(image: Pixel.Image, x, row: s32, expected: Vector4, tolerance: f32 = Tolerance)
{
    let actual = texelAt(image, x, row)
    let values: [4] f32 = [actual.x - expected.x, actual.y - expected.y, actual.z - expected.z, actual.w - expected.w]
    let scales: [4] f32 = [expected.x, expected.y, expected.z, expected.w]
    for index in 4
    {
        if not Math.isFinite(values[index]) or
           Math.abs(values[index]) > tolerance * Math.max(Math.abs(scales[index]), 1)
        {
            Console.printf("texel (%, %): % % % % expected % % % %\n", x, row, actual.x, actual.y, actual.z, actual.w, expected.x, expected.y, expected.z, expected.w)
            Swag.require(false, "a texel differs from its expected value")
        }
    }
}

// Submits `commands` alone to the graphics queue of `device`, and returns the ticket of its work.
func submitList(device: Prism.IDevice, commands: *const Prism.CommandList)->Prism.SubmitTicket fail
{
    let lists: [1] *const Prism.CommandList = [commands]
    return try device.submit(Prism.SubmitDesc{lists: lists})
}

// Records the barriers that order a pass over `target` after an earlier pass over it, which keeps
// what that pass drew.
func orderPasses(commands: *Prism.CommandList, target: Prism.TargetHandle)
{
    commands.barriers([Prism.Barrier.ofTarget(target, .Color, .ColorTarget, .ColorTarget),
                       Prism.Barrier.ofTarget(target, .Depth, .DepthWrite, .DepthWrite)])
}

// Reports whether submitting `commands` to `device` fails.
func failsToSubmit(device: Prism.IDevice, commands: *const Prism.CommandList)->bool
{
    var error: Swag.Error
    discard catch submitList(device, commands) into error
    return error.value() != null
}

// Opens a Vulkan device, by default under the Khronos validation layer, which must be installed,
// and compiling shaders at once rather than drawing with a fallback, so that every frame read back
// is exact.
//
// Fixtures with the default adapter and ray-query options share a native device and its
// compiled pipelines. Fixtures with a different native profile open an independent device.
// A test of the device lifecycle or shader cache calls [[Prism.VulkanDevice.open]].
func openTestDevice(options: Prism.VulkanDeviceOptions = {validation: true, shaderFallbacks: false})->*Prism.VulkanDevice
{
    var opened    = options
    let directory = testShaderDirectory()
    if opened.cacheDirectory.count == 0
    {
        opened.cacheDirectory = directory
    }

    let loader = opened.rayQueries and not opened.requireHardwareCompute ? sharedGpuLoader() : null
    return expect openObservedVulkanDevice(opened, null, loader: loader)
}

var g_TestShaderDirectory: String

// Returns the shader cache of this run of the tests, empty when it starts. A cache kept between
// runs, or the one of the applications of the user, would decide what a run compiles.
func testShaderDirectory()->string
{
    if g_TestShaderDirectory.isEmpty()
    {
        g_TestShaderDirectory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-test-shaders-%{X016}", Guid64.random().value))
    }

    return g_TestShaderDirectory
}

#drop
{
    if not g_TestShaderDirectory.isEmpty()
    {
        catch Directory.delete(g_TestShaderDirectory, true)
    }
}

var g_TestCaptureDirectory: String

// Returns where a test saves the image `name` for a person to look at: a directory of this run,
// which another run of the tests does not write.
func testCapturePath(name: string)->String
{
    if g_TestCaptureDirectory.isEmpty()
    {
        g_TestCaptureDirectory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-captures-%{X016}", Guid64.random().value))
        expect Directory.create(g_TestCaptureDirectory, true)
    }

    return Path.combine(g_TestCaptureDirectory, name)
}

// Requires that the validation layer reported nothing, then closes the device.
func closeTestDevice(device: *Prism.VulkanDevice)
{
    let messages = device.stats().validationMessages
    Prism.VulkanDevice.close(device)
    Swag.require(messages == 0, "the Vulkan validation layer reported messages")
}

// A deterministic stream of numbers from zero to one.
struct TestNoise
{
    state: u32 = 12345
}

impl TestNoise
{
    mtd next()->f32
    {
        .state = .state * #wrap 1664525 + #wrap 1013904223
        return cast(f32, .state >> 8) / cast(f32, 1 << 24)
    }

    mtd range(low, high: f32)->f32 => low + (high - low) * .next()
}

// A world of `count` point and spot lights scattered in front of the camera, with ranges.
func scatteredLights(count: u32)->RenderWorld
{
    var result: #returntype
    var noise:  TestNoise
    for index in count
    {
        var light = Light{kind: index % 3 == 0 ? .Spot : .Point,
                          intensity: noise.range(0.5, 50),
                          range: index % 2 == 0 ? noise.range(0.5, 6) : 0,
                          outerConeAngle: Angle.fromDegrees(noise.range(10, 80))}
        light.innerConeAngle = light.outerConeAngle * 0.5
        let rotation = Quaternion.fromAxisAngle(Vector3{noise.range(-1, 1), noise.range(-1, 1), 0.3}.normalized(), noise.range(0, 6))
        let place    = Matrix4x4.createTRS({noise.range(-20, 20), noise.range(-5, 8), noise.range(-40, 9)}, rotation, {1, 1, 1})
        discard result.addLight(light, place)
    }

    return result
}

// A camera at (0, 2, 10) looking at the origin, 1280 by 720 pixels.
func gridView()->LightView
{
    var result: #returntype
    result.view       = Matrix4x4.createLookAt({0, 2, 10}, {0, 0, 0}, {0, 1, 0})
    result.nearPlane  = 0.1
    result.farPlane   = 60
    result.projection = Matrix4x4.createPerspective(Math.toRadians(cast(f32, 50)), 16.0 / 9.0, result.nearPlane, result.farPlane)
    result.width      = 1280
    result.height     = 720
    return result
}

// Wide lights cover every tile. A short-range lamp between them in slot order reaches only
// part of the view, so the build needs both shared and regular depth slices.
func wideAndCompactLights(world: *RenderWorld, count: u32)->struct {view: LightView, small: LightHandle}
{
    let at = Matrix4x4.createIdentity()
    let wide = Light{kind: .Point, intensity: 1}
    for _ in count / 2
    {
        discard world.addLight(wide, at)
    }

    let small = world.addLight({kind: .Point, intensity: 1, range: 0.1},
                               Matrix4x4.createTranslation({0, 0, -4}))
    for _ in count - count / 2
    {
        discard world.addLight(wide, at)
    }

    var view = gridView()
    view.view = at
    return {view, small}
}

// Returns the lights that reach cluster (`x`, `y`, `slice`), testing every light against the
// cluster box, in GPU order.
func bruteCluster(grid: *const LightGrid, x, y, slice: u32)->Array!{u32}
{
    let near = grid.sliceDepth(slice)
    let far  = grid.sliceDepth(slice + 1)
    func edge(tile, count: u32, tangent, depth: f32)->f32 => (cast(f32, tile) / count * 2 - 1) * tangent * depth

    let minX = Math.min(edge(x, LightGrid.TilesX, grid.tanX, near), edge(x, LightGrid.TilesX, grid.tanX, far))
    let maxX = Math.max(edge(x + 1, LightGrid.TilesX, grid.tanX, near), edge(x + 1, LightGrid.TilesX, grid.tanX, far))
    let minY = Math.min(edge(y, LightGrid.TilesY, grid.tanY, near), edge(y, LightGrid.TilesY, grid.tanY, far))
    let maxY = Math.max(edge(y + 1, LightGrid.TilesY, grid.tanY, near), edge(y + 1, LightGrid.TilesY, grid.tanY, far))

    var result: #returntype
    for bound, index in grid.bounds where bound.visible
    {
        let c  = bound.center
        let dx = Math.max(Math.max(minX - c.x, c.x - maxX), 0)
        let dy = Math.max(Math.max(minY - c.y, c.y - maxY), 0)
        let dz = Math.max(Math.max(near - c.z, c.z - far), 0)
        if dx * dx + dy * dy + dz * dz <= bound.radius * bound.radius
        {
            result.add(grid.localLights[index])
        }
    }

    return result
}

// Requires every cluster of `grid` to list only lights whose bound touches its box, in order.
//
// The grid may list fewer: it also clips each bound to its screen rectangle, which is tighter
// than the box around the cluster's frustum.
func requireClustersWithin(grid: *const LightGrid)
{
    for slice in LightGrid.Slices
    {
        for y in LightGrid.TilesY
        {
            for x in LightGrid.TilesX
            {
                let expected = bruteCluster(grid, x, y, slice)
                var next     = 0_u64
                for light in grid.clusterLights(x, y, slice)
                {
                    while next < expected.count and expected[next] != light
                    {
                        next += 1
                    }

                    Swag.require(next < expected.count, "a cluster lists a light whose bound misses it")
                    next += 1
                }
            }
        }
    }
}

// Returns `count` floats of `buffer` from byte `offset`, copied through readback memory once
// the GPU is idle. The buffer rests in `state` before and after the copy.
func readFloats(gpu: Prism.IDevice, buffer: Prism.BufferHandle, offset, count: u64, state: Prism.ResourceState = .AnyRead)->Array!{f32}
{
    let size     = count * #sizeof(f32)
    let readback = expect gpu.createBuffer(Prism.BufferDesc{size: size, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    var commands: Prism.CommandList
    commands.barrier(Prism.Barrier.ofBuffer(buffer, state, .CopySource))
    commands.copyBuffer(buffer, offset, readback, 0, size)
    commands.barrier(Prism.Barrier.ofBuffer(buffer, .CopySource, state))
    let lists: [1] *const Prism.CommandList = [ref commands]
    expect gpu.wait(expect gpu.submit(Prism.SubmitDesc{lists: lists}))

    expect gpu.invalidateBuffer(readback, 0, size)
    let bytes = expect gpu.mapBuffer(readback)
    var result: Array!{f32}
    result.resize(count)
    Memory.copy(ref result[0], bytes.buffer, size)
    return result
}

// Returns the 8-bit sRGB code of the linear value `x`.
func srgbCode(x: f32)->s32
{
    let clamped = Math.clamp(x, 0, 1)
    let encoded = clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * Math.pow(clamped, 1 / 2.4) - 0.055
    return cast(s32, encoded * 255 + 0.5)
}

// Returns the linear value of the 8-bit sRGB code `code`.
func srgbValue(code: u8)->f32
{
    let encoded = cast(f32, code) / 255
    return encoded <= 0.04045 ? encoded / 12.92 : Math.pow((encoded + 0.055) / 1.055, 2.4)
}

// A directory of the files of one document, deleted when dropped.
struct DocumentFiles
{
    directory: String
    names:     Array!{String}
}

impl DocumentFiles
{
    mtd opDrop()
    {
        for name in .names
        {
            discard catch File.delete(Path.combine(.directory, deref name).toString())
        }

        discard catch Directory.delete(.directory.toString())
    }

    // Writes `bytes` as the file `name` of the directory, and returns its path.
    mtd write(name: string, bytes: [..] const u8)->String
    {
        let path = Path.combine(.directory, name)
        discard expect File.writeAllBytes(path.toString(), bytes)
        .names.add(name)
        return path
    }
}

// Returns an empty directory of its own under the temporary directory.
func documentFiles()->DocumentFiles
{
    var result: #returntype
    result.directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-gltf-deferral-%", Guid128.random()))
    expect Directory.create(result.directory.toString())
    return result
}

// Writes the generated meshopt cube beside its compressed and fallback buffers.
func writeMeshoptCube(files: *DocumentFiles)->String
{
    discard files.write("meshopt-cube-compressed.bin", (expect File.readAllBytes(testFixturePath("meshopt-cube-compressed.bin"))).toSlice())
    discard files.write("meshopt-cube-fallback.bin", (expect File.readAllBytes(testFixturePath("meshopt-cube-fallback.bin"))).toSlice())
    var json = expect File.readAllText(testFixturePath("meshopt-cube.gltf"))
    json.replace("../bin/meshopt-cube-compressed.bin", "meshopt-cube-compressed.bin")
    json.replace("../bin/meshopt-cube-fallback.bin", "meshopt-cube-fallback.bin")

    return files.write("cube.gltf", json.toSlice())
}
