#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Evaluates the image-based lighting chunk once per column of a 4 by 1 texture.
const ProbeFragment = """
    out vec4 fragment;

    void main()
    {
        vec3 n      = normalize(vec3(0.3, 0.8, -0.5));
        vec3 v      = normalize(vec3(0.1, 0.6, 0.2));
        int  column = int(gl_FragCoord.x);
        vec3 value;
        if (column == 0)
            value = iblDiffuseLight(n);
        else if (column == 1)
            value = iblSpecularLight(n, v, 0.6);
        else if (column == 2)
            value = iblGgxFresnel(n, v, 0.6, vec3(1.0), 1.0);
        else
            value = iblMetallicRoughness(n, v, vec3(1.0), 0.0, 0.6, vec3(0.04), 1.0);
        fragment = vec4(value, 1.0);
    }
    """

const FullScreenVertex = """
    #version 450
    void main() { gl_Position = vec4(vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0, 0.0, 1.0); }
    """

// Returns an equirectangular image whose texels take the color `paint` gives their direction,
// as `u` from left to right and `v` from the top row.
func equirectImage(width, height: s32, paint: func||(f32, f32)->Vector3)->Pixel.Image
{
    var result = Pixel.Image.create(width, height, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for row in height
    {
        for column in width
        {
            let color = paint((cast(f32, column) + 0.5) / cast(f32, width), (cast(f32, row) + 0.5) / cast(f32, height))

            // Pixel.Image stores the bottom row first.
            let index = cast(u64, (height - 1 - row) * width + column) * 3
            texels[index]     = color.x
            texels[index + 1] = color.y
            texels[index + 2] = color.z
        }
    }

    return result
}

// Returns the split-sum scale and bias of F0 at one point of the BRDF table, integrated on a
// fine grid of light directions instead of by importance sampling.
func referenceBrdf(nv, roughness: f64)->(f64, f64)
{
    const ThetaSteps = 512
    const PhiSteps   = 1024
    let a2 = roughness * roughness * roughness * roughness
    let vx = Math.sqrt(1 - nv * nv)

    var scale, bias: f64
    let dTheta = Math.ConstF64.PiBy2 / ThetaSteps
    let dPhi   = Math.ConstF64.Pi / PhiSteps
    for i in ThetaSteps
    {
        let theta = (cast(f64, i) + 0.5) * dTheta
        let nl    = Math.cos(theta)
        let sinL  = Math.sin(theta)
        for j in PhiSteps
        {
            // The integrand is symmetric in phi: half the circle counts twice.
            let phi = (cast(f64, j) + 0.5) * dPhi
            let lx  = sinL * Math.cos(phi)
            let ly  = sinL * Math.sin(phi)
            let hx  = vx + lx
            let hy  = ly
            let hz  = nv + nl
            let hl  = Math.sqrt(hx * hx + hy * hy + hz * hz)
            let nh  = hz / hl
            let vh  = (vx * hx + nv * hz) / hl

            let d          = nh * nh * (a2 - 1) + 1
            let ggx        = a2 / (Math.ConstF64.Pi * d * d)
            let visibility = 0.5 / (nl * Math.sqrt(nv * nv * (1 - a2) + a2) + nv * Math.sqrt(nl * nl * (1 - a2) + a2))
            let fc         = Math.pow(1 - vh, 5.0)
            let weight     = ggx * visibility * nl * sinL * dTheta * dPhi * 2
            scale += (1 - fc) * weight
            bias  += fc * weight
        }
    }

    return (scale, bias)
}

// Evaluates a white sheen over a white Lambertian layer, the image-based way, for one pair of
// view cosine and sheen roughness per column of a 4 by 1 texture.
const SheenFurnaceFragment = """
    out vec4 fragment;

    void main()
    {
        const vec2 cases[4] = vec2[4](vec2(0.2, 0.3), vec2(0.5, 0.8), vec2(0.9, 0.5), vec2(0.08, 1.0));
        vec2  point = cases[int(gl_FragCoord.x)];
        vec3  n     = normalize(vec3(0.3, 0.8, -0.5));
        vec3  side  = normalize(cross(n, vec3(0.0, 0.0, 1.0)));
        vec3  v     = point.x * n + sqrt(1.0 - point.x * point.x) * side;
        vec3  sheen = iblSheenLight(n, v, point.y);
        vec3  under = iblDiffuseLight(n) * (1.0 - iblSheenAlbedo(point.x, point.y));
        fragment = vec4(sheen + under, 1.0);
    }
    """

// Returns the masking term of the sheen visibility of Estevez and Kulla, for a cosine and the
// squared sheen roughness `alpha`, from the published fit.
func sheenLambda(cosTheta, alpha: f64)->f64
{
    func fit(x, alpha: f64)->f64
    {
        let t = (1 - alpha) * (1 - alpha)
        let a = 21.5473 + (25.3245 - 21.5473) * t
        let b = 3.82987 + (3.32435 - 3.82987) * t
        let c = 0.19823 + (0.16801 - 0.19823) * t
        let d = -1.97760 + (-1.27393 + 1.97760) * t
        let e = -4.32054 + (-4.85967 + 4.32054) * t
        return a / (1 + b * Math.pow(x, c)) + d * x + e
    }

    if cosTheta < 0.5
    {
        return Math.exp(fit(cosTheta, alpha))
    }

    return Math.exp(2 * fit(0.5, alpha) - fit(1 - cosTheta, alpha))
}

// Returns the directional albedo of a white "Charlie" sheen lobe with the visibility of Estevez
// and Kulla, integrated on a fine grid of light directions instead of by sampling half vectors.
func referenceSheenAlbedo(nv, roughness: f64)->f64
{
    const ThetaSteps = 512
    const PhiSteps   = 1024
    let alpha   = roughness * roughness
    let inverse = 1 / alpha
    let vx      = Math.sqrt(1 - nv * nv)

    var albedo: f64
    let dTheta = Math.ConstF64.PiBy2 / ThetaSteps
    let dPhi   = Math.ConstF64.Pi / PhiSteps
    for i in ThetaSteps
    {
        let theta = (cast(f64, i) + 0.5) * dTheta
        let nl    = Math.cos(theta)
        let sinL  = Math.sin(theta)
        for j in PhiSteps
        {
            // The integrand is symmetric in phi: half the circle counts twice.
            let phi = (cast(f64, j) + 0.5) * dPhi
            let hx  = vx + sinL * Math.cos(phi)
            let hy  = sinL * Math.sin(phi)
            let hz  = nv + nl
            let nh  = hz / Math.sqrt(hx * hx + hy * hy + hz * hz)

            let charlie    = (2 + inverse) * Math.pow(Math.max(1 - nh * nh, 0.0), inverse * 0.5) / (2 * Math.ConstF64.Pi)
            let visibility = Math.min(1 / ((1 + sheenLambda(nv, alpha) + sheenLambda(nl, alpha)) * (4 * nv * nl)), 1.0)
            albedo += charlie * visibility * nl * sinL * dTheta * dPhi * 2
        }
    }

    return albedo
}

// A constant environment, read from a Radiance file, stays that constant through every step: the
// radiance cube, every level of the specular cube, the band-zero spherical harmonic alone, and
// the shader functions, whose GGX reflectance of a white metal conserves energy exactly.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let radiance = Vector3{0.25, 0.5, 1}
    let image    = equirectImage(32, 16, func|radiance|(_, _: f32)->Vector3 => radiance)
    let bytes    = expect image.encodeToBytes("sky.hdr")
    let decoded  = expect Pixel.Image.decode("sky.hdr", bytes.toSlice())

    var baker       = expect EnvironmentBaker.create(gpu, {brdfTableSize: 32, brdfTableSamples: 256})
    var options     = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 64, irradianceSize: 8}
    var environment = expect baker.bake(decoded, options)
    Swag.require(environment.specular.levels == 4)

    // RGBE decodes each mantissa at the center of its step, so the file reads slightly above.
    let stored   = cast([*] const f32, decoded.pixels.toSlice().buffer)
    let expected = Vector4{stored[0], stored[1], stored[2], 1}
    Swag.require(Math.abs(expected.x - radiance.x) < 0.01 and Math.abs(expected.z - radiance.z) < 0.01)
    for face in 6
    {
        let cube = expect gpu.readTexture({environment.radiance.texture, 0, face})
        requireTexel(cube, 0, 0, expected, 0.002)
        requireTexel(cube, 17, 9, expected, 0.002)
        for level in environment.specular.levels
        {
            let specular = expect gpu.readTexture({environment.specular.texture, level, face})
            let last     = specular.width - 1
            requireTexel(specular, 0, 0, expected, 0.002)
            requireTexel(specular, last, last, expected, 0.002)
            requireTexel(specular, last / 2, last, expected, 0.002)
        }
    }

    // A constant radiance projects on the first harmonic only: c times 0.282095 times 4 pi.
    let harmonics = expect gpu.readTexture({environment.irradiance})
    let band0     = 0.282095 * 4 * Math.ConstF32.Pi
    requireTexel(harmonics, 0, 0, {expected.x * band0, expected.y * band0, expected.z * band0, 1}, 0.001)
    for index in 1 until 9
    {
        requireTexel(harmonics, index, 0, {0, 0, 0, 1}, 0.001)
    }

    // The shader functions, with the intensity doubled.
    environment.intensity = 2
    var source = String.from("#version 450\n")
    source += Environment.glslSource()
    source += ProbeFragment
    let blocks: [1] string = [Environment.UniformBlockName]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, source},
                                              uniformBlocks: blocks,
                                              samplers: Environment.SamplerNames,
                                              cullMode: .None,
                                              depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var commands: CommandList
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    baker.bind(ref commands, ref environment, 0, 0)
    commands.draw(3)
    commands.endPass()
    expect gpu.submit(ref commands)

    let lit     = expect gpu.readTexture({output})
    let doubled = Vector4{expected.x * 2, expected.y * 2, expected.z * 2, 1}
    requireTexel(lit, 0, 0, doubled, 0.003)
    requireTexel(lit, 1, 0, doubled, 0.003)
    requireTexel(lit, 2, 0, {1, 1, 1, 1}, 0.003)
    requireTexel(lit, 3, 0, doubled, 0.003)
}

