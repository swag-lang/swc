#global private

using Core, Core.Math

// Cubes small enough to bake and read back quickly, with every kind of level.
const SmallEnvironment = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 32, sheenSize: 16, sheenSamples: 16, irradianceSize: 8}

// Returns a directory of its own under the temporary directory of the test run.
func freshDirectory()->String
{
    return Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-environment-cache-%{X016}", Guid64.random().value))
}

// Opens `cook` on `directory`, its one tier.
func openTestCook(cook: *Cook.Cache, directory: string)
{
    let tiers: [1] Cook.Tier = [{path: directory}]
    cook.open({tiers: tiers})
}

// Returns an equirectangular sky brighter overhead, with a sun at `sunAzimuth` radians, over a
// darker ground: every face and level of its cubes differs.
func skyImage(sunAzimuth: f32)->Pixel.Image
{
    const Width  = 64
    const Height = 32
    let sun = Vector3{Math.cos(sunAzimuth) * 0.7, 0.6, Math.sin(sunAzimuth) * 0.7}.normalized()

    var result = Pixel.Image.create(Width, Height, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for row in Height
    {
        let theta = (cast(f32, row) + 0.5) / Height * Math.ConstF32.Pi
        for column in Width
        {
            let phi   = ((cast(f32, column) + 0.5) / Width - 0.5) * Math.ConstF32.TwoPi
            let d     = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
            var color = d.y > 0 ? Vector3{0.3, 0.45, 0.9} * (0.5 + d.y) : Vector3{0.15, 0.2, 0.05}
            if d.dot(sun) > 0.98
            {
                color = {30, 28, 25}
            }

            // Pixel.Image stores the bottom row first.
            let index = cast(u64, (Height - 1 - row) * Width + column) * 3
            texels[index]     = color.x
            texels[index + 1] = color.y
            texels[index + 2] = color.z
        }
    }

    return result
}

// Requires two levels of textures to hold the same texels, bit for bit.
func requireSameTexels(gpu: IDevice, left, right: TextureView)
{
    let a = expect Prism.readTexture(gpu, left)
    let b = expect Prism.readTexture(gpu, right)
    Swag.require(a.width == b.width and a.height == b.height and a.pixels.count == b.pixels.count)
    Swag.require(Memory.compare(unwrap a.pixels.buffer, unwrap b.pixels.buffer, a.pixels.count) == 0, "a cached texture differs from the baked one")
}

// Requires two environments to hold the same cubes and harmonics, bit for bit.
func requireSameEnvironment(gpu: IDevice, left, right: *const Environment)
{
    requireSameTexels(gpu, {left.irradiance}, {right.irradiance})
    let leftCubes:  [3] CubeMap = [left.radiance, left.specular, left.sheen]
    let rightCubes: [3] CubeMap = [right.radiance, right.specular, right.sheen]
    for index in 3
    {
        let a = leftCubes[index]
        let b = rightCubes[index]
        Swag.require(a.size == b.size and a.levels == b.levels)
        for level in a.levels
        {
            for face in 6
            {
                requireSameTexels(gpu, {a.texture, level, face}, {b.texture, level, face})
            }
        }
    }
}

// Rewrites the file at `path` with `change` applied to its bytes.
func rewriteFile(path: string, change: func||(*Array!{u8}))
{
    var bytes = expect File.readAllBytes(path)
    change(ref bytes)
    discard expect File.writeAllBytes(path, bytes.toSlice())
}

// A baker with a cache directory writes the BRDF table and each environment it bakes there; a
// second baker reads them back, without baking, and they match an uncached bake bit for bit.
// Other options are another environment, baked and written beside the first.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let directory = freshDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openTestCook(ref cook, directory)
    let image = skyImage(0.8)

    var plain     = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64})
    let reference = expect plain.bake(image, SmallEnvironment)
    Swag.require(not plain.cache.enabled())

    var hud: DebugDraw.Hud
    var activity = ViewActivityLog{hud: ref hud}
    var first    = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    first.activity = ref activity
    Swag.require(first.cache.stats.reads == 0 and first.cache.stats.writes == 1)
    let baked = expect first.bake(image, SmallEnvironment)
    Swag.require(first.cache.stats.reads == 0 and first.cache.stats.writes == 2)
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0)
    let progress = ref activity.cooks[cast(u32, ViewCook.Environment)]
    Swag.require(progress.cooking == 0 and progress.cooked == 1 and progress.failed == 0)
    first.cache.wait()

    var second = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    second.activity = ref activity
    Swag.require(second.cache.stats.reads == 1 and second.cache.stats.writes == 0)
    let loaded = expect second.bake(image, SmallEnvironment)
    Swag.require(second.cache.stats.reads == 2 and second.cache.stats.writes == 0)
    Swag.require(not hud.hasGroup(PrepareGroup) and hud.lineCount(.BottomRight) == 0 and progress.cooked == 1)

    requireSameEnvironment(gpu, reference, baked)
    requireSameEnvironment(gpu, reference, loaded)
    requireSameTexels(gpu, {plain.brdfTable}, {second.brdfTable})

    var sharper = SmallEnvironment
    sharper.specularSamples = 64
    discard expect second.bake(image, sharper)
    Swag.require(second.cache.stats.reads == 2 and second.cache.stats.writes == 1)
}

