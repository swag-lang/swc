#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const CoverVertex = #run testStage("coverDepth", """
    struct DepthPush
    {
        depth: f32
    }

    #[Swag.Shader.Vertex]
    func coverDepth(push: DepthPush)->ScreenVertex
    {
        let position = coverScreen().position
        return {[position.x, position.y, push.depth, 1]}
    }
    """)

const EmptyFragment = #run testStage("keepDepth", """
    #[Swag.Shader.Fragment]
    func keepDepth() {}
    """)

// Push constants of the comparison shader: the table entries of the shadow map and of its
// comparison sampler.
struct CompareConstants
{
    shadowMap: u32
    sampler:   u32
}

// Compares a reference depth growing along X with a shadow map, texel for texel.
const CompareFragment = #run testStage("compareDepth", """
    struct ComparePush
    {
        shadowMap: u32
        sampler:   u32
    }

    #[Swag.Shader.Fragment]
    func compareDepth(push: ComparePush)->F32x4
    {
        let at = Swag.Shader.fragmentPosition().xy / 4
        return [Swag.Shader.sampleCompare(textureAt(push.shadowMap), samplerAt(push.sampler), at, at.x), 0, 0, 1]
    }
    """)

// Side of the rendered images: odd, so that the center pixel looks along the camera axis.
const LitSize = 33_u32

// Returns a square of side `side` at height `height`, facing up, as one primitive of material zero.
func square(side, height: f32, center: Vector3 = {})->Primitive
{
    var result: #returntype
    result.material = 0
    let half = side * 0.5
    let corners: [4] Vector3 = [{-half, height, -half}, {half, height, -half}, {half, height, half}, {-half, height, half}]
    for corner in corners
    {
        result.positions.add(corner + center)
        result.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    result.indices.add(indices)
    return result
}

// A white rough dielectric ground of 20 meters, and the lights `lights` placed by `places`.
func litGround(lights: [..] const Light, places: [..] const Matrix4x4, occluder: bool = false)->Scene
{
    var result: #returntype
    var mesh:   Mesh
    mesh.primitives.add(square(20, 0))
    if occluder
    {
        mesh.primitives.add(square(1, 1))
    }

    result.meshes.add(#move mesh)
    result.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    result.nodes.add(Node{mesh: 0})
    result.roots.add(0)
    for light, index in lights
    {
        result.lights.add(light)
        var node = Node{light: cast(u32, index), hasMatrix: true}
        node.matrix = places[index]
        result.nodes.add(#move node)
        result.roots.add(cast(u32, result.nodes.count - 1))
    }

    return result
}

// A camera looking almost straight down at `target`, five meters above it.
func overhead(target: Vector3)->OrbitCamera
{
    var result: #returntype
    result.target      = target
    result.distance    = 5
    result.pitch       = Angle.fromDegrees(89)
    result.sceneRadius = 12
    return result
}

// Renders `scene` from `camera` with linear output and no environment light, and returns the
// image, `size` pixels square.
func renderLinear(gpu: IDevice, scene: *const Scene, camera: OrbitCamera, shadows: bool = true, size: u32 = LitSize, maps = ShadowSettings{})->Pixel.Image fail
{
    var renderer = try Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper           = .Clamp
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.shadows              = maps
    renderer.settings.shadows.enabled      = shadows
    try renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)

    let target = try gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return try Prism.readTarget(gpu, target)
}

// Returns the linear red value of the pixel at `x`, `y`, decoded from sRGB.
func linearRed(image: Pixel.Image, x, y: s32)->f32
{
    let code = cast(f32, image.pixelColor(x, y).r) / 255
    return code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)
}

// Returns the radiance a white rough dielectric of normal `n` reflects toward `v` under the
// illuminance `illuminance` from `l`, as the glTF Sample Viewer computes it.
func whiteRough(n, v, l: Vector3, illuminance: f32)->f32
{
    let h        = (l + v).normalized()
    let nl       = Math.clamp(n.dot(l), 0, 1)
    let nv       = Math.clamp(n.dot(v), 0, 1)
    let nh       = Math.clamp(n.dot(h), 0, 1)
    let vh       = Math.clamp(v.dot(h), 0, 1)
    let a2: f32  = 1
    let f        = nh * nh * (a2 - 1) + 1
    let d        = a2 / (Math.ConstF32.Pi * f * f)
    let gv       = nl * Math.sqrt(nv * nv * (1 - a2) + a2)
    let gl       = nv * Math.sqrt(nl * nl * (1 - a2) + a2)
    let fresnel  = 0.04 + 0.96 * Math.pow(1 - vh, 5)
    let diffuse  = 1 / Math.ConstF32.Pi
    let specular = 0.5 / (gv + gl) * d
    return illuminance * nl * (diffuse + (specular - diffuse) * fresnel)
}

// A depth pass clears and draws only its region, and a comparison sampler filters the result.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let shadowMap = expect gpu.createTexture({width: 4, height: 4, format: .Depth32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(shadowMap)
    let depthPipeline = expect gpu.createPipeline({shaders: {CoverVertex, EmptyFragment, name: "test.EmptyFragment"},
                                                   pushConstantBytes: cast(u32, #sizeof(f32)),
                                                   cullMode: .None,
                                                   attachments: {noColor: true, samples: 1},
                                                   depthBias: 1,
                                                   slopeBias: 1})
    defer gpu.destroyPipeline(depthPipeline)

    // The whole map is cleared to one, then the right half gets a depth of a quarter; the bias of
    // a triangle facing the view adds less than a texel can show.
    var commands: CommandList
    commands.barrier(Barrier.ofTexture(shadowMap, .ShaderRead, .DepthWrite))
    commands.beginDepthPass({shadowMap})
    commands.endPass()
    commands.barrier(Barrier.ofTexture(shadowMap, .DepthWrite, .DepthWrite))
    commands.beginDepthPass({shadowMap}, {x: 2, y: 0, width: 2, height: 4}, 1)
    commands.setPipeline(depthPipeline)
    commands.setPushConstants(-0.5_f32)
    commands.draw(3)
    commands.endPass()
    commands.barrier(Barrier.ofTexture(shadowMap, .DepthWrite, .ShaderRead))
    discard expect submitList(gpu, ref commands)

    let depths = expect Prism.readTexture(gpu, {shadowMap})
    requireTexel(depths, 0, 0, {1, 0, 0, 1})
    requireTexel(depths, 1, 3, {1, 0, 0, 1})
    requireTexel(depths, 2, 0, {0.25, 0, 0, 1}, 0.001)
    requireTexel(depths, 3, 3, {0.25, 0, 0, 1}, 0.001)

    // A reference of (x + 0.5) / 4 passes where it is at most the stored depth: every column of
    // the left half, none of the right half.
    let sampler      = expect gpu.createSampler({compare: true, magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
    let mapEntry     = expect gpu.createTextureDescriptor(shadowMap)
    let samplerEntry = expect gpu.createSamplerDescriptor(sampler)
    defer
    {
        gpu.destroyDescriptor(samplerEntry)
        gpu.destroyDescriptor(mapEntry)
        gpu.destroySampler(sampler)
    }

    let comparePipeline = expect gpu.createPipeline({shaders: {CoverScreenSwag, CompareFragment, name: "test.CompareFragment"},
                                                     pushConstantBytes: cast(u32, #sizeof(CompareConstants)),
                                                     cullMode: .None,
                                                     depthTest: false})
    defer gpu.destroyPipeline(comparePipeline)
    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)

    commands.clear()
    commands.beginPass(target, {})
    commands.setPipeline(comparePipeline)
    commands.setPushConstants(CompareConstants{mapEntry.index, samplerEntry.index})
    commands.draw(3)
    commands.endPass()
    discard expect submitList(gpu, ref commands)

    let image = expect Prism.readTarget(gpu, target)
    for y in 4
    {
        Swag.require(image.pixelColor(0, y).r == 255 and image.pixelColor(1, y).r == 255)
        Swag.require(image.pixelColor(2, y).r == 0 and image.pixelColor(3, y).r == 0)
    }
}

// A region past the edge of the level and a depth pass into a color texture fail.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let shadowMap = expect gpu.createTexture({width: 4, height: 4, format: .Depth32Float, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(shadowMap)
    let color = expect gpu.createTexture({width: 4, height: 4, format: .Rgba8, mipmaps: false, renderable: true}, [])
    defer gpu.destroyTexture(color)

    var commands: CommandList
    commands.beginDepthPass({shadowMap}, {x: 2, y: 0, width: 4, height: 4})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))

    commands.clear()
    commands.beginDepthPass({color})
    commands.endPass()
    Swag.require(failsToSubmit(gpu, ref commands))
}

// A point light's share of a pixel follows the inverse square law and the range window of
// KHR_lights_punctual: doubling the light adds exactly what one light gives, which matches the
// Sample Viewer's formula at three heights and with a range.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let camera       = overhead({})
    let eye          = camera.position()

    // Height, intensity and range of each case: the light sits straight above the center.
    let heights:     [4] f32 = [1, 2, 3, 2]
    let intensities: [4] f32 = [0.3, 1.2, 2.7, 2.4]
    let ranges:      [4] f32 = [0, 0, 0, 2.5]
    for index in 4
    {
        let light                = Light{kind: .Point, intensity: intensities[index], range: ranges[index]}
        let place                = Matrix4x4.createTranslation({0, heights[index], 0})
        let one:   [1] Light     = [light]
        let two:   [2] Light     = [light, light]
        let atOne: [1] Matrix4x4 = [place]
        let atTwo: [2] Matrix4x4 = [place, place]
        let lonely               = litGround(one, atOne)
        let paired               = litGround(two, atTwo)
        let single               = expect renderLinear(gpu, ref lonely, camera)
        let double               = expect renderLinear(gpu, ref paired, camera)
        let share                = linearRed(double, 16, 16) - linearRed(single, 16, 16)

        let distance    = heights[index]
        var window: f32 = 1
        if ranges[index] > 0
        {
            window = Math.clamp(1 - Math.pow(distance / ranges[index], 4), 0, 1)
        }

        let expected = whiteRough({0, 1, 0}, eye.normalized(), {0, 1, 0}, intensities[index] * window / (distance * distance))
        Swag.require(Math.abs(share - expected) < 0.012 + expected * 0.04, "a point light's share differs from KHR_lights_punctual")
    }
}

// A unit square one meter above the ground shadows it from a sun shining at 45 degrees along
// +X: the ground at x = 1 is in shadow, the ground at x = -1 is lit, and without shadows both are
// lit alike.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let sun:   [1] Light     = [Light{kind: .Directional, intensity: 1}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()]
    var scene                = litGround(sun, place, occluder: true)
    let camera               = overhead({0, 0, 0})

    // The pixels where the ground at x = 1 and x = -1 shows.
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))

    func pixelOf(viewProjection: Matrix4x4, point: Vector3)->(s32, s32)
    {
        let ndc = viewProjection.transformPoint(point)
        return (cast(s32, (ndc.x + 1) * 0.5 * LitSize), cast(s32, (1 - ndc.y) * 0.5 * LitSize))
    }

    let (shadedX, shadedY) = pixelOf(viewProjection, {1, 0, 0})
    let (litX, litY)       = pixelOf(viewProjection, {-1, 0, 0})

    let shadowed = expect renderLinear(gpu, ref scene, camera)
    let inShadow = linearRed(shadowed, shadedX, shadedY)
    let inLight  = linearRed(shadowed, litX, litY)
    let sunShare = whiteRough({0, 1, 0}, camera.position().normalized(), Vector3{-1, 1, 0}.normalized(), 1)
    Swag.require(Math.abs(inLight - inShadow - sunShare) < 0.012 + sunShare * 0.04, "the ground under the occluder is not in its shadow")

    let unshadowed = expect renderLinear(gpu, ref scene, camera, shadows: false)
    Swag.require(Math.abs(linearRed(unshadowed, shadedX, shadedY) - linearRed(unshadowed, litX, litY)) < 0.03)
    Swag.require(Math.abs(linearRed(unshadowed, litX, litY) - inLight) < 0.03)

    // The same square transmits half the red light, and blocks green and blue.
    scene.materials.add(Material{metallic: 0, diffuseTransmission: {factor: 0.5, color: {1, 0, 0}}})
    scene.meshes[0].primitives[1].material = 1
    let filtered    = expect renderLinear(gpu, ref scene, camera)
    let transmitted = linearRed(filtered, shadedX, shadedY) - inShadow
    let color       = filtered.pixelColor(shadedX, shadedY)
    let blocked     = shadowed.pixelColor(shadedX, shadedY)
    Console.printf("filtered shadow, red % of %, green % vs %, blue % vs %\n", transmitted, sunShare, color.g, blocked.g, color.b, blocked.b)
    Swag.require(Math.abs(transmitted - 0.5 * sunShare) < 0.014)
    Swag.require(color.g == blocked.g and color.b == blocked.b)
    Swag.require(filtered.pixelColor(litX, litY) == shadowed.pixelColor(litX, litY))

    // A blended square filters direct light by its sampled opacity, including transparent
    // gaps between opaque and semitransparent regions of the same mirrored caster.
    var coverage = litGround(sun, place, occluder: true)
    coverage.nodes[0].scale = {-1, 1, 1}
    let caster = ref coverage.meshes[0].primitives[1]
    caster.material = 1
    let coords: [4] Vector2 = [{0, 0}, {0, 0}, {1, 0}, {1, 0}]
    var uv:     Array!{Vector2}
    uv.add(coords)
    caster.texCoordSets.add(#move uv)
    let texels: [12] u8 = [255, 255, 255, 0, 255, 255, 255, 128, 255, 255, 255, 255]
    coverage.images.add(Pixel.Image.create(3, 1, .RGBA8, texels))
    coverage.samplers.add(Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    coverage.textures.add(Texture{image: 0, sampler: 0})
    var blended = Material{alphaMode: .Blend}
    blended.setTexture(.BaseColor, {texture: 0})
    coverage.materials.add(blended)

    let covered            = expect renderLinear(gpu, ref coverage, camera)
    let withoutCoverage    = expect renderLinear(gpu, ref coverage, camera, shadows: false)
    let lands:     [3] f32 = [-0.37, 0, 0.37]
    let opacities: [3] f32 = [0, 128.0 / 255.0, 1]
    for z, i in lands
    {
        let (x, y)    = pixelOf(viewProjection, {1, 0, z})
        let unblocked = linearRed(withoutCoverage, x, y)
        let received  = linearRed(covered, x, y)
        Swag.require(unblocked > 0.12 and Math.abs(received - unblocked * (1 - opacities[i])) < 0.025,
                     "a blended caster's shadow does not follow its opacity")
    }

    // A second caster behind the transparent region still casts through the gap.
    coverage.materials.add(Material{alphaMode: .Blend, baseColor: {1, 1, 1, 0.5}})
    var behind = square(0.8, 0.65, {-0.35, 0, 0})
    behind.material = 2
    coverage.meshes[0].primitives.add(#move behind)
    let coveredGap   = expect renderLinear(gpu, ref coverage, camera)
    let (gapX, gapY) = pixelOf(viewProjection, {1, 0, lands[0]})
    Swag.require(Math.abs(linearRed(coveredGap, gapX, gapY) - linearRed(covered, gapX, gapY) * 0.5) < 0.025,
                 "a clear fragment hides the shadow of a caster behind it")

    // An opaque square between the sheet and the receiver still blocks every channel.
    var blocker = square(0.6, 0.5, {0.5, 0, 0})
    scene.meshes[0].primitives.add(#move blocker)
    let layered = expect renderLinear(gpu, ref scene, camera)
    Swag.require(layered.pixelColor(shadedX, shadedY) == blocked)

    // See the illuminated back of a horizontal red sheet from above, with the sun below.
    let below: [1] Matrix4x4 = [Matrix4x4.createLookAt({}, {0, 1, 0}, {0, 0, 1}).inverted()]
    var cloth = litGround(sun, below)
    cloth.materials[0] = scene.materials[1]
    let backlit = expect renderLinear(gpu, ref cloth, camera)
    let back    = backlit.pixelColor(cast(s32, LitSize / 2), cast(s32, LitSize / 2))
    Swag.require(back.r > 60 and back.g < 5 and back.b < 5)
}

// A thin leaf brightens along the transmitted direction.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var camera       = overhead({0, 0, 0})
    camera.pitch = Angle.fromDegrees(30)
    let viewer                   = camera.position().normalized()
    let sun:       [1] Light     = [{kind: .Directional, intensity: 1}]
    let fromBelow: [1] Matrix4x4 = [Matrix4x4.createLookAt({}, viewer, {0, 1, 0}).inverted()]
    var leaf                     = litGround(sun, fromBelow)
    leaf.materials[0] = Material{metallic: 0, doubleSided: true, diffuseTransmission: {factor: 0.6, color: {1, 0.5, 0}}}
    let center  = cast(s32, LitSize / 2)
    let diffuse = expect renderLinear(gpu, ref leaf, camera, shadows: false)
    leaf.materials[0].diffuseTransmission.directionality = 0.8
    let forward   = expect renderLinear(gpu, ref leaf, camera, shadows: false)
    let reference = linearRed(diffuse, center, center)
    let received  = linearRed(forward, center, center)
    Swag.require(reference > 0.04 and received > reference * 1.4 and received < reference * 1.85)

    leaf.materials[0].diffuseTransmission = {factor: 1, color: {1, 0, 0}, model: .TwoSidedFoliage}
    let transmitted = expect renderLinear(gpu, ref leaf, camera, shadows: false)
    let tint = transmitted.pixelColor(center, center)
    Swag.require(tint.r > 30 and tint.g < 5 and tint.b < 5)

    let above: [1] Matrix4x4 = [Matrix4x4.createLookAt({}, {0, -1, 0}, {0, 0, 1}).inverted()]
    var front = litGround(sun, above)
    front.materials[0] = leaf.materials[0]
    let reflected = expect renderLinear(gpu, ref front, camera, shadows: false)
    front.materials[0].diffuseTransmission.model = .Split
    let split = expect renderLinear(gpu, ref front, camera, shadows: false)
    front.materials[0].diffuseTransmission.factor = 0
    let opaque = expect renderLinear(gpu, ref front, camera, shadows: false)
    Swag.require(linearRed(reflected, center, center) == linearRed(opaque, center, center))
    Swag.require(linearRed(reflected, center, center) > linearRed(split, center, center) + 0.1)
}

// Moving the camera shifts the sun's near cascades, while the point light keeps its six
// tiles. A partial redraw must preserve their depths through the render graph transition.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:    IDevice       = device
    let lights: [2] Light     = [{kind: .Directional, intensity: 1}, {kind: .Point, intensity: 8, range: 20}]
    let places: [2] Matrix4x4 = [Matrix4x4.createLookAt({}, {1, -1, 0}, {0, 1, 0}).inverted(),
                                 Matrix4x4.createTranslation({-2, 3, 0})]
    var scene = litGround(lights, places, occluder: true)
    scene.materials.add(Material{metallic: 0, diffuseTransmission: {factor: 0.3, color: {0.1, 0.3, 1}}})
    scene.meshes[0].primitives[1].material = 1
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.retainShadowAtlas             = true
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    with ref renderer.settings.shadows
    {
        .atlasSize       = 1024
        .cascadeSize     = 256
        .cascadeDistance = 10
        .localMinSize    = 128
        .localMaxSize    = 128
    }

    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let black  = Vector4{0, 0, 0, 1}
    var camera = overhead({})
    expect renderer.render(ref world, camera, target, black)
    let first = expect Prism.readTarget(gpu, target)
    expect renderer.render(ref world, camera, target, black)
    let still = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.shadowTriangles == 0 and still.pixels.toSlice() == first.pixels.toSlice())

    camera.target.x += 3
    expect renderer.render(ref world, camera, target, black)
    let moved  = expect Prism.readTarget(gpu, target)
    var reused = 0_u64
    for i in renderer.shadows.viewCount where renderer.shadows.views[i].retained
    {
        reused += 1
    }

    Swag.require(reused >= 6 and reused < renderer.shadows.viewCount)
    renderer.retainShadowAtlas = false
    expect renderer.render(ref world, camera, target, black)
    let redrawn = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.shadowTriangles > 0 and moved.pixels.toSlice() == redrawn.pixels.toSlice())
}

// Returns the radiance the white rough ground at the origin reflects toward `v` from an emitter
// of luminance `luminance`, facing down at height `height`: the rectangle of half sides `halfX`
// and `halfZ`, or the disk of radius `halfX` for `disk`, by brute-force integration.
func groundUnderEmitter(v: Vector3, luminance, halfX, halfZ, height: f32, disk: bool)->f32
{
    const Steps = 400
    let half = Math.max(halfX, halfZ)
    let cell = 2 * half / Steps
    var result: f32
    for j in Steps
    {
        let z = -half + (cast(f32, j) + 0.5) * cell
        for i in Steps
        {
            let x      = -half + (cast(f32, i) + 0.5) * cell
            let inside = disk ? x * x + z * z <= halfX * halfX : Math.abs(x) <= halfX and Math.abs(z) <= halfZ
            if not inside
            {
                continue
            }

            let toEmitter = Vector3{x, height, z}
            let distance2 = toEmitter.dot(toEmitter)
            let l         = toEmitter.normalized()
            result += whiteRough({0, 1, 0}, v, l, luminance * l.y * cell * cell / distance2)
        }
    }

    return result
}

// Returns the share `light` placed by `place` adds to the center pixel of the lit ground.
func centerShare(gpu: IDevice, light: Light, place: Matrix4x4, camera: OrbitCamera)->f32 fail
{
    var dark = light
    dark.intensity = 0
    let lit:   [1] Light     = [light]
    let unlit: [1] Light     = [dark]
    let at:    [1] Matrix4x4 = [place]
    let shown                = litGround(lit, at)
    let hidden               = litGround(unlit, at)
    let bright               = try renderLinear(gpu, ref shown, camera, shadows: false)
    let black                = try renderLinear(gpu, ref hidden, camera, shadows: false)
    return linearRed(bright, 16, 16) - linearRed(black, 16, 16)
}

// A rectangle and a disk facing the ground light it as the brute-force integral of the BRDF over
// their surface: the diffuse lobe through the exact form factor, the specular lobe through the
// table of linearly transformed cosines. A one-sided light facing up leaves the ground dark, and
// a two-sided one lights it as one facing down.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let camera       = overhead({})
    let v            = camera.position().normalized()
    let down         = Matrix4x4.createLookAt({0, 1, 0}, {0, 0, 0}, {0, 0, 1}).inverted()
    let up           = Matrix4x4.createLookAt({0, 1, 0}, {0, 2, 0}, {0, 0, 1}).inverted()

    let rect    = Light{kind: .Rect, intensity: 0.4, width: 1.5, height: 1}
    let rectGpu = expect centerShare(gpu, rect, down, camera)
    let rectCpu = groundUnderEmitter(v, 0.4, 0.75, 0.5, 1, false)
    Swag.require(Math.abs(rectGpu - rectCpu) < 0.012 + rectCpu * 0.04, "a rect light differs from the integral of the BRDF over it")

    let disk    = Light{kind: .Disk, intensity: 0.5, radius: 0.6}
    let diskGpu = expect centerShare(gpu, disk, down, camera)
    let diskCpu = groundUnderEmitter(v, 0.5, 0.6, 0.6, 1, true)
    Swag.require(Math.abs(diskGpu - diskCpu) < 0.012 + diskCpu * 0.04, "a disk light differs from the integral of the BRDF over it")

    Swag.require(expect centerShare(gpu, rect, up, camera) < 0.004, "a one-sided rect light lights behind itself")
    var both = rect
    both.twoSided = true
    Swag.require(Math.abs(expect centerShare(gpu, both, up, camera) - rectGpu) < 0.008, "a two-sided rect light is darker behind")
}

// Turning the authored brush on a metal plate turns the highlight from the same area light.
#[Swag.TestTag("integration.renderer.vulkan.brushedarea")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let lights: [1] Light = [{kind: .Rect, intensity: 1.8, width: 0.6, height: 0.6, range: 3}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 1.6, 0}, {}, {0, 0, 1}).inverted()]
    var scene = litGround(lights, place)
    scene.materials[0] = {baseColor: {0.8, 0.8, 0.8, 1}, metallic: 1, roughness: 0.31,
                          anisotropy: {strength: 0.83}}
    for _ in 4
    {
        scene.meshes[0].primitives[0].tangents.add({1, 0, 0, 1})
    }

    var camera = overhead({})
    camera.halfHeight = 1.6
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let (alongX, alongY) = pixelOf(viewProjection, {0.75, 0, 0}, LitSize)
    let (acrossX, acrossY) = pixelOf(viewProjection, {0, 0, 0.75}, LitSize)
    let first = expect renderLinear(gpu, ref scene, camera, shadows: false)
    scene.materials[0].anisotropy.rotation = Angle.fromDegrees(90)
    let turned = expect renderLinear(gpu, ref scene, camera, shadows: false)
    Swag.require(linearRed(first, alongX, alongY) > linearRed(first, acrossX, acrossY) + 0.035)
    Swag.require(linearRed(turned, acrossX, acrossY) > linearRed(turned, alongX, alongY) + 0.035)
}

// Half the sun is above the horizon. For a small angular radius r the mean positive
// cosine over the disk is 2 r / (3 pi), from integrating its upper semicircle.
// At the real sun's size a subtraction of nearly equal angles can lose all this light.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   IDevice       = device
    let sun:   [1] Light     = [Light{kind: .Directional, intensity: 1000, angularDiameter: Angle.fromDegrees(0.53)}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 0, 0}, {1, 0, 0}, {0, 1, 0}).inverted()]
    var scene = litGround(sun, place)
    scene.materials[0].specular.factor = 0
    let image    = expect renderLinear(gpu, ref scene, overhead({}), shadows: false)
    let pi       = Math.ConstF32.Pi
    let expected = sun[0].intensity * sun[0].angularDiameter.radians / (3 * pi * pi)
    Swag.require(Math.abs(linearRed(image, 16, 16) - expected) < 0.012, "the horizon clipped the sun incorrectly")
}

// A sphere light fully above the horizon gives a diffuse surface the irradiance of a point light
// of the same intensity at its center, and a thin tube that of the line it spans.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let camera       = overhead({})
    let v            = camera.position().normalized()

    let place   = Matrix4x4.createTranslation({0, 1.5, 0})
    let point   = expect centerShare(gpu, Light{kind: .Point, intensity: 1.5}, place, camera)
    let sphere  = expect centerShare(gpu, Light{kind: .Point, intensity: 1.5, radius: 0.5}, place, camera)
    let formula = whiteRough({0, 1, 0}, v, {0, 1, 0}, 1.5 / (1.5 * 1.5))
    Swag.require(Math.abs(point - formula) < 0.012 + formula * 0.04)
    Swag.require(Math.abs(sphere - point) < 0.012 + point * 0.04, "a sphere light differs from the point light at its center")

    // A thin tube of intensity I along X emits 4 pi I lumens from its side, a Lambertian
    // cylinder: each length dx sends 4 I dx / (pi length) toward its broadside direction, times
    // the cosine from it.
    let tube    = Light{kind: .Tube, intensity: 1.2, radius: 0.01, length: 2}
    let tubeGpu = expect centerShare(gpu, tube, Matrix4x4.createTranslation({0, 1, 0}), camera)
    var tubeCpu: f32
    const Steps = 2000
    for i in Steps
    {
        let x         = -1 + (cast(f32, i) + 0.5) * 2 / Steps
        let toTube    = Vector3{x, 1, 0}
        let distance2 = toTube.dot(toTube)
        let l         = toTube.normalized()
        let broadside = Math.sqrt(1 - l.x * l.x)
        tubeCpu += whiteRough({0, 1, 0}, v, l, 4 * 1.2 / (Math.ConstF32.Pi * 2) * (2.0 / Steps) * broadside / distance2)
    }

    Swag.require(Math.abs(tubeGpu - tubeCpu) < 0.012 + tubeCpu * 0.08, "a tube light differs from the line it spans")
}

// Returns the pixel where `point` shows through `viewProjection` in an image `size` pixels square.
func pixelOf(viewProjection: Matrix4x4, point: Vector3, size: u32)->(s32, s32)
{
    let ndc = viewProjection.transformPoint(point)
    return (cast(s32, (ndc.x + 1) * 0.5 * size), cast(s32, (1 - ndc.y) * 0.5 * size))
}

// Returns the width in meters over which the ground along X, at Z = 0, goes from 10% to 90% of
// the shadow, from `inside` the umbra to `outside` it.
func penumbraWidth(image: Pixel.Image, viewProjection: Matrix4x4, inside, outside: f32)->f32
{
    let size        = image.width
    let (inX, inY)  = pixelOf(viewProjection, {inside, 0, 0}, size)
    let (outX, _)   = pixelOf(viewProjection, {outside, 0, 0}, size)
    let dark        = linearRed(image, inX, inY)
    let light       = linearRed(image, outX, inY)
    var first, last = -1
    let step        = inX < outX ? 1 : -1
    var x           = inX
    while x != outX
    {
        let level = (linearRed(image, x, inY) - dark) / Math.max(light - dark, 1e-4)
        if level > 0.1 and first < 0
        {
            first = x
        }

        if level < 0.9
        {
            last = x
        }

        x += step
    }

    return cast(f32, Math.abs(last - first) + 1) * Math.abs(outside - inside) / cast(f32, Math.abs(outX - inX))
}

// The sun's disk softens the shadow of a square one meter above the ground: across the edge at
// x = 1.5, the shadow of a sun of 8 degrees fades over the width its disk projects, and a point
// sun keeps a sharp edge. The umbra stays as dark and the open ground as lit.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 129_u32

    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()]
    let camera               = overhead({1, 0, 0})
    let viewProjection       = camera.viewMatrix().multiplied(camera.projectionMatrix(1))

    var sun: [1] Light = [Light{kind: .Directional, intensity: 1}]
    let hard  = litGround(sun, place, occluder: true)
    let flat  = expect renderLinear(gpu, ref hard, camera, size: Size)
    let sharp = penumbraWidth(flat, viewProjection, 1, 2.2)
    sun[0].angularDiameter = Angle.fromDegrees(8)
    let soft   = litGround(sun, place, occluder: true)
    let shaded = expect renderLinear(gpu, ref soft, camera, size: Size)
    let wide   = penumbraWidth(shaded, viewProjection, 1, 2.2)

    // The caster's edge is sqrt(2) meters from the ground along the light, which meets the
    // ground at 45 degrees: the full penumbra is 2 tan(4 degrees) times that, over sin(45), and
    // 10% to 90% of a disk's coverage spans about 70% of it. A pixel is 3 cm.
    let expected = 4 * Math.tan(Math.toRadians(cast(f32, 4))) * 0.7
    Swag.require(sharp < 0.07, "a point sun casts a soft shadow")
    Swag.require(Math.abs(wide - expected) < 0.07, "the penumbra of the sun's disk has the wrong width")

    // A single 128-texel map spans the 20-meter ground. At 45 degrees a
    // bilinear edge spans about 0.22 meters from 10% to 90% coverage.
    let coarse = ShadowSettings{atlasSize: 128, cascadeSize: 128, cascadeCount: 1}
    let close  = expect renderLinear(gpu, ref hard, camera, size: Size, maps: coarse)
    let width  = penumbraWidth(close, viewProjection, 1, 2.2)
    Swag.require(width < 0.32, "a magnified hard shadow spreads over multiple shadow texels")

    // When the penumbra cannot exceed the minimum filter, the sized
    // emitter keeps its lighting but its shadow must match fixed PCF.
    var limited = ShadowSettings{maxPenumbra: 1}
    let capped  = expect renderLinear(gpu, ref soft, camera, size: Size, maps: limited)
    limited.softShadows = false
    let fixed = expect renderLinear(gpu, ref soft, camera, size: Size, maps: limited)
    Swag.require(capped.pixels.toSlice() == fixed.pixels.toSlice())

    let (inX, inY)   = pixelOf(viewProjection, {1, 0, 0}, Size)
    let (outX, outY) = pixelOf(viewProjection, {-1, 0, 0}, Size)
    Swag.require(Math.abs(linearRed(shaded, inX, inY) - linearRed(flat, inX, inY)) < 0.02)
    Swag.require(Math.abs(linearRed(shaded, outX, outY) - linearRed(flat, outX, outY)) < 0.03)
}

// A one-sided rectangle facing the ground draws no view on its +Y face, which sees only what it
// leaves dark, and still shadows the ground through its -Y face, whose view now comes third. The
// light hangs 30 cm above a square caster of one meter: the ground at X = 0.9, seen beside the
// caster, has the whole rectangle behind it and goes dark; the ground at X = 3.8 sees all of it
// and stays lit as without shadows. Fixed PCF keeps the filter within a few texels of the edge.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let rect:  [1] Light     = [Light{kind: .Rect, intensity: 4, width: 0.5, height: 0.5}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 1.3, 0}, {0, 0, 0}, {0, 0, 1}).inverted()]
    let scene = litGround(rect, place, occluder: true)
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp
    renderer.settings.environmentIntensity = 0
    renderer.settings.shadows.softShadows  = false
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: LitSize, height: LitSize})
    defer gpu.destroyTarget(target)
    let camera = overhead({2, 0, 0})
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let shadowed = expect Prism.readTarget(gpu, target)
    Swag.require(renderer.shadows.viewCount == 5 and renderer.lightGrid.gpuLights[0].shadows.y == 0x3B)

    renderer.settings.shadows.enabled = false
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let open           = expect Prism.readTarget(gpu, target)
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let (darkX, darkY) = pixelOf(viewProjection, {0.9, 0, 0}, LitSize)
    let (litX, litY)   = pixelOf(viewProjection, {3.8, 0, 0}, LitSize)
    let under          = linearRed(open, darkX, darkY)
    Swag.require(under > 0.05, "the rectangle does not light the ground beside the caster")
    Swag.require(linearRed(shadowed, darkX, darkY) < 0.1 * under, "the -Y face does not shadow the ground")
    Swag.require(linearRed(open, litX, litY) > 0.001, "the rectangle does not light the far ground")
    Swag.require(Math.abs(linearRed(shadowed, litX, litY) - linearRed(open, litX, litY)) < 0.01 * linearRed(open, litX, litY) + 1e-4, "the open ground is darker with shadows")
}

// A shadowed rectangle followed by a sun exercises both lists in one draw.
// At x = 0.9 the caster hides the rectangle. At x = 2.7 it hides the sun.
// The combined linear radiance must still add up on both sides and in the open.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let lights: [2] Light = [
        Light{kind: .Rect, intensity: 16, width: 0.5, height: 0.5},
        Light{kind: .Directional, intensity: 1}]
    let places: [2] Matrix4x4 = [
        Matrix4x4.createLookAt({0, 1.3, 0}, {0, 0, 0}, {0, 0, 1}).inverted(),
        Matrix4x4.createLookAt({0, 0, 0}, {2.7, -1, 0}, {0, 1, 0}).inverted()]
    let camera = overhead({2, 0, 0})
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let maps = ShadowSettings{softShadows: false}
    let local = litGround(lights[0 until 1], places[0 until 1], occluder: true)
    let sun   = litGround(lights[1 until 2], places[1 until 2], occluder: true)
    let both  = litGround(lights, places, occluder: true)
    let a = expect renderLinear(gpu, ref local, camera, maps: maps)
    let b = expect renderLinear(gpu, ref sun, camera, maps: maps)
    let c = expect renderLinear(gpu, ref both, camera, maps: maps)
    for x, i in [0.9_f32, 2.7_f32, 3.8_f32]
    {
        let (px, py) = pixelOf(viewProjection, {x, 0, 0}, LitSize)
        let rect = linearRed(a, px, py)
        let sky  = linearRed(b, px, py)
        Swag.require((rect > 0.001) == (i != 0))
        Swag.require((sky > 0.01) == (i != 1))
        Swag.require(Math.abs(linearRed(c, px, py) - (rect + sky)) < 0.004)
    }
}

// A light that contributes on only one channel must still cast a shadow.
// Keep the green emitter faint enough to catch thresholds on the response.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let lights: [1] Light = [Light{kind: .Rect, color: {0, 1, 0}, intensity: 0.1, width: 0.5, height: 0.5}]
    let places: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 1.3, 0}, {0, 0, 0}, {0, 0, 1}).inverted()]
    let scene = litGround(lights, places, occluder: true)
    let camera = overhead({1, 0, 0})
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let lit    = expect renderLinear(gpu, ref scene, camera, shadows: false)
    let shaded = expect renderLinear(gpu, ref scene, camera, maps: ShadowSettings{softShadows: false})
    let (x, y) = pixelOf(viewProjection, {0.9, 0, 0}, LitSize)
    let green = lit.pixelColor(x, y)
    Swag.require(green.r == 0 and green.b == 0 and green.g > 0)
    Swag.require(shaded.pixelColor(x, y).g == 0)
}

// Measures the shadow edge of a long roof across the boundaries of the sun's cascades. The roof,
// one meter above a ground of 240 meters, spans X from -3 to -1 along the view; a sun at 45
// degrees along +X casts its edge on the ground at X = 0, a line along the view that the cascades
// see from their light-space texels. Each cascade puts the 50% crossing of its filtered edge at
// its own offset from the line, which grows with its texels: on lavapipe 0.25 m for the farthest
// against -0.07 m for the nearer ones. Without a blend, the edge would jump by that whole shift
// between two rows where a cascade hands over to the next; blended, it moves over several rows,
// and no step from one row to the next carries half of it. Farther away, its umbra fades
// to the same illumination as the open ground by the configured cascade distance.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 160_u32

    var scene: Scene
    var mesh:  Mesh
    mesh.primitives.add(square(240, 0, {0, 0, -100}))
    var roof:    Primitive
    let corners: [4] Vector3 = [{-3, 1, -200}, {-1, 1, -200}, {-1, 1, 20}, {-3, 1, 20}]
    for corner in corners
    {
        roof.positions.add(corner)
        roof.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 2, 1, 0, 3, 2]
    roof.indices.add(indices)
    mesh.primitives.add(#move roof)
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    scene.lights.add(Light{kind: .Directional, intensity: 1})
    var sunNode = Node{light: 0, hasMatrix: true}
    sunNode.matrix = Matrix4x4.createLookAt({}, {1, -1, 0}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sunNode)
    scene.roots.add(1)
    var world: RenderWorld
    world.extract(ref scene)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp
    renderer.settings.environmentIntensity = 0
    renderer.settings.samples              = 1
    with ref renderer.settings.shadows
    {
        .atlasSize       = 1024
        .cascadeSize     = 256
        .cascadeDistance = 60
        .cascadeSplit    = 0.5
    }

    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{target: {0, 0, -14}, distance: 16, pitch: Angle.fromDegrees(25), sceneRadius: 40}
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image    = expect Prism.readTarget(gpu, target)
    let grid     = ref renderer.lightGrid
    let first    = grid.header.directional[0].y
    let cascades = grid.header.directional[0].z
    Swag.require(cascades == 4)

    // The ground point under the center of pixel (`x`, `row`), or a point above the ground when
    // the pixel shows the sky.
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let unproject      = viewProjection.inverted()
    let eye            = camera.position()
    let axis           = (camera.target - eye).normalized()

    func ground(unproject: Matrix4x4, x: f32, row: s32)->Vector3
    {
        let ndcX = (x + 0.5) * 2 / Size - 1
        let ndcY = 1 - (cast(f32, row) + 0.5) * 2 / Size
        let near = unproject.transformPoint({ndcX, ndcY, -1})
        let far  = unproject.transformPoint({ndcX, ndcY, 1})
        if far.y >= 0
        {
            return {0, 1, 0}
        }

        return near + (far - near) * (near.y / (near.y - far.y))
    }

    // The finest cascade whose window, inside the guard band where it blends, holds `point`.
    func cascadeOf(grid: *const LightGrid, first, count: u32, point: Vector3)->u32
    {
        for cascade in count
        {
            let view = ref grid.shadowViews[first + cascade]
            let p    = Shading.transform(view.toView, vectorOf(Vector4{point.x, point.y, point.z, 1})).xy
            if Swag.vecAll(p >= view.rect.xy + view.margin) and Swag.vecAll(p <= view.rect.zw - view.margin)
            {
                return cast(u32, cascade)
            }
        }

        return count
    }

    // Per row, the crossing of the level halfway between the shadow at X = -1 and the light at
    // X = 1, in meters along X from the line X = 0, and the cascade that holds the line.
    var meters:   Array!{f32}
    var windows:  Array!{u32}
    var fadeRows: u32
    var litRows:  u32
    let end       = renderer.settings.shadows.cascadeDistance
    let fadeStart = Math.lerp(end, camera.depthRange().nearPlane, 0.15)
    for row in Size
    {
        let y     = cast(s32, row)
        let left  = ground(unproject, 0, y)
        let right = ground(unproject, cast(f32, Size - 1), y)
        let depth = (left - eye).dot(axis)
        if left.y > 0.5 or
           left.x > -1 or
           right.x < 1 or
           depth > end * 1.2
        {
            continue
        }

        // Pixel columns are evenly spaced in X along a ground row.
        let perPixel = (right.x - left.x) / cast(f32, Size - 1)
        let column   = func|left, perPixel|(x: f32)->f32 => (x - left.x) / perPixel
        let dark     = linearRed(image, cast(s32, Math.round(column(-1))), y)
        let lit      = linearRed(image, cast(s32, Math.round(column(1))), y)
        Swag.require(lit > 0.1)
        if depth > fadeStart
        {
            let t = (depth - fadeStart) / (end - fadeStart)
            if t >= 1
            {
                Swag.require(Math.abs(dark - lit) < 0.1 * lit, "the shadow is still visible beyond its distance")
                litRows += 1
            }
            else if t > 0.3 and t < 0.7
            {
                Swag.require(dark > 0.5 * lit and dark < 0.9 * lit, "the shadow does not fade to the open ground")
                fadeRows += 1
            }

            continue
        }

        Swag.require(dark < 0.5 * lit, "the roof does not shadow the ground")
        let half     = (dark + lit) * 0.5
        var crossing = -1.0
        for x in cast(s32, Math.floor(column(-1))) until cast(s32, Math.ceil(column(1)))
        {
            let a = linearRed(image, x, y)
            let b = linearRed(image, x + 1, y)
            if a < half and b >= half
            {
                crossing = cast(f32, x) + (half - a) / (b - a)
                break
            }
        }

        Swag.require(crossing >= 0, "the shadow edge is missing from a row")
        meters.add((crossing - column(0)) * perPixel)
        windows.add(cascadeOf(grid, first, cascades, ground(unproject, column(0), y)))
    }

    // The mean offset of the farthest and of the nearest cascade, and the largest step.
    var boundaries = 0
    var largest:              f32
    var coarse, fine:         f32
    var coarseRows, fineRows: u32
    for index in meters.count
    {
        if index
        {
            largest    = Math.max(largest, Math.abs(meters[index] - meters[index - 1]))
            boundaries += windows[index] != windows[index - 1] ? 1 : 0
        }

        if windows[index] == windows[0]
        {
            coarse     += meters[index]
            coarseRows += 1
        }
        else if windows[index] == windows[meters.count - 1]
        {
            fine     += meters[index]
            fineRows += 1
        }

        Swag.require(Math.abs(meters[index]) < 0.5, "the shadow edge strays from its line")
    }

    let shift = Math.abs(coarse / coarseRows - fine / fineRows)
    Console.printf("cascade seam: % rows, % boundaries, shift % m, largest step % m\n", meters.count, boundaries, shift, largest)
    Swag.require(meters.count > 60 and boundaries >= 2 and coarseRows > 10 and fineRows > 10)
    Swag.require(largest < Math.max(0.5 * shift, 0.06), "the shadow edge jumps at a cascade boundary")
    Swag.require(fadeRows >= 2 and litRows >= 2)
}

// The raster shadow map should carry the tint of a thin pane onto the lit ground. Sample the
// ground away from the screen projection of the pane itself.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 65_u32

    let sun:   [1] Light     = [Light{kind: .Directional, intensity: 1}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({}, {1, -1, 0}, {0, 1, 0}).inverted()]
    var scene = litGround(sun, place, occluder: true)
    scene.materials.add(Material{baseColor: {0.1, 0.9, 0.1, 1}, metallic: 0, roughness: 0, transmission: 1})
    scene.meshes[0].primitives[1].material = 1
    let camera   = overhead({1, 0, 0})
    let open     = expect renderLinear(gpu, ref scene, camera, shadows: false, size: Size)
    let filtered = expect renderLinear(gpu, ref scene, camera, size: Size)
    let linear   = open.pixelColor(Size / 2, Size / 2).toLinear()
    let tinted   = filtered.pixelColor(Size / 2, Size / 2).toLinear()
    Swag.require(tinted.x < 0.2 * linear.x and tinted.y > 0.75 * linear.y and tinted.y < 0.94 * linear.y,
                 "a thin glass pane should tint the direct shadow")

    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let (x, y)         = pixelOf(viewProjection, {2.1, 0, 0}, Size)
    Swag.require(Math.abs(linearRed(filtered, x, y) - linearRed(open, x, y)) < 0.01,
                 "the pane should leave the direct light outside its shadow unchanged")

    scene.materials[1].volume.thickness = 0.04
    let shell   = expect renderLinear(gpu, ref scene, camera, size: Size)
    let through = shell.pixelColor(Size / 2, Size / 2).toLinear()
    Swag.require(through.x < 0.2 * linear.x and through.y > 0.7 * linear.y and through.y < tinted.y,
                 "a clear shell should filter both interfaces in the direct shadow")
    Swag.require(Math.abs(linearRed(shell, x, y) - linearRed(open, x, y)) < 0.01)

    scene.materials[1].volume.thickness = 0
    scene.materials[1].ior = 0
    let reflective = expect renderLinear(gpu, ref scene, camera, size: Size)
    Swag.require(reflective.pixelColor(Size / 2, Size / 2).toLinear().y < 0.01 * linear.y,
                 "an infinite index of refraction should reflect the light instead of transmitting it")
}

// The ground is the only geometry and cannot shadow itself. Its shading normals tilt away
// from its true plane, which still determines the receiver depths across the shadow filter.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 65_u32

    let sun:   [1] Light     = [Light{kind: .Directional, intensity: 1}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({0, 0, 0}, {1, -0.3, 0}, {0, 1, 0}).inverted()]
    var ground               = litGround(sun, place)
    let smooth               = Vector3{-0.42, 0.9, 0}.normalized()
    for ref normal in ground.meshes[0].primitives[0].normals
    {
        deref normal = smooth
    }

    let maps   = ShadowSettings{atlasSize: 512, cascadeSize: 128, cascadeDistance: 24, filterRadius: 3, normalOffset: 0.75}
    var camera = overhead({})
    for angle in [0.0_f32, 24.0, 48.0]
    {
        camera.yaw = Angle.fromDegrees(angle)
        let open     = expect renderLinear(gpu, ref ground, camera, shadows: false, size: Size)
        let filtered = expect renderLinear(gpu, ref ground, camera, size: Size, maps: maps)
        let center   = cast(s32, Size / 2)
        for x in center - 6 until center + 7
        {
            let expected = linearRed(open, x, center)
            let actual   = linearRed(filtered, x, center)
            Swag.require(actual >= expected * 0.98, "a directional cascade shadows its own planar receiver")
        }
    }
}

// A sphere light softens the shadow of the square through the six views of its cube: three
// meters above the ground and two above the square, a sphere of 30 cm radius casts a penumbra of
// 0.6 (3 - 1) / 2 meters across the edge at x = 0.75, and a point light a sharp edge.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 129_u32

    let place: [1] Matrix4x4 = [Matrix4x4.createTranslation({0, 3, 0})]
    let camera               = overhead({0.75, 0, 0})
    let viewProjection       = camera.viewMatrix().multiplied(camera.projectionMatrix(1))

    var lamp: [1] Light = [Light{kind: .Point, intensity: 4}]
    let hard  = litGround(lamp, place, occluder: true)
    let sharp = penumbraWidth(expect renderLinear(gpu, ref hard, camera, size: Size), viewProjection, 0.5, 1.2)
    lamp[0].radius = 0.3
    let soft = litGround(lamp, place, occluder: true)
    let wide = penumbraWidth(expect renderLinear(gpu, ref soft, camera, size: Size), viewProjection, 0.5, 1.2)
    Swag.require(sharp < 0.08, "a point light casts a soft shadow")
    Swag.require(Math.abs(wide - 0.3 * 0.7) < 0.08, "the penumbra of a sphere light has the wrong width")
}

// A point light one meter above the ground, carried by a node that a clip moves from x = -1 to
// x = 1 over two seconds, lights the ground under it at every time it is posed: the lit spot
// follows the pose from one frame to the next.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var scene = litGround([], [])
    scene.lights.add(Light{kind: .Point, intensity: 2})
    var carrier = Node{}
    carrier.children.add(2)
    scene.nodes.add(#move carrier)
    scene.nodes.add(Node{light: 0, translation: {0, 1, 0}})
    scene.roots.add(1)

    var clip:      Animation
    var move = AnimationSampler{components: 3}
    let times:     [2] f32 = [0, 2]
    let positions: [6] f32 = [-1, 0, 0, 1, 0, 0]
    move.times.add(times)
    move.values.add(positions)
    clip.samplers.add(#move move)
    clip.channels.add(AnimationChannel{target: 1, path: .Translation, sampler: 0})
    scene.animations.add(#move clip)

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper           = .Clamp
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.shadows.enabled      = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let rig  = AnimationRig.create(ref scene)
    var pose = AnimationInstance.create(ref rig)
    pose.bind(ref world)
    pose.players.add(AnimationPlayer{clip: 0, looping: false})

    let camera = overhead({0, 0, 0})

    // Keep the images in flight together. Reading after each render would hide a light upload
    // that overwrites the preceding frame's storage while its draws are still on the GPU.
    var targets: [3] TargetHandle
    defer
    {
        for target in targets
        {
            gpu.destroyTarget(target)
        }
    }

    for ref target in targets
    {
        deref target = expect gpu.createTarget({width: LitSize, height: LitSize})
    }

    for target, frame in targets
    {
        pose.players[0].time = cast(f32, frame)
        pose.evaluate(ref world)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let viewProjection   = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    var levels:  [3, 3] f32
    let grounds: [3] f32 = [-1, 0, 1]
    for target, frame in targets
    {
        let image = expect Prism.readTarget(gpu, target)
        for ground, index in grounds
        {
            let (x, y) = pixelOf(viewProjection, {ground, 0, 0}, LitSize)
            levels[frame, index] = linearRed(image, x, y)
        }
    }

    // Under the light the ground receives 2 lux, two meters aside 2 / 5^1.5 lux: the spot stands
    // under the light's posed position, not at its rest position at the origin.
    let start  = levels[0]
    let middle = levels[1]
    let end    = levels[2]
    Swag.require(start[0] > 4 * start[2] and start[0] > start[1], "the light did not follow the pose at its start")
    Swag.require(middle[1] > middle[0] and middle[1] > middle[2], "the light did not follow the pose in its middle")
    Swag.require(end[2] > 4 * end[0] and end[2] > end[1], "the light did not follow the pose at its end")
}

// Only the screen-space ray can reach this nearby blocker. A short ray
// stops before its edge, while a longer one sees it at both resolutions.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let sun:   [1] Light     = [Light{kind: .Directional, intensity: 2}]
    let place: [1] Matrix4x4 = [Matrix4x4.createLookAt({}, {2, -1, 0}, {0, 1, 0}).inverted()]
    var scene = litGround(sun, place)
    scene.meshes[0].primitives.add(square(0.45, 0.18))
    scene.meshes[0].primitives.add(square(0.08, 0.016, {1, 0, 0}))

    // A second plate projects across the ray, but the ray passes underneath it.
    // Its actual shadow falls 10 cm to the right of the plate, beyond the sample.
    scene.meshes[0].primitives.add(square(0.024, 0.05, {1.09, 0, 0.09}))
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.samples                         = 1
    renderer.settings.shadows.enabled                 = false
    renderer.settings.environmentIntensity            = 0
    renderer.settings.solarSky.enabled                = false
    renderer.settings.toneMapper                      = .Clamp
    renderer.settings.screenSpace.enabled             = true
    renderer.settings.screenSpace.occlusion.enabled   = false
    renderer.settings.screenSpace.reflections.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    const Size = 129_u32
    let camera         = overhead({})
    let projection     = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let (x, y)         = pixelOf(projection, {0.375, 0, 0}, Size)
    let (openX, openY) = pixelOf(projection, {-0.6, 0, 0}, Size)
    let target         = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(target)
    for resolution in [ScreenSpaceResolution.Half, .Full]
    {
        renderer.settings.contactShadows = {enabled: true, resolution: resolution, samples: 12, maxDistance: 0.1}
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let shortRay = expect Prism.readTarget(gpu, target)
        renderer.settings.contactShadows.maxDistance = 0.5
        renderer.settings.contactShadows.viewFraction = 0.01
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let scaledRay = expect Prism.readTarget(gpu, target)
        renderer.settings.contactShadows.viewFraction = 0
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let longRay = expect Prism.readTarget(gpu, target)
        let lit     = linearRed(shortRay, x, y)
        Swag.require(Math.abs(linearRed(scaledRay, x, y) - lit) < 0.005, "the contact ray exceeded its view-relative reach")
        Swag.require(lit > 0.1 and Math.abs(linearRed(longRay, x, y) / lit - 0.3) < 0.04)
        Swag.require(Math.abs(linearRed(longRay, openX, openY) - linearRed(shortRay, openX, openY)) < 0.005)
    }

    // Close up, a 16 mm gap falls inside the default depth tolerance. The first
    // few samples must resolve it without shadowing the adjacent flat ground.
    var closeView = overhead({1, 0, 0})
    closeView.distance = 0.45
    let closeProjection = closeView.viewMatrix().multiplied(closeView.projectionMatrix(1))
    let (nearX, nearY)  = pixelOf(closeProjection, {1.054, 0, 0}, Size)
    let (farX, farY)    = pixelOf(closeProjection, {1.12, 0, 0}, Size)
    let (gapX, gapY)    = pixelOf(closeProjection, {1.12, 0, 0.09}, Size)
    renderer.settings.contactShadows.enabled = false
    expect renderer.render(ref world, closeView, target, {0, 0, 0, 1})
    let reference = expect Prism.readTarget(gpu, target)
    let unblocked = linearRed(reference, gapX, gapY)
    for resolution in [ScreenSpaceResolution.Half, .Full]
    {
        renderer.settings.contactShadows = {enabled: true, resolution: resolution, viewFraction: 0.4, refineIntersections: true}
        expect renderer.render(ref world, closeView, target, {0, 0, 0, 1})
        let image  = expect Prism.readTarget(gpu, target)
        let shaded = linearRed(image, nearX, nearY)
        let open   = linearRed(image, farX, farY)
        let gap    = linearRed(image, gapX, gapY)
        Console.printf("contact shadow: % near, % open, % under raised plate\n", shaded, open, gap)
        Swag.require(open > 0.1 and shaded < open * 0.6)
        Swag.require(unblocked > 0.1 and Math.abs(gap - unblocked) < 0.005, "a foreground plate casts a false contact shadow below it")
    }
}

// A local light seen at a grazing angle projects the ground onto a cube
// side. Neither a wide PCF nor a blocker search may count that same plane.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 65_u32
    let place: [1] Matrix4x4 = [Matrix4x4.createTranslation({-3, 1, 0})]
    let camera = overhead({})
    let maps   = ShadowSettings{atlasSize: 512, localMaxSize: 128, localMinSize: 128, filterRadius: 4, normalOffset: 0.5}
    for radius in [0.0_f32, 0.2_f32]
    {
        let lamp: [1] Light = [Light{kind: .Point, intensity: 16, range: 6, radius: radius}]
        let ground          = litGround(lamp, place)
        let open            = expect renderLinear(gpu, ref ground, camera, shadows: false, size: Size)
        let filtered        = expect renderLinear(gpu, ref ground, camera, size: Size, maps: maps)
        for x in 24 until 41
        {
            let expected = linearRed(open, x, 32)
            let actual   = linearRed(filtered, x, 32)
            Swag.require(expected > 0.04 and actual >= expected * 0.98, "a local shadow darkens its own receiver")
        }
    }
}

// The shadow of a single roof crosses from the -Y to the +X face of the lamp's
// cube map. Its edge continues across the same ground through that join.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    const Size = 224_u32
    let lamp: [1] Light = [{kind: .Point, intensity: 22, range: 11}]
    let place: [1] Matrix4x4 = [Matrix4x4.createTranslation({0, 1.8, 0})]
    var scene = litGround(lamp, place)
    var roof  = primitiveOf(0)
    addQuad(ref roof, {0.55, 0.75, 0.81}, {1.70, 0, 0}, {0, 0, -0.54})
    scene.meshes[0].primitives.add(#move roof)

    let camera = OrbitCamera{target: {1.77, 0, 0.92}, distance: 4.3, pitch: Angle.fromDegrees(78),
                             sceneRadius: 14, nearClip: 0.08, verticalFov: Angle.fromDegrees(45)}
    let view = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let maps = ShadowSettings{atlasSize: 1024, localMaxSize: 128, localMinSize: 128, filterRadius: 2}
    for radius in [0.0_f32, 0.36_f32]
    {
        scene.lights[0].radius = radius
        let open   = expect renderLinear(gpu, ref scene, camera, shadows: false, size: Size)
        let shaded = expect renderLinear(gpu, ref scene, camera, size: Size, maps: maps)
        var jump, highest: f32
        var lowest = 1.0_f32
        for i in 32
        {
            let at = view.transformPoint({1.8, 0, 1.13 + cast(f32, i) * 0.021})
            let x = cast(s32, (at.x + 1) * 0.5 * Size + 0.5)
            let y = cast(s32, (1 - at.y) * 0.5 * Size)
            let openLeft  = linearRed(open, x - 1, y)
            let openRight = linearRed(open, x, y)
            Swag.require(openLeft > 0.05 and openRight > 0.05)
            let left  = linearRed(shaded, x - 1, y) / openLeft
            let right = linearRed(shaded, x, y) / openRight
            let visibility = (left + right) * 0.5
            jump    = Math.max(jump, Math.abs(left - right))
            lowest  = Math.min(lowest, visibility)
            highest = Math.max(highest, visibility)
        }

        Swag.require(lowest < 0.3 and highest > 0.9, "the roof edge does not cross the cube join")
        Swag.require(jump < 0.14, Format.toString("local shadow visibility jumps by % at the cube join", jump))
    }
}