// The image maps to the cube as the glTF Sample Viewer maps it: the top row to +Y, the center
// column to +X, a quarter right of it to +Z, and the first row of face +X looks up.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let sky    = Vector3{1, 1, 0}
    let ground = Vector3{0, 0, 0.25}
    let paint  = func(u, v: f32)->Vector3
    {
        // Sky above, ground below, then four quarters of the horizon: +X red, +Z green, -Z blue,
        // -X white.
        var result = Vector3{1, 1, 1}
        if v < 0.3
        {
            result = {1, 1, 0}
        }
        else if v > 0.7
        {
            result = {0, 0, 0.25}
        }
        else if u >= 0.375 and u < 0.625
        {
            result = {1, 0, 0}
        }
        else if u >= 0.625 and u < 0.875
        {
            result = {0, 1, 0}
        }
        else if u >= 0.125 and u < 0.375
        {
            result = {0, 0, 1}
        }

        return result
    }

    var baker       = expect EnvironmentBaker.create(gpu, {brdfTableSize: 4, brdfTableSamples: 4})
    let environment = expect baker.bake(equirectImage(64, 32, paint), {cubeSize: 16, specularSize: 16, specularSamples: 4, irradianceSize: 4})

    func center(gpu: IDevice, cube: TextureHandle, face: u32)->Pixel.Image => expect gpu.readTexture({cube, 0, face})
    let cube = environment.radiance.texture
    requireTexel(center(gpu, cube, 0), 7, 7, {1, 0, 0, 1}, 0.002)
    requireTexel(center(gpu, cube, 1), 7, 7, {1, 1, 1, 1}, 0.002)
    requireTexel(center(gpu, cube, 2), 7, 7, {sky.x, sky.y, sky.z, 1}, 0.002)
    requireTexel(center(gpu, cube, 3), 7, 7, {ground.x, ground.y, ground.z, 1}, 0.002)
    requireTexel(center(gpu, cube, 4), 7, 7, {0, 1, 0, 1}, 0.002)
    requireTexel(center(gpu, cube, 5), 7, 7, {0, 0, 1, 1}, 0.002)
    requireTexel(center(gpu, cube, 0), 7, 0, {sky.x, sky.y, sky.z, 1}, 0.002)
    requireTexel(center(gpu, cube, 0), 7, 15, {ground.x, ground.y, ground.z, 1}, 0.002)

    // Brighter above than below: the linear harmonic along +Y is positive in red and green.
    let harmonics = expect gpu.readTexture({environment.irradiance})
    let up        = texelAt(harmonics, 1, 0)
    Swag.require(up.x > 0.1 and up.y > 0.1)
}