// A file written by another version of the format, or under another key, is not read: the
// environment is baked again and its file replaced.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let directory = freshDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openTestCook(ref cook, directory)
    let image = skyImage(0.8)
    let other = skyImage(2.5)

    var baker     = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    let reference = expect baker.bake(image, SmallEnvironment)
    let path      = baker.cache.path(.Environment, baker.environmentKey(image, SmallEnvironment))
    baker.cache.wait()
    Swag.require(File.exists(path))

    // Another version.
    rewriteFile(path, func(bytes: *Array!{u8}) { (unwrap bytes.buffer)[8] += 1 })
    let writes = baker.cache.stats.writes
    let again  = expect baker.bake(image, SmallEnvironment)
    Swag.require(baker.cache.stats.reads == 0 and baker.cache.stats.writes == writes + 1)
    requireSameEnvironment(gpu, reference, again)

    // The file of another image, renamed to the key of this one.
    let otherReference = expect baker.bake(other, SmallEnvironment)
    let otherPath      = baker.cache.path(.Environment, baker.environmentKey(other, SmallEnvironment))
    baker.cache.wait()
    let bytes = expect File.readAllBytes(path)
    discard expect File.writeAllBytes(otherPath, bytes.toSlice())
    let otherAgain = expect baker.bake(other, SmallEnvironment)
    Swag.require(baker.cache.stats.reads == 0 and baker.cache.stats.writes == writes + 3)
    requireSameEnvironment(gpu, otherReference, otherAgain)

    // Both files are whole again.
    discard expect baker.bake(image, SmallEnvironment)
    discard expect baker.bake(other, SmallEnvironment)
    Swag.require(baker.cache.stats.reads == 2 and baker.cache.stats.writes == writes + 3)
}

// A damaged file, whether a stored byte changed or the file was cut short, is not read: the environment
// or the BRDF table is computed again and its file replaced.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let directory = freshDirectory()
    defer catch Directory.delete(directory, true)
    var cook: Cook.Cache
    openTestCook(ref cook, directory)
    let image = skyImage(0.8)

    var first     = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    let reference = expect first.bake(image, SmallEnvironment)
    let path      = first.cache.path(.Environment, first.environmentKey(image, SmallEnvironment))
    first.cache.wait()

    // A byte in the middle of the first chunk of the payload.
    let index = expect Streaming.Pack.Index.load(path)
    let chunk = index.chunk(0)
    let flip  = chunk.fileOffset + chunk.storedSize / 2
    rewriteFile(path, func|flip|(bytes: *Array!{u8}) { (unwrap bytes.buffer)[flip] ^= 0x10 })
    let flipped = expect first.bake(image, SmallEnvironment)
    Swag.require(first.cache.stats.reads == 0 and first.cache.stats.writes == 3)
    requireSameEnvironment(gpu, reference, flipped)

    first.cache.wait()
    rewriteFile(path, func(bytes: *Array!{u8}) { bytes.resize(bytes.count - 16) })
    let truncated = expect first.bake(image, SmallEnvironment)
    Swag.require(first.cache.stats.reads == 0 and first.cache.stats.writes == 4)
    requireSameEnvironment(gpu, reference, truncated)
    first.cache.wait()

    // The BRDF table, cut to its header.
    var tablePath: String
    for file in expect Directory.enumerateFilePaths(directory) where Utf8.startsWith(Path.fileName(deref file), "prism-brdf-")
    {
        tablePath = deref file
    }

    rewriteFile(tablePath, func(bytes: *Array!{u8}) { bytes.resize(Streaming.Pack.HeaderSize) })
    var second = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    Swag.require(second.cache.stats.reads == 0 and second.cache.stats.writes == 1)
    requireSameTexels(gpu, {first.brdfTable}, {second.brdfTable})
    second.cache.wait()

    var third = expect EnvironmentBaker.create(gpu, {brdfTableSize: 16, brdfTableSamples: 64, cache: ref cook})
    Swag.require(third.cache.stats.reads == 1 and third.cache.stats.writes == 0)
    requireSameTexels(gpu, {first.brdfTable}, {third.brdfTable})
}

// A renderer given a cache directory keeps the studio its first frame bakes there, without the
// solar sky, and a second renderer reads it back instead of baking it, once the first has dropped.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let directory = freshDirectory()
    defer catch Directory.delete(directory, true)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)

    var images: [2] Pixel.Image
    for index in 2
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory}})
        renderer.settings.solarSky.enabled = false
        Swag.require(renderer.environments.count == 0)
        var world: RenderWorld
        expect renderer.render(ref world, {}, target, {0, 0, 0, 1})
        Swag.require(renderer.environments.count == 1)
        let stats = renderer.baker.cache.stats
        Swag.require(index == 0 ? (stats.reads == 0 and stats.writes == 2) : (stats.reads == 2 and stats.writes == 0))
        images[index] = expect Prism.readTarget(gpu, target)
    }

    Swag.require(Memory.compare(unwrap images[0].pixels.buffer, unwrap images[1].pixels.buffer, images[0].pixels.count) == 0)
}
