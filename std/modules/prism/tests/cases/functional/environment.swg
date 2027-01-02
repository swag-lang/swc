#global private

using Core, Core.Math

// Returns the commands of `kind` among the last submission of `device`.
func countCommands(device: *const RecordingDevice, kind: Prism.CommandKind)->u32
{
    var result = 0_u32
    for command in device.commands where command.kind == kind
    {
        result += 1
    }

    return result
}

// Returns a small equirectangular image of one radiance.
internal func constantImage(radiance: Vector3)->Pixel.Image
{
    var result = Pixel.Image.create(16, 8, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for index in 16 * 8
    {
        texels[index * 3]     = radiance.x
        texels[index * 3 + 1] = radiance.y
        texels[index * 3 + 2] = radiance.z
    }

    return result
}

// Returns a black radiance image: a new image has no defined pixels.
func blackImage(width, height: s32)->Pixel.Image
{
    var result = Pixel.Image.create(width, height, .RGBF32)
    Memory.clear(result.pixels.storage(), result.byteCount)
    return result
}

// Texel sizes follow the formats, and a cube needs square faces with six faces of pixels.
#test
{
    Swag.require(Prism.TextureFormat.Rgba8.bytesPerTexel() == 4)
    Swag.require(Prism.TextureFormat.Rgba16Float.bytesPerTexel() == 8)
    Swag.require(Prism.TextureFormat.Rgba32Float.bytesPerTexel() == 16)
    Swag.require(Prism.TextureFormat.Rg16Float.bytesPerTexel() == 4)

    var device: RecordingDevice
    let gpu:    Prism.IDevice = ref device
    var pixels: [6 * 4 * 4 * 8] u8
    let cube = expect gpu.createTexture({width: 4, height: 4, format: .Rgba16Float, dimension: .Cube}, pixels)
    Swag.require(device.texture(cube.id).levels == 3)
    let partial = expect gpu.createTexture({width: 16, height: 8, format: .Rg16Float, levels: 2, renderable: true}, [])
    Swag.require(device.texture(partial.id).levels == 2)
    let single = expect gpu.createTexture({width: 16, height: 8, mipmaps: false}, [])
    Swag.require(device.texture(single.id).levels == 1)

    // The level of a view sets the size of its pixels: level one of 16 by 8 is 8 by 4.
    var level: [8 * 4 * 4] u8
    expect gpu.writeTexture({partial, level: 1}, level)
    Swag.require(device.writes.count == 1 and device.writes[0].level == 1)
    let image = expect Prism.readTexture(gpu, {cube, level: 1, face: 5})
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGBAF32)

    gpu.destroyTexture(cube)
    gpu.destroyTexture(partial)
    gpu.destroyTexture(single)
    Swag.require(device.liveCount() == 0)
}

// A command list records texture passes and mip builds.
#test
{
    var commands: Prism.CommandList
    commands.beginTexturePass({{4}, level: 2, face: 3}, {1, 0, 0, 1})
    commands.endPass()
    commands.generateMipmaps({4})

    Swag.require(commands.commands.count == 3)
    with let pass = commands.commands[0]
    {
        Swag.require(.kind == .BeginTexturePass and .texture.id == 4 and .level == 2 and .face == 3)
        Swag.require(.clearColor.x == 1)
    }

    Swag.require(commands.commands[2].kind == .GenerateMipmaps and commands.commands[2].texture.id == 4)
}

// The baker integrates its BRDF table at creation, then bakes an environment in one submission
// of texture passes over every face and level, and releases everything it created.
#test
{
    var device: RecordingDevice
    let gpu:    Prism.IDevice = ref device
    scope
    {
        var baker = expect Prism.EnvironmentBaker.create(gpu, {brdfTableSize: 32, brdfTableSamples: 64})
        Swag.require(device.submissions.count == 1)
        Swag.require(countCommands(ref device, .BeginTexturePass) == 1)
        Swag.require(device.texture(baker.brdfTable.id).format == .Rgba16Float)
        Swag.require(device.texture(baker.brdfTable.id).width == 32)
        Swag.require(device.samplers.count == 3)

        let options     = Prism.EnvironmentOptions{cubeSize: 32, specularSize: 64, specularLowestSize: 8, specularSamples: 16, irradianceSize: 8}
        var environment = expect baker.bake(constantImage({1, 1, 1}), options)
        Swag.require(device.submissions.count == 2)

        // The specular cube is no larger than the radiance cube: 32, 16 and 8 texels.
        Swag.require(environment.radiance.size == 32 and environment.radiance.levels == 6)
        Swag.require(environment.specular.size == 32 and environment.specular.levels == 3)
        Swag.require(device.texture(environment.specular.texture.id).dimension == .Cube)
        Swag.require(device.texture(environment.irradiance.id).width == 9)

        // The sheen cube shares the specular cube's levels: 32, 16 and 8 texels.
        Swag.require(environment.sheen.size == 32 and environment.sheen.levels == 3)

        // Six faces from the image, six per specular and sheen level, one projection.
        Swag.require(countCommands(ref device, .BeginTexturePass) == 6 + 6 * 3 + 6 * 3 + 1)
        Swag.require(countCommands(ref device, .GenerateMipmaps) == 1)
        Swag.require(countCommands(ref device, .Draw) == 6 + 6 * 3 + 6 * 3 + 1)

        // The record names the environment's maps and the baker's table and samplers in the tables.
        environment.intensity = 2
        let record = baker.record(ref environment)
        Swag.require(record.maps[0] == environment.specular.entry.index and record.maps[1] == environment.irradianceEntry.index)
        Swag.require(record.maps[2] != 0 and record.maps[3] == environment.sheen.entry.index)
        Swag.require(record.maps[0] != 0 and record.maps[1] != 0 and record.maps[3] != 0)
        Swag.require(record.samplers[0] != 0 and record.samplers[1] != 0)
        Swag.require(record.params.x == 2 and record.params.y == 3 and record.params.z == 3)
        let uniforms = environment.uniforms()
        Swag.require(uniforms.params.x == 2 and uniforms.params.y == 3 and uniforms.params.z == 3)
        Swag.require(uniforms.rotation.transformDirection({1, 0, 0}).isEqualEpsilon({1, 0, 0}, Tolerance))
    }

    Swag.require(device.liveCount() == 0)
}