// The split-sum table matches an independent integration of the same BRDF.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    const Size = 32
    let baker = expect EnvironmentBaker.create(gpu, {brdfTableSize: Size, brdfTableSamples: 1024})
    let table = expect gpu.readTexture({baker.brdfTable})
    Swag.require(table.width == Size and table.height == Size)

    // Columns are the cosine between view and normal, rows the perceptual roughness.
    let columns: [4] s32 = [24, 31, 8, 16]
    let rows:    [4] s32 = [16, 31, 24, 10]
    for index in 4
    {
        let column        = columns[index]
        let row           = rows[index]
        let (scale, bias) = referenceBrdf((cast(f64, column) + 0.5) / Size, (cast(f64, row) + 0.5) / Size)
        let texel         = texelAt(table, column, row)
        if Math.abs(texel.x - scale) > 0.01 or Math.abs(texel.y - bias) > 0.01
        {
            Console.printf("BRDF table (%, %): % % expected % %\n", column, row, texel.x, texel.y, scale, bias)
            Swag.require(false, "the BRDF table differs from the reference")
        }
    }

    // A smooth surface seen head-on reflects everything: the scale is one and the bias zero.
    let smooth = texelAt(table, Size - 1, 0)
    Swag.require(Math.abs(smooth.x + smooth.y - 1) < 0.01 and smooth.y < 0.01)
}

