#global private

using Core, Core.Math

// Reads the environment as the forward passes do, one function in each column.
private const ProbeFragment = #run stageOver("probeSky", [SwagSurface, SwagSurfaceLight], """
    #[Swag.Shader.Fragment]
    func probeSky(push: EnvironmentConstants)->F32x4
    {
        let sky    = Sky{ref push}
        let normal = normalize([0.3, 0.8, -0.5])
        let view   = normalize([0.1, 0.6, 0.2])
        let nv     = clamp(Swag.vecDot(normal, view), 0.0_f32, 1.0_f32)
        let fab    = sky.lobe(nv, 0.6)
        let light  = sky.mirrored(mirrorDirection(normal, view, 0.6, 0), 0.6)
        var value: F32x3
        let column = cast(u32, Swag.Shader.fragmentPosition().x)
        switch column
        {
        case 0: value = sky.diffuse(normal)
        case 1: value = light
        case 2: value = ggxReflectance(fab, splat3(1), 1)
        case 3: value = mixDielectric(sky.diffuse(normal), light, ggxReflectance(fab, splat3(0.04), 1))
        case 4: value = mirrorDirection([0, 1, 0], [1, 0, 0], 0, 1)
        case 5: value = mirrorDirection([0, 1, 0], [1, 0, 0], 1, 1)
        case 6: value = mirrorDirection([0, 1, 0], [1, 0, 0], 1, 0)
        case 7: value = ggxReflectance(sky.lobe(0.25, 0), splat3(0.04), 1)
        default:
            // The sky lobe uses the same display gain on any finish. The uncovered environment keeps its intensity.
            let gain   = column < 11 ? 0.25_f32 : 0.0_f32
            let lobe   = MirrorLobe{normal, column == 9 ? 1.0_f32 : 0.08_f32, 1, 1, 0}
            let probes = ProbeLight{coverage: column == 10 ? 0.0_f32 : 1.0_f32, sky: withAlpha(light * (Pi * gain), 1), displayGain: gain}
            value = mirroredLight(sky, lobe, ref probes, true)
        }

        return withAlpha(value, 1)
    }

    func mixDielectric(diffuse, specular, share: F32x3)->F32x3 => diffuse * (1 - share) + specular * share

    """)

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
private const SheenFurnaceFragment = #run stageOver("probeSheen", [SwagSurface, SwagSurfaceLight], """
    #[Swag.Shader.Fragment]
    func probeSheen(push: EnvironmentConstants)->F32x4
    {
        const Cases: [4] F32x2 = [[0.2, 0.3], [0.5, 0.8], [0.9, 0.5], [0.08, 1]]
        let point  = Cases[cast(u32, Swag.Shader.fragmentPosition().x)]
        let sky    = Sky{ref push}
        let normal = normalize([0.3, 0.8, -0.5])
        let side   = normalize(Swag.vecCross(normal, cast(F32x3, [0, 0, 1])))
        let view   = normal * point.x + side * Swag.sqrt(1 - point.x * point.x)
        let albedo = sky.sheenAlbedo(point.x, point.y)
        return withAlpha(sky.cloth(mirrorDirection(normal, view, point.y, 0), point.y) * albedo + sky.diffuse(normal) * (1 - albedo), 1)
    }

    """)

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
        let cube = expect Prism.readTexture(gpu, {environment.radiance.texture, 0, face})
        requireTexel(cube, 0, 0, expected, 0.002)
        requireTexel(cube, 17, 9, expected, 0.002)
        for level in environment.specular.levels
        {
            let specular = expect Prism.readTexture(gpu, {environment.specular.texture, level, face})
            let last     = specular.width - 1
            requireTexel(specular, 0, 0, expected, 0.002)
            requireTexel(specular, last, last, expected, 0.002)
            requireTexel(specular, last / 2, last, expected, 0.002)
        }
    }

    // A constant radiance projects on the first harmonic only: c times 0.282095 times 4 pi.
    let harmonics = expect Prism.readTexture(gpu, {environment.irradiance})
    let band0     = 0.282095 * 4 * Math.ConstF32.Pi
    requireTexel(harmonics, 0, 0, {expected.x * band0, expected.y * band0, expected.z * band0, 1}, 0.001)
    for index in 1 until 9
    {
        requireTexel(harmonics, index, 0, {0, 0, 0, 1}, 0.001)
    }

    // The shader functions, with the intensity doubled.
    environment.intensity = 2
    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, ProbeFragment, name: "test.probeSky"},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(Shading.EnvironmentConstants))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 12, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.setPushConstants(baker.record(ref environment))
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let lit     = expect Prism.readTexture(gpu, {output})
    let doubled = Vector4{expected.x * 2, expected.y * 2, expected.z * 2, 1}
    requireTexel(lit, 0, 0, doubled, 0.003)
    requireTexel(lit, 1, 0, doubled, 0.003)
    requireTexel(lit, 2, 0, {1, 1, 1, 1}, 0.003)
    requireTexel(lit, 3, 0, doubled, 0.003)

    // At the silhouette a mirror sees the horizon, a fully rough conductor
    // sees the normal, and the dielectric keeps its original reflection.
    requireTexel(lit, 4, 0, {-1, 0, 0, 1}, 0.001)
    requireTexel(lit, 5, 0, {0, 1, 0, 1}, 0.001)
    requireTexel(lit, 6, 0, {-1, 0, 0, 1}, 0.001)

    // For a smooth dielectric V.H equals N.V. The table must apply Schlick once.
    let grazing = 0.04 + 0.96 * 0.75 * 0.75 * 0.75 * 0.75 * 0.75
    requireTexel(lit, 7, 0, {grazing, grazing, grazing, 1}, 0.005)

    let reduced = Vector4{doubled.x * 0.25, doubled.y * 0.25, doubled.z * 0.25, 1}
    requireTexel(lit, 8, 0, reduced, 0.003)
    requireTexel(lit, 9, 0, reduced, 0.003)
    requireTexel(lit, 10, 0, doubled, 0.003)
    requireTexel(lit, 11, 0, {0, 0, 0, 1}, 0.003)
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

    func center(gpu: IDevice, cube: TextureHandle, face: u32)->Pixel.Image => expect Prism.readTexture(gpu, {cube, 0, face})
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
    let harmonics = expect Prism.readTexture(gpu, {environment.irradiance})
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
    let table = expect Prism.readTexture(gpu, {baker.brdfTable})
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

// Returns the direction through point `uv` of cube face `face`, as `cubeDirection` of the filter
// passes gives it.
func cubeDirection(face: u32, u, v: f32)->Vector3
{
    switch face
    {
    case 0: return Vector3{1, -v, -u}.normalized()
    case 1: return Vector3{-1, -v, u}.normalized()
    case 2: return Vector3{u, 1, v}.normalized()
    case 3: return Vector3{u, -1, -v}.normalized()
    case 4: return Vector3{u, -v, 1}.normalized()
    }

    return Vector3{-u, -v, -1}.normalized()
}

// The radiance of every texel of the first level of a cube, with its direction and solid angle.
struct CubeTexels
{
    directions: Array!{Vector3}
    radiance:   Array!{Vector3}
    solidAngle: Array!{f32}
}

func readCubeTexels(gpu: Prism.IDevice, cube: Prism.CubeMap)->CubeTexels
{
    func areaElement(x, y: f32)->f32 => Math.atan2(x * y, Math.sqrt(x * x + y * y + 1))

    var result: CubeTexels
    let size = cast(s32, cube.size)
    let step = 2 / cast(f32, size)
    for face in 6
    {
        let image = expect Prism.readTexture(gpu, {cube.texture, 0, face})
        for row in size
        {
            for column in size
            {
                let x0    = cast(f32, column) * step - 1
                let y0    = cast(f32, row) * step - 1
                let texel = texelAt(image, column, row)
                result.directions.add(cubeDirection(face, x0 + step / 2, y0 + step / 2))
                result.radiance.add({texel.x, texel.y, texel.z})
                result.solidAngle.add(areaElement(x0, y0) - areaElement(x0, y0 + step) - areaElement(x0 + step, y0) + areaElement(x0 + step, y0 + step))
            }
        }
    }

    return result
}

// Returns the radiance the GGX lobe of `roughness` around `n` reflects toward `n`, integrated over
// every texel of `source`: the integral the specular filter estimates, the radiance weighted by
// the distribution of the half vector and the cosine of the light.
func referenceSpecular(source: CubeTexels, n: Vector3, roughness: f32)->Vector3
{
    let a2 = roughness * roughness * roughness * roughness
    var sum:    Vector3
    var weight: f32
    for index in source.directions.count
    {
        let l  = source.directions[index]
        let nl = n.dot(l)
        if nl <= 0
        {
            continue
        }

        let nh = (n + l).normalized().dot(n)
        let d  = nh * nh * (a2 - 1) + 1
        let w  = a2 / (d * d) * nl * source.solidAngle[index]
        sum    += source.radiance[index] * w
        weight += w
    }

    return sum * (1 / weight)
}

// The prefiltered specular cube matches the integral it estimates, computed over every texel of
// the radiance cube, for an environment with a small bright sun: each rough level within 4% in
// root mean square of the reference, and every texel within 15% of its luminance. The Sample
// Viewer's 1024 samples read at the full footprint of a sample err by 5% and 12% in root mean
// square on the two roughest levels.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // A sky brighter overhead, a sun of radiance 40 about 7 degrees wide, a darker green ground.
    let sun   = Vector3{0.5, 0.6, -0.62}.normalized()
    let paint = func|sun|(u, v: f32)->Vector3
    {
        let theta = v * Math.ConstF32.Pi
        let phi   = (u - 0.5) * Math.ConstF32.TwoPi
        let d     = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
        if d.dot(sun) > 0.9925
        {
            return {40, 38, 34}
        }

        return d.y > 0 ? Vector3{0.3, 0.45, 0.9} * (0.5 + d.y) : Vector3{0.15, 0.2, 0.05}
    }

    var baker       = expect EnvironmentBaker.create(gpu, {brdfTableSize: 4, brdfTableSamples: 4})
    let environment = expect baker.bake(equirectImage(128, 64, paint), {cubeSize: 32, specularSize: 32, specularLowestSize: 4})
    Swag.require(environment.specular.levels == 4)

    let source = readCubeTexels(gpu, environment.radiance)
    for level in 1 until environment.specular.levels
    {
        let size      = cast(s32, environment.specular.size >> level)
        let roughness = cast(f32, level) / cast(f32, environment.specular.levels - 1)
        var error, energy, worst: f64
        for face in 6
        {
            let image = expect Prism.readTexture(gpu, {environment.specular.texture, level, face})
            for row in size
            {
                for column in size
                {
                    let u        = (cast(f32, column) + 0.5) / cast(f32, size) * 2 - 1
                    let v        = (cast(f32, row) + 0.5) / cast(f32, size) * 2 - 1
                    let expected = referenceSpecular(source, cubeDirection(face, u, v), roughness)
                    let texel    = texelAt(image, column, row)
                    let actual   = Vector3{texel.x, texel.y, texel.z}
                    let delta    = actual - expected
                    error  += delta.dot(delta)
                    energy += expected.dot(expected)

                    let luminance = Vector3{0.2126, 0.7152, 0.0722}
                    worst = Math.max(worst, cast(f64, Math.abs(delta.dot(luminance)) / expected.dot(luminance)))
                }
            }
        }

        let relative = Math.sqrt(error / energy)
        if relative > 0.04 or worst > 0.15
        {
            Console.printf("specular level %: % in root mean square, % at worst\n", level, relative, worst)
            Swag.require(false, "the specular cube differs from the integral it estimates")
        }
    }
}

// Returns the radiance the "Charlie" sheen lobe of `roughness` around `n` reflects toward `n`,
// integrated over every texel of `source`: the integral the sheen filter estimates, the radiance
// weighted by the distribution of the half vector and the cosine of the light.
func referenceSheen(source: CubeTexels, n: Vector3, roughness: f32)->Vector3
{
    let inverse = 1 / Math.max(roughness * roughness, 1e-6)
    var sum:    Vector3
    var weight: f32
    for index in source.directions.count
    {
        let l  = source.directions[index]
        let nl = n.dot(l)
        if nl <= 0
        {
            continue
        }

        let nh   = (n + l).normalized().dot(n)
        let sinH = Math.sqrt(Math.max(1 - nh * nh, 0))
        let w    = (2 + inverse) * Math.pow(sinH, inverse) * nl * source.solidAngle[index]
        sum    += source.radiance[index] * w
        weight += w
    }

    return sum * (1 / weight)
}

// The prefiltered sheen cube matches the integral it estimates, computed over every texel of the
// radiance cube, for an environment with a small bright sun: with 256 samples, each rough level
// within 12% in root mean square of the reference, and every texel within 45% of its luminance,
// the error of the samples on the sun. Sampling the whole lobe, whose half vectors reflect the
// normal below the horizon all but a few percent of the time, errs by 35% to 60% with 64 samples
// and still 26% on the sharpest level with 8192; the truncated lobe errs by 0.5% with 8192.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    // A sky brighter overhead, a sun of radiance 40 about 7 degrees wide, a darker green ground.
    let sun   = Vector3{0.5, 0.6, -0.62}.normalized()
    let paint = func|sun|(u, v: f32)->Vector3
    {
        let theta = v * Math.ConstF32.Pi
        let phi   = (u - 0.5) * Math.ConstF32.TwoPi
        let d     = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
        if d.dot(sun) > 0.9925
        {
            return {40, 38, 34}
        }

        return d.y > 0 ? Vector3{0.3, 0.45, 0.9} * (0.5 + d.y) : Vector3{0.15, 0.2, 0.05}
    }

    var baker       = expect EnvironmentBaker.create(gpu, {brdfTableSize: 4, brdfTableSamples: 4})
    let environment = expect baker.bake(equirectImage(128, 64, paint), {cubeSize: 32, specularSize: 32, sheenSize: 32, specularLowestSize: 4, sheenSamples: 256})
    Swag.require(environment.sheen.levels == 4)

    let source = readCubeTexels(gpu, environment.radiance)
    for level in 1 until environment.sheen.levels
    {
        let size      = cast(s32, environment.sheen.size >> level)
        let roughness = cast(f32, level) / cast(f32, environment.sheen.levels - 1)
        var error, energy, worst: f64
        for face in 6
        {
            let image = expect Prism.readTexture(gpu, {environment.sheen.texture, level, face})
            for row in size
            {
                for column in size
                {
                    let u        = (cast(f32, column) + 0.5) / cast(f32, size) * 2 - 1
                    let v        = (cast(f32, row) + 0.5) / cast(f32, size) * 2 - 1
                    let expected = referenceSheen(source, cubeDirection(face, u, v), roughness)
                    let texel    = texelAt(image, column, row)
                    let actual   = Vector3{texel.x, texel.y, texel.z}
                    let delta    = actual - expected
                    error  += delta.dot(delta)
                    energy += expected.dot(expected)

                    let luminance = Vector3{0.2126, 0.7152, 0.0722}
                    worst = Math.max(worst, cast(f64, Math.abs(delta.dot(luminance)) / expected.dot(luminance)))
                }
            }
        }

        let relative = Math.sqrt(error / energy)
        if relative > 0.12 or worst > 0.45
        {
            Console.printf("sheen level %: % in root mean square, % at worst\n", level, relative, worst)
            Swag.require(false, "the sheen cube differs from the integral it estimates")
        }
    }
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
    let table = expect Prism.readTexture(gpu, {baker.brdfTable})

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

    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, SheenFurnaceFragment, name: "test.probeSheen"},
                                              cullMode: .None,
                                              depthTest: false,
                                              pushConstantBytes: cast(u32, #sizeof(Shading.EnvironmentConstants))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)

    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.setPushConstants(baker.record(ref environment))
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let lit = expect Prism.readTexture(gpu, {output})
    for column in 4
    {
        requireTexel(lit, column, 0, expected, 0.003)
    }
}

// At grazing incidence G / (4 nl nv) can exceed one. The anisotropic
// expression must converge to Smith GGX when both axes have the same width.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let stage = #run stageOver("probeBrushed", [SwagSurface, SwagSurfaceLight], """
        #[Swag.Shader.Fragment]
        func probeBrushed()->F32x4
        {
            const Alpha = 0.25_f32
            let nv = 0.2 * Swag.Shader.fragmentPosition().x
            let tv = Swag.sqrt(1 - nv * nv)
            return [distributionGgx(DirectAlpha, 1) * Pi * DirectAlpha * DirectAlpha, visibilitySmith(Alpha, nv, nv),
                    visibilityBrushed([tv, 0, nv], [-tv, 0, nv], nv, nv, Alpha, Alpha), distributionBrushed(splat3(0), Alpha, Alpha)]
        }

        const DirectAlpha = 0.001_f32

        """)
    let pipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, stage, name: "test.brushedLobe"}, cullMode: .None, depthTest: false})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 5, height: 1, format: .Rgba32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(output)
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ColorTarget))
    commands.beginTexturePass({output}, {})
    commands.setPipeline(pipeline)
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(output, .ColorTarget, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let image = expect Prism.readTexture(gpu, {output})
    for i in 5
    {
        let nv       = 0.2_f32 * (cast(f32, i) + 0.5)
        let expected = 0.25_f32 / (nv * Math.sqrt(nv * nv * 0.9375 + 0.0625))
        let actual   = texelAt(image, cast(s32, i), 0)
        Swag.require(Math.abs(actual.x - 1) < 0.0001 and actual.w == 0)
        Swag.require(Math.abs(actual.y - expected) < 0.0001 and Math.abs(actual.z - expected) < 0.0001)
    }
}

// The common environment targets are known when the baker prepares its pipelines. Baking the
// default half-float cubes must not specialize them on the first submit; full-float cubes remain
// available as another attachment variant.
#[Swag.TestTag("integration.renderer.vulkan.environmentvariants")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let color = Vector3{0.25, 0.5, 1}
    let image = equirectImage(32, 16, func|color|(_, _: f32)->Vector3 => color)
    var baker = expect EnvironmentBaker.create(gpu, {brdfTableSize: 4, brdfTableSamples: 4})
    var options = EnvironmentOptions{cubeSize: 8, specularSize: 8, specularLowestSize: 4, specularSamples: 4,
                                     irradianceSize: 4, sheenSize: 8, sheenSamples: 4}
    let before = device.stats().variantMisses
    let half = expect baker.bake(image, options)
    Swag.require(device.stats().variantMisses == before, "the first half-float environment specializes its filters")
    let halfFace = expect Prism.readTexture(gpu, {half.radiance.texture, 0, 0})
    requireTexel(halfFace, 2, 2, {color.x, color.y, color.z, 1}, 0.002)

    options.format = .Rgba32Float
    let full = expect baker.bake(image, options)
    let fullFace = expect Prism.readTexture(gpu, {full.radiance.texture, 0, 0})
    requireTexel(fullFace, 2, 2, {color.x, color.y, color.z, 1}, 0.002)
    let warmed = device.stats().variantMisses
    discard expect baker.bake(image, options)
    Swag.require(device.stats().variantMisses == warmed, "the full-float environment creates the same variants again")
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}