// The specular cube of the default settings costs less than twice its sharpest prefiltered level:
// that level takes 256 GGX samples per texel, each rougher level, a quarter of the texels, twice
// as many. The Sample Viewer's 1024 samples on every level cost almost three times as much.
#test
{
    var device: RecordingDevice
    let gpu:    Prism.IDevice = ref device
    var baker       = expect Prism.EnvironmentBaker.create(gpu, {brdfTableSize: 8, brdfTableSamples: 8})
    let environment = expect baker.bake(blackImage(1024, 512))
    Swag.require(environment.specular.size == 256 and environment.specular.levels == 5)

    // Samples taken by the draws into the specular cube, per level; the second integer of the
    // push constants of a filter pass is its sample count.
    var perLevel: [5] u64
    var level = Swag.U32.Max
    for command in device.commands
    {
        if command.kind == .BeginTexturePass
        {
            level = command.texture.id == environment.specular.texture.id ? command.level : Swag.U32.Max
        }
        else if command.kind == .SetPushConstants and level != Swag.U32.Max
        {
            let size   = cast(u64, environment.specular.size >> level)
            let config = cast([*] const s32, ref device.uniforms[command.dataOffset])
            perLevel[level] += size * size * cast(u64, config[1])
        }
    }

    // Six faces of 128 by 128 texels take 256 samples each.
    Swag.require(perLevel[0] == 0 and perLevel[1] == 6 * 128 * 128 * 256)
    Swag.require(perLevel[0] + perLevel[1] + perLevel[2] + perLevel[3] + perLevel[4] < 2 * perLevel[1])
}

// The default cube size follows the image width, and bad settings fail before any work.
#test
{
    var device: RecordingDevice
    let gpu:    Prism.IDevice = ref device
    var baker = expect Prism.EnvironmentBaker.create(gpu, {brdfTableSize: 8, brdfTableSamples: 8})

    var wide        = blackImage(512, 256)
    let environment = expect baker.bake(wide, {specularSamples: 1})
    Swag.require(environment.radiance.size == 128)

    requireError(try baker.bake(wide, {format: .Rgba8}))
    var narrow = blackImage(1, 1)
    requireError(try baker.bake(narrow))
}

// A rotation turns world directions into the environment by its inverse.
#test
{
    var device: RecordingDevice
    var environment = Prism.Environment{device: ref device}
    environment.rotation = Quaternion.fromAxisAngle({0, 1, 0}, Math.ConstF32.PiBy2)
    let rotated = environment.uniforms().rotation
    let forward = Matrix4x4.createTRS({}, environment.rotation, {1, 1, 1})
    Swag.require(rotated.transformDirection(forward.transformDirection({1, 0, 0})).isEqualEpsilon({1, 0, 0}, Tolerance))
}

// Bakes without a cache still share the active asset-cook budget. A refusal
// happens before the bake creates or submits any new work on the device.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    const Limit = 4 * 1024 * 1024_u64
    var baker = expect EnvironmentBaker.create(gpu, {brdfTableSize: 8, brdfTableSamples: 4, cookMemoryBudget: Limit})
    var cache: Cook.Cache
    cache.open({cookMemoryBudget: Limit})
    var competing = cache.reserveCookMemory(Limit)
    let before = device.submissions.count
    let image = constantImage({1, 1, 1})
    let options = EnvironmentOptions{cubeSize: 8, specularSize: 8, sheenSize: 8, irradianceSize: 4}
    requireError(try baker.bake(image, options), Cook.MemoryBudgetError)
    Swag.require(device.submissions.count == before)
    competing = {}
    let result = expect baker.bake(image, options)
    Swag.require(result.radiance.size == 8 and cache.reserveCookMemory(Limit).hasValue())
}