// The sheen albedo of the BRDF table matches an independent integration of the lobe the punctual
// lights evaluate, and never exceeds one where the visibility fit overshoots.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    const Size = 32
    let baker = expect EnvironmentBaker.create(gpu, {brdfTableSize: Size, brdfTableSamples: 1024})
    let table = expect gpu.readTexture({baker.brdfTable})

    // Columns are the cosine between view and normal, rows the sheen roughness.
    let columns: [4] s32 = [6, 16, 28, 16]
    let rows:    [4] s32 = [12, 22, 31, 31]
    for index in 4
    {
        let column   = columns[index]
        let row      = rows[index]
        let expected = referenceSheenAlbedo((cast(f64, column) + 0.5) / Size, (cast(f64, row) + 0.5) / Size)
        let texel    = texelAt(table, column, row)
        if Math.abs(texel.w - expected) > 0.01
        {
            Console.printf("sheen albedo (%, %): % expected %\n", column, row, texel.w, expected)
            Swag.require(false, "the sheen albedo differs from the reference")
        }
    }

    for row in Size
    {
        for column in Size
        {
            let albedo = texelAt(table, column, row).w
            Swag.require(albedo >= 0 and albedo <= 1, "a sheen reflects more light than it receives")
        }
    }
}

// A white furnace: under a constant environment, a white sheen over a white Lambertian layer
// reflects the environment unchanged, the sheen giving back exactly the light the layer under it
// loses, at any view angle and sheen roughness.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let radiance = Vector3{0.25, 0.5, 1}
    let image    = equirectImage(32, 16, func|radiance|(_, _: f32)->Vector3 => radiance)
    let bytes    = expect image.encodeToBytes("sky.hdr")
    let decoded  = expect Pixel.Image.decode("sky.hdr", bytes.toSlice())
    let stored   = cast([*] const f32, decoded.pixels.toSlice().buffer)
    let expected = Vector4{stored[0], stored[1], stored[2], 1}

    var baker       = expect EnvironmentBaker.create(gpu, {brdfTableSize: 32, brdfTableSamples: 256})
    var options     = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 64, sheenSize: 32, irradianceSize: 8}
    var environment = expect baker.bake(decoded, options)

    var source = String.from("#version 450\n")
    source += Environment.glslSource()
    source += SheenFurnaceFragment
    let blocks: [1] string = [Environment.UniformBlockName]
    let pipeline = expect gpu.createPipeline({shaders: {FullScreenVertex, source},
                                              uniformBlocks: blocks,
                                              samplers: Environment.SamplerNames,
                                              cullMode: .None,
                                              depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var commands: CommandList
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    baker.bind(ref commands, ref environment, 0, 0)
    commands.draw(3)
    commands.endPass()
    expect gpu.submit(ref commands)

    let lit = expect gpu.readTexture({output})
    for column in 4
    {
        requireTexel(lit, column, 0, expected, 0.003)
    }
}
