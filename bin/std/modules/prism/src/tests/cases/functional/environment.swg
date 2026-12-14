#global if #command == Swag.CompilerCommand.Test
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
func constantImage(radiance: Vector3)->Pixel.Image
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
    let image = expect gpu.readTexture({cube, level: 1, face: 5})
    Swag.require(image.width == 2 and image.height == 2 and image.pixelFormat == .RGBAF32)

    gpu.destroyTexture(cube)
    gpu.destroyTexture(partial)
    gpu.destroyTexture(single)
    Swag.require(device.liveCount() == 0)
}

// A command list records the sampler of each texture binding, texture passes and mip builds.
#test
{
    var commands: Prism.CommandList
    commands.setTexture(2, {5})
    commands.setTexture(3, {5}, {7})
    commands.beginTexturePass({{4}, level: 2, face: 3}, {1, 0, 0, 1})
    commands.endPass()
    commands.generateMipmaps({4})

    Swag.require(commands.commands.count == 5)
    Swag.require(commands.commands[0].sampler.id == 0)
    Swag.require(commands.commands[1].slot == 3 and commands.commands[1].sampler.id == 7)
    with let pass = commands.commands[2]
    {
        Swag.require(.kind == .BeginTexturePass and .texture.id == 4 and .level == 2 and .face == 3)
        Swag.require(.clearColor.x == 1)
    }

    Swag.require(commands.commands[4].kind == .GenerateMipmaps and commands.commands[4].texture.id == 4)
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

        // Binding reads the environment's textures and the baker's table.
        var commands: Prism.CommandList
        environment.intensity = 2
        baker.bind(ref commands, ref environment, 5, 1)
        Swag.require(commands.commands.count == 5)
        Swag.require(commands.commands[0].slot == 5 and commands.commands[0].texture.id == environment.specular.texture.id)
        Swag.require(commands.commands[1].slot == 6 and commands.commands[1].texture.id == environment.irradiance.id)
        Swag.require(commands.commands[2].slot == 7 and commands.commands[2].texture.id == baker.brdfTable.id)
        Swag.require(commands.commands[3].slot == 8 and commands.commands[3].texture.id == environment.sheen.texture.id)
        Swag.require(commands.commands[4].kind == .SetUniforms and commands.commands[4].slot == 1)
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
    let environment = expect baker.bake(Pixel.Image.create(1024, 512, .RGBF32))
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

    var wide        = Pixel.Image.create(512, 256, .RGBF32)
    let environment = expect baker.bake(wide, {specularSamples: 1})
    Swag.require(environment.radiance.size == 128)

    var error: Swag.Error
    discard catch baker.bake(wide, {format: .Rgba8}) into error
    Swag.require(error.value() != null)
    var narrow = Pixel.Image.create(1, 1, .RGBF32)
    var tooSmall: Swag.Error
    discard catch baker.bake(narrow) into tooSmall
    Swag.require(tooSmall.value() != null)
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