// Cached lighting and BRDF data are usable below the bake workspace budget.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let image = constantImage({0.7, 0.3, 0.2})
    let options = EnvironmentOptions{cubeSize: 8, specularSize: 8, sheenSize: 8, irradianceSize: 4}
    for limit in [4 * 1024 * 1024_u64, 256 * 1024_u64]
    {
        var cache: Cook.Cache
        cache.open({tiers: [{path: directory}], cookMemoryBudget: limit})
        var baker = expect EnvironmentBaker.create(gpu, {cache: ref cache, brdfTableSize: 8, brdfTableSamples: 4})
        let result = expect baker.bake(image, options)
        Swag.require(result.radiance.size == 8)
        baker.cache.wait()
        if limit < 1024 * 1024
        {
            Swag.check(baker.cache.stats.reads == 2 and cache.stats().otherCookLimited == 0)
        }
    }
}

// Returns a cubemap whose faces each have one color, in the shape `columns` by `rows`. `places`
// gives the squares of +X, -X, +Y, -Y, +Z and -Z from the top left.
func cubeImage(columns, rows: s32, places: [6] struct {column, row: s32})->Pixel.Image
{
    const Size = 4
    var result = blackImage(columns * Size, rows * Size)
    let texels = cast([*] Vector3, result.pixels.storage())
    for place, face in places
    {
        for index in Size * Size
        {
            let row = result.height - 1 - (place.row * Size + index / Size)
            texels[row * result.width + place.column * Size + index % Size] = {cast(f32, face) + 1, 0, 0}
        }
    }

    return result
}

// Returns the face that a panorama shows toward a direction, as [[cubeImage]] numbers it.
func faceToward(panorama: Pixel.Image, direction: Vector3)->f32
{
    let azimuth   = Math.atan2(direction.z, direction.x) / Math.ConstF32.TwoPi + 0.5
    let elevation = Math.acos(-direction.y) / Math.ConstF32.Pi
    let column    = Math.min(cast(s32, azimuth * cast(f32, panorama.width)), panorama.width - 1)
    let row       = Math.min(cast(s32, elevation * cast(f32, panorama.height)), panorama.height - 1)
    let texels    = cast([*] const Vector3, panorama.pixels.storage())
    return texels[row * panorama.width + column].x - 1
}

// Every shape of a cubemap image puts its faces at the same directions: the front of the pictures
// along -Z, and their right along +X.
#test
{
    let images: [4] Pixel.Image = [cubeImage(6, 1, [{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {5, 0}]),
                                   cubeImage(1, 6, [{0, 0}, {0, 1}, {0, 2}, {0, 3}, {0, 4}, {0, 5}]),
                                   cubeImage(4, 3, [{2, 1}, {0, 1}, {1, 0}, {1, 2}, {1, 1}, {3, 1}]),
                                   cubeImage(3, 4, [{2, 1}, {0, 1}, {1, 0}, {1, 2}, {1, 1}, {1, 3}])]
    let directions: [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, -1}, {0, 0, 1}]
    for ref image in images
    {
        Swag.require(Prism.Environment.isCubeImage(image))
        let panorama = expect Prism.Environment.cubePanorama(image)
        Swag.require(panorama.width == 16 and panorama.height == 8 and panorama.pixelFormat == .RGBF32)
        for direction, face in directions
        {
            Swag.require(faceToward(panorama, direction) == cast(f32, face))
        }
    }

    // Other axes turn the faces, here to a world whose Z axis points up.
    let turned = expect Prism.Environment.cubePanorama(images[0], {right: {1, 0, 0}, top: {0, 0, 1}, front: {0, 1, 0}})
    Swag.require(faceToward(turned, {0, 0, 1}) == 2 and faceToward(turned, {0, 1, 0}) == 4)

    Swag.require(not Prism.Environment.isCubeImage(blackImage(16, 8)))
    let flat = catch Prism.Environment.cubePanorama(blackImage(16, 8)) orelse Pixel.Image{}
    Swag.require(not flat.isValid())
}

// The pictures of the faces are not mirrored, and six images give the panorama of one.
#test
{
    const Size = 8
    var faces: [6] Pixel.Image
    for ref face in faces
    {
        deref face = blackImage(Size, Size)
    }

    // A light at the top right of the front.
    let front = cast([*] Vector3, faces[4].pixels.storage())
    for index in 4
    {
        front[(Size - 1 - index / 2) * Size + Size - 1 - index % 2] = {1, 1, 1}
    }

    let panorama = expect Prism.Environment.cubePanorama(faces)
    Swag.require(faceToward(panorama, Vector3{0.8, 0.8, -1}.normalized()) > -0.1)
    Swag.require(faceToward(panorama, Vector3{-0.8, 0.8, -1}.normalized()) == -1)
    Swag.require(faceToward(panorama, Vector3{0.8, -0.8, -1}.normalized()) == -1)
    Swag.require(faceToward(panorama, Vector3{0.8, 0.8, 1}.normalized()) == -1)

    faces[3] = blackImage(Size, Size + 1)
    let uneven = catch Prism.Environment.cubePanorama(faces) orelse Pixel.Image{}
    Swag.require(not uneven.isValid())
}
