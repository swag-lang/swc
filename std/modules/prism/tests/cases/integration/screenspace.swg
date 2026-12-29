#global private

using Core, Core.Math

// An axis-aligned box of a test scene.
struct ScreenTestBox
{
    low:  Vector3
    high: Vector3
}

// Adds to `primitive` an axis-aligned box from `low` to `high`, with flat normals: four vertices
// per face and two counter-clockwise triangles seen from outside.
func addBox(primitive: *Prism.Primitive, low, high: Vector3)
{
    let normals: [6] Vector3 = [{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}]
    for normal in normals
    {
        // Two axes across the face, ordered so that their cross product is the normal.
        var u = Vector3{normal.y + normal.z, 0, normal.x}
        if normal.y != 0
        {
            u = {0, 0, normal.y}
        }

        let v      = normal.cross(u)
        let center = (low + high) * 0.5
        let half   = (high - low) * 0.5
        let first  = cast(u32, primitive.positions.count)
        for corner in 4
        {
            let su: f32 = (corner == 1 or corner == 2) ? 1 : -1
            let sv: f32 = corner >= 2 ? 1 : -1
            let p       = normal + u * su + v * sv
            primitive.positions.add(center + Vector3{p.x * half.x, p.y * half.y, p.z * half.z})
            primitive.normals.add(normal)
        }

        let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
        primitive.indices.add(indices)
    }
}

// Adds a mesh of `boxes` with material `material` and a node placing it.
func addBoxes(scene: *Prism.Scene, boxes: [..] const ScreenTestBox, material: u32)
{
    var primitive: Prism.Primitive
    for box in boxes
    {
        addBox(ref primitive, box.low, box.high)
    }

    primitive.material = material
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: cast(u32, scene.meshes.count - 1)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
}

// Returns the pixel of a `width` by `height` image where `camera` sees `point`, from its top left.
func pixelOf(camera: Prism.OrbitCamera, point: Vector3, width, height: u32)->struct {x: s32, y: s32}
{
    let m = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
    let p = [point.x, point.y, point.z, 1_f32]
    var clip: [4] f32
    for j in 4
    {
        for i in 4
        {
            clip[j] += p[i] * m.m[i, j]
        }
    }

    let x = (clip[0] / clip[3] * 0.5 + 0.5) * width
    let y = (0.5 - clip[1] / clip[3] * 0.5) * height
    return {cast(s32, x), cast(s32, y)}
}

// Returns the mean red of the five by five pixels around `at`.
func meanRed(image: Pixel.Image, at: struct {x: s32, y: s32})->f32
{
    var total = 0_f32
    for dy in 5
    {
        for dx in 5
        {
            total += cast(f32, image.pixelColor(at.x + cast(s32, dx) - 2, at.y + cast(s32, dy) - 2).r)
        }
    }

    return total / 25
}

// Renders `frames` frames of `world` and returns the image of the last.
func renderFrames(gpu: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, width, height, frames: u32)->Pixel.Image
{
    let target = expect gpu.createTarget({width: width, height: height})
    defer gpu.destroyTarget(target)
    for _ in frames
    {
        expect renderer.render(world, camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Check every fused reduction against the previous stored level, including the tail where
// one axis has already reached one texel. Reading row zero in texture coordinates keeps
// the parent and child footprints aligned.
func checkDepthPyramid(gpu: Prism.IDevice, graph: *const RenderGraph)
{
    for resource in graph.resources where resource.name == "hierarchical depth"
    {
        var below = expect Prism.readTexture(gpu, {resource.texture})
        for level in 1 until resource.textureDesc.levels
        {
            let image = expect Prism.readTexture(gpu, {resource.texture, level})
            for y in image.height
            {
                for x in image.width
                {
                    var near = 1_f32
                    var far  = 0_f32
                    for i in 4_s32
                    {
                        let child = texelAt(below, Math.min(2 * x + (i & 1), below.width - 1), Math.min(2 * y + (i >> 1), below.height - 1))
                        near = Math.min(near, child.x)
                        far  = Math.max(far, child.y)
                    }

                    let actual = texelAt(image, x, y)
                    Swag.require(actual.x == near and actual.y == far)
                }
            }

            below = image
        }

        let root = texelAt(below, 0, 0)
        Swag.require(root.x < root.y)
        return
    }

    Swag.require(false, "the rendered frame has no hierarchical depth texture")
}

// The ambient occlusion darkens the inner corner of a floor and a wall, and leaves the open floor
// away from the wall unoccluded.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    let boxes: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)

    // The depth pyramid is read after the frame, so its memory must not hold later transients.
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.aliasTransients     = false
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView = .AmbientOcclusion
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.3, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    let image  = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
    let corner = meanRed(image, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
    let open   = meanRed(image, pixelOf(camera, {0, 0, 1.2}, 96, 64))
    Console.printf("screen-space occlusion: corner %, open floor %\n", corner, open)
    Swag.require(open > 235, "the open floor is unoccluded")
    Swag.require(corner < open * 0.8, "the corner is occluded")
    checkDepthPyramid(gpu, ref renderer.graph)

    discard renderFrames(gpu, ref renderer, ref world, camera, 7, 65, 2)
    checkDepthPyramid(gpu, ref renderer.graph)

    // At a grazing view the narrow slice quadrature used to darken open
    // receivers according to the angle of that frame's sampling pattern.
    var grazing = camera
    grazing.distance = 2
    grazing.pitch    = Angle.fromDegrees(13)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    var leastVisible = 255_f32
    for frame in 12
    {
        grazing.target = {cast(f32, frame) * 0.035, 0, 1.4}
        expect renderer.render(ref world, grazing, target, {0, 0, 0, 1})
        let frameImage = expect Prism.readTarget(gpu, target)
        leastVisible = Math.min(leastVisible, meanRed(frameImage, pixelOf(grazing, grazing.target, 96, 64)))
    }

    Swag.check(leastVisible >= 253, Format.toString("A grazing view darkens an open floor to %", leastVisible))

    // A close-up of a miniature can project the search radius far beyond the viewport.
    // Even then the visible wall must block light at the foot of the wall.
    renderer.settings.screenSpace.occlusion.radius = 1000
    let closeUp = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 12)
    let inner   = meanRed(closeUp, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
    let outer   = meanRed(closeUp, pixelOf(camera, {0, 0, 1.2}, 96, 64))
    Console.printf("large occlusion radius: corner %, floor %\n", inner, outer)
    Swag.require(inner < outer * 0.8, "a large projected radius skips the nearby wall")

    // Two separate faces with a strip of sky between them. The foreground
    // edge must not become a solid wall shading the entire strip behind it.
    var separate: Prism.Scene
    separate.materials.add(Prism.Material{})
    let panels: [2] ScreenTestBox = [{{-2, -2, -0.1}, {-0.1, 2, 0}}, {{0.1, -2, 0.5}, {2, 2, 0.6}}]
    addBoxes(ref separate, panels, 0)
    expect renderer.upload(ref separate)
    var panelsWorld: Prism.RenderWorld
    panelsWorld.extract(ref separate)
    camera.target = {}
    camera.pitch  = Angle.fromDegrees(0)
    let panelsImage = renderFrames(gpu, ref renderer, ref panelsWorld, camera, 256, 192, 12)
    let edge        = meanRed(panelsImage, pixelOf(camera, {-0.18, 0, 0}, 256, 192))
    let far         = meanRed(panelsImage, pixelOf(camera, {-1.5, 0, 0}, 256, 192))
    Console.printf("occlusion across a gap: edge %, open %\n", edge, far)
    Swag.require(far > 235 and edge > far * 0.9, "a disconnected foreground edge casts a dark halo")
}

// Reduced-rate phases see different neighbors along a thin contact. A sparse phase must
// not bring the filtered visibility all the way back to its noisy estimate.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{})
    let ground: [1] ScreenTestBox = [{{-8, -0.13, -7}, {8, 0, 7}}]
    addBoxes(ref scene, ground, 0)
    var exhibits: Array!{ScreenTestBox}
    for i in 6
    {
        let x      = -1.60 + cast(f32, i) * 0.64
        let height = 0.26 + cast(f32, i % 3) * 0.18
        exhibits.add({{x - 0.22, 0.11, -1.62}, {x + 0.22, height, -0.72}})
        exhibits.add({{x - 0.20, 0, -1.50}, {x - 0.12, 0.12, -0.83}})
        exhibits.add({{x + 0.12, 0, -1.50}, {x + 0.20, 0.12, -0.83}})
    }

    addBoxes(ref scene, exhibits.toSlice(), 0)
    let plinth: [3] ScreenTestBox = [{{-2.27, 0, -3.2}, {2.28, 0.18, -2.25}},
                                     {{-1.6, 0.18, -3.00}, {-0.9, 0.52, -2.55}},
                                     {{0.68, 0.18, -3.00}, {1.38, 0.63, -2.55}}]
    addBoxes(ref scene, plinth, 0)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 640, height: 360})
    defer gpu.destroyTarget(target)
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, preparePipelines: false, pacing: .Fixed})
    renderer.settings = {toneMapper: .Clamp, samples: 1, shadows: {enabled: false}, solarSky: {enabled: false},
                         resolution: {maxPixels: 0, maxScale: 1}, visibilityBuffer: false, softwareRaster: false, gpuCulling: false}
    renderer.settings.tracedReflections.enabled           = false
    renderer.settings.globalIllumination.enabled           = false
    renderer.settings.screenSpace.enabled                 = true
    renderer.settings.screenSpace.occlusion               = {radius: 0.69, slices: 2, steps: 6}
    renderer.settings.screenSpace.diffuse.enabled          = false
    renderer.settings.screenSpace.reflections.enabled      = false
    renderer.settings.screenSpace.antiAliasing.enabled     = false
    renderer.settings.screenSpace.debugView                = .AmbientOcclusion
    expect renderer.upload(ref scene)

    let lens   = Prism.Camera{verticalFov: Angle.fromDegrees(38), nearPlane: 0.1, farPlane: 30}
    let camera = Prism.RenderCamera{view: Matrix4x4.createLookAt({0.63, 1.16, 5.2}, {0.05, 0.04, -1.32}, Vector3.UnitY),
                                    projection: lens.projectionMatrix(16.0_f32 / 9)}
    let view   = renderer.createView()
    let timing = Prism.RenderViewTiming{displaySeconds: 1.0_f32 / 60, simulationSeconds: 1.0_f32 / 60}
    let request = Prism.RenderView{view: view, explicitCamera: ref camera, settings: renderer.settings, target: target, timing: ref timing}
    for _ in 40
    {
        expect renderer.renderViews(ref world, [request])
    }

    var previous = expect Prism.readTarget(gpu, target)
    var jumps: u32
    for _ in 19
    {
        expect renderer.renderViews(ref world, [request])
        let image = expect Prism.readTarget(gpu, target)
        for y in 143_s32 until 213
        {
            for x in 133_s32 until 506
            {
                let red = cast(s32, image.pixelColor(x, y).r)
                let old = cast(s32, previous.pixelColor(x, y).r)
                jumps += Math.abs(red - old) > 40 ? 1 : 0
            }
        }

        previous = #move image
    }

    Console.printf("thin contact occlusion: % large jumps\n", jumps)
    Swag.check(jumps <= 6, "thin contacts flash between reduced-rate sampling phases")
    Swag.check(previous.pixelColor(320, 187).r < 155, "the occlusion lost the contact under the stand")
    Swag.check(previous.pixelColor(320, 283).r >= 250, "the open floor darkened")
}

// Resizing across the half-rate threshold keeps the occlusion grid bounded and the contact visible.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    let boxes: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.debugView = .AmbientOcclusion
    renderer.settings.screenSpace.diffuse.enabled = false
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.screenSpace.antiAliasing.enabled = false
    renderer.settings.screenSpace.occlusion.resolution = .Half
    renderer.settings.shadows.enabled = false
    renderer.settings.resolution = {maxPixels: 0, minScale: 1, upscaling: .Spatial}
    expect renderer.upload(ref scene)

    let size = 960_u32
    let target = expect gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0.3, 0}, distance: 4, pitch: Angle.fromDegrees(30), sceneRadius: 5}
    let corner = pixelOf(camera, {0, 0.03, -0.97}, size, size)
    let open   = pixelOf(camera, {0, 0, 1.2}, size, size)
    for edge in [960_u32, 959, 958, 959, 960]
    {
        renderer.settings.resolution.maxScale = cast(f32, edge) / size
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(renderer.temporal.width == edge and renderer.temporal.height == edge)
        var found = false
        for ref resource in renderer.graph.resources where resource.name == "ambient occlusion"
        {
            found = true
            Swag.check(resource.textureDesc.width == 480 and resource.textureDesc.height == 480,
                       "changing the render scale inflated the occlusion grid")
        }

        Swag.require(found)
        let image = expect Prism.readTarget(gpu, target)
        Swag.check(meanRed(image, open) > 235 and meanRed(image, corner) < 225,
                   "changing the render scale erased the corner or darkened the open floor")
    }
}

// The shading reads the ambient occlusion through its one input: the lit corner of a floor and a
// wall darkens, and the lit open floor keeps its color, against the same frame without it. The
// studio environment lights the scene, without the solar sky's sun, whose direct light the
// occlusion does not scale.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    checkCornerOcclusion(gpu, false)

    // A metal has no diffuse response. With reflections disabled on screen, only the sky
    // reflected through the probe field can darken at the foot of the wall.
    if Prism.GlobalIllumination.isSupported(gpu)
    {
        checkCornerOcclusion(gpu, true)
    }
}

func checkCornerOcclusion(gpu: Prism.IDevice, probes: bool)
{
    var scene: Prism.Scene
    var material = Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9}
    if probes
    {
        material.metallic = 1
    }

    scene.materials.add(material)
    let boxes: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.3, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    var corner, open: [2] f32
    for enabled in 2
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
        renderer.settings.solarSky.enabled    = false
        renderer.settings.screenSpace.enabled = enabled == 1
        if probes
        {
            renderer.settings.screenSpace.enabled              = true
            renderer.settings.screenSpace.occlusion.enabled    = enabled == 1
            renderer.settings.screenSpace.reflections.enabled  = false
            renderer.settings.screenSpace.diffuse.enabled      = false
            renderer.settings.screenSpace.antiAliasing.enabled = false
            with ref renderer.settings.globalIllumination
            {
                .enabled      = true
                .probeCounts  = [8, 8, 8]
                .probeSpacing = 1.5
                .cascades     = 1
                .raysPerProbe = 64
                .rayBudget    = 8 * 8 * 8 * 64
            }
        }

        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let image = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
        corner[enabled] = meanRed(image, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
        open[enabled]   = meanRed(image, pixelOf(camera, {0, 0, 1.2}, 96, 64))
    }

    Console.printf("screen-space shading (probes %): corner % then %, open floor % then %\n", probes, corner[0], corner[1], open[0], open[1])
    Swag.require(corner[1] < corner[0] * 0.9, "the occlusion darkens the lit corner")
    Swag.require(Math.abs(open[1] - open[0]) <= open[0] * 0.03, "the open floor keeps its light")
}

// A wall in front of a translucent sheet cannot occlude its backlight. With
// complete diffuse transmission the reflected bounce must also disappear.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, metallic: 0, roughness: 1, ior: 1,
                                       diffuseTransmission: {factor: 1, color: {1, 0, 0}}})
    let boxes: [2] ScreenTestBox = [{{-4, -0.02, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}]
    addBoxes(ref scene, boxes, 0)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.3, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled                 = false
    renderer.settings.globalIllumination.enabled       = false
    renderer.settings.screenSpace.enabled              = true
    renderer.settings.screenSpace.reflections.enabled  = false
    renderer.settings.screenSpace.antiAliasing.enabled = false
    var sky = uniformEnvironment(0.5)
    expect renderer.setEnvironment(sky, {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 16,
                                         irradianceSize: 8, sheenSize: 8, sheenSamples: 8})
    expect renderer.upload(ref scene)
    for bounce in [false, true]
    {
        renderer.settings.screenSpace.diffuse.enabled = bounce
        let image  = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 4)
        let corner = meanRed(image, pixelOf(camera, {0, 0.03, -0.97}, 96, 64))
        let open   = meanRed(image, pixelOf(camera, {0, 0, 1.2}, 96, 64))
        Console.printf("transmitted light (bounce %): corner %, open %\n", bounce, corner, open)
        Swag.require(open > 64 and Math.abs(corner - open) < open * 0.03, "the front wall darkens the transmitted light")
    }
}

// A mirror floor reflects an emissive cube above it: the reflection view shows its red light
// where the mirror image of the cube is seen, and nothing on the floor beside it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.05})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 4})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0.6, -0.4}, {0.4, 1.4, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 1)

    // A one-pixel matte strip in front of the reflected cube must not borrow the mirror's light.
    scene.materials.add(Prism.Material{roughness: 1})
    let strip: [1] ScreenTestBox = [{{-0.006, 1, 2.49}, {0.006, 1.5, 2.5}}]
    addBoxes(ref scene, strip, 2)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView = .Reflections
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.5, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 5

    let foreground = world.instanceOf(2)
    world.setTransform(foreground, Matrix4x4.createTranslation({10, 0, 0}))

    // The mirror image of the cube's center, where the line from the eye to it crosses the floor.
    let eye     = camera.position()
    let mirror  = Vector3{0, -1, 0}
    let crossed = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    let image   = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 3)
    let seen    = pixelOf(camera, crossed, 96, 64)
    let beside  = pixelOf(camera, {2.5, 0, crossed.z}, 96, 64)
    let red     = image.pixelColor(seen.x, seen.y)
    let empty   = image.pixelColor(beside.x, beside.y)
    Console.printf("screen-space reflection: mirror % % %, beside % % %\n", red.r, red.g, red.b, empty.r, empty.g, empty.b)
    Swag.require(red.r > 100 and cast(s32, red.r) > cast(s32, red.g) * 3, "the mirror shows the red cube")
    Swag.require(empty.r < 30, "the floor beside reflects nothing on screen")

    world.setTransform(foreground, Matrix4x4.createIdentity())
    let center = pixelOf(camera, crossed, 97, 64)
    renderer.settings.screenSpace.debugView = .Roughness
    let mask = renderFrames(gpu, ref renderer, ref world, camera, 97, 64, 1)
    Swag.require(mask.pixelColor(center.x, center.y).r > 240 and mask.pixelColor(center.x + 1, center.y).r < 40, "only the center pixel sees the matte strip")
    renderer.settings.screenSpace.debugView = .Reflections
    for resolution in [ScreenSpaceResolution.Half, .Full]
    {
        renderer.settings.screenSpace.reflections.resolution = resolution
        discard renderFrames(gpu, ref renderer, ref world, camera, 97, 64, 4)
        for _ in 4
        {
            let frame = renderFrames(gpu, ref renderer, ref world, camera, 97, 64, 1)
            Swag.require(frame.pixelColor(center.x, center.y).r < 5, "no mirror light leaks onto the thin foreground")
            Swag.require(frame.pixelColor(center.x + 2, center.y).r > 60, "the mirror retains its reflection next to the thin foreground")
        }
    }
}

// Moving the reflected emitter should shorten the mirror's history. A pan of the same scene keeps it.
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

    var scene: Scene
    scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0.045})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0, 0}, emissiveStrength: 4})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0.6, -0.4}, {0.4, 1.4, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 1)
    var world: RenderWorld
    world.extract(ref scene)
    let emitter = world.instanceOf(1)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.antiAliasing.enabled = false
    renderer.settings.screenSpace.reflections.resolution = .Half
    renderer.settings.screenSpace.debugView = .Reflections
    renderer.settings.aliasTransients = false
    renderer.settings.tracedReflections.enabled = false
    expect renderer.upload(ref scene)

    let target = expect gpu.createTarget({width: 160, height: 96})
    defer gpu.destroyTarget(target)
    var camera = OrbitCamera{target: {0, 0.5, 0}, distance: 4, pitch: Angle.fromDegrees(25), sceneRadius: 5}
    for _ in 4
    {
        expect renderer.render(ref world, camera, target, {})
    }

    for movingEmitter in [false, true]
    {
        if movingEmitter
        {
            world.setTransform(emitter, Matrix4x4.createTranslation({0.15, 0, 0}))
        }
        else
        {
            camera.target.x += 0.15
        }

        expect renderer.render(ref world, camera, target, {})
        var hits, reactive: u32
        for ref resource in renderer.graph.resources where resource.name == "reflection hit distance"
        {
            let distance = expect Prism.readTexture(gpu, {resource.texture})
            for y in distance.height
            {
                for x in distance.width
                {
                    let hit = texelAt(distance, x, y).x
                    hits     += hit != 0 ? 1 : 0
                    reactive += hit < 0 ? 1 : 0
                }
            }
        }

        Console.printf("mirror hits %, reactive %, moving emitter %\n", hits, reactive, movingEmitter)
        Swag.require(hits > 12, "the mirror must see the emitter")
        Swag.check(movingEmitter ? reactive > 8 : reactive == 0, "only the moving emitter makes the mirror reactive")
    }
}

// A floor mirror must not reflect the visible front of a one-sided panel when its ray reaches
// the back. Tilting the same panel toward the mirror makes the reflection valid.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{metallic: 1, roughness: 0})
    scene.materials.add(Prism.Material{unlit: true, baseColor: {1, 0, 0, 1}})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    addBoxes(ref scene, floor, 0)

    var panel:   Prism.Primitive
    let corners: [4] Vector3 = [{-0.7, 0, 0.7}, {0.7, 0, 0.7}, {0.7, 0, -0.7}, {-0.7, 0, -0.7}]
    panel.positions.add(corners)
    for _ in 4
    {
        panel.normals.add({0, 1, 0})
    }

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    panel.indices.add(indices)
    panel.material = 1
    var mesh: Prism.Mesh
    mesh.primitives.add(#move panel)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Prism.Node{mesh: 1, translation: {0, 0.85, 0}})
    scene.roots.add(1)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled   = true
    renderer.settings.screenSpace.reflections.resolution = .Full
    renderer.settings.screenSpace.debugView = .Reflections
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.5, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 5
    let eye        = camera.position()
    let panelImage = Vector3{0, -0.85, 0}
    let receiver   = eye + (panelImage - eye) * (eye.y / (eye.y - panelImage.y))
    let sample     = pixelOf(camera, receiver, 120, 80)
    let back       = renderFrames(gpu, ref renderer, ref world, camera, 120, 80, 5)
    let backRed    = meanRed(back, sample)

    scene.nodes[1].rotation = Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(65).radians)
    world.extract(ref scene)
    let front    = renderFrames(gpu, ref renderer, ref world, camera, 120, 80, 5)
    let frontRed = meanRed(front, sample)
    Swag.require(frontRed > 50 and backRed < 5, "the floor mirror shows a panel from its back")

    // The light now makes a narrow highlight pointing from the panel toward the camera. The
    // panel still faces the mirror, but that highlight cannot leave it in the mirror's direction.
    scene.materials[1] = Prism.Material{metallic: 1, roughness: 0.22, baseColor: {1, 0.05, 0.05, 1}}
    expect renderer.upload(ref scene)
    world.extract(ref scene)
    let panelPoint = scene.nodes[1].translation
    let tilt       = Angle.fromDegrees(65).radians
    let normal     = Vector3{0, Math.cos(tilt), Math.sin(tilt)}
    let toCamera   = (eye - panelPoint).normalized()
    let direction  = normal * (2 * normal.dot(toCamera)) - toCamera
    let lightPose  = Matrix4x4.createLookAt({}, -direction, {0, 1, 0}).inverted()
    discard world.addLight(Prism.Light{kind: .Directional, intensity: 6}, lightPose)
    renderer.settings.screenSpace.debugView = .None
    let seen    = renderFrames(gpu, ref renderer, ref world, camera, 120, 80, 5)
    let lit     = pixelOf(camera, panelPoint, 120, 80)
    let seenRed = meanRed(seen, lit)
    renderer.settings.screenSpace.debugView = .Reflections
    let reflection   = renderFrames(gpu, ref renderer, ref world, camera, 120, 80, 5)
    let reflectedRed = meanRed(reflection, sample)
    Console.printf("metallic panel red from the camera %, from the mirror %\n", seenRed, reflectedRed)
    Swag.require(seenRed > 120 and reflectedRed < seenRed * 0.2,
                 "the mirror borrows a metallic highlight that only faces the camera")
}

// An object that moves right between two frames has motion toward +X in the G-buffer, and the
// still floor has none.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0, -0.4}, {0.4, 0.8, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 0)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    expect renderer.upload(ref scene)
    renderer.settings.screenSpace.debugView   = .MotionVectors
    renderer.settings.screenSpace.motionRange = 0.05
    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.4, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(20)
    camera.sceneRadius = 5

    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let onCube  = pixelOf(camera, {0.1, 0.4, 0.4}, 96, 64)
    let onFloor = pixelOf(camera, {2, 0, 1.5}, 96, 64)

    for sparse in [false, true]
    {
        var world: Prism.RenderWorld
        world.extract(ref scene)
        var moving = world.instanceOf(1)
        if sparse
        {
            var retired: [4096] InstanceHandle
            world.remove(moving)
            let identity = Matrix4x4.createIdentity()
            for ref handle in retired
            {
                deref handle = world.add(1, identity)
            }

            moving = world.add(1, identity)
            for handle in retired
            {
                world.remove(handle)
            }

            Swag.require(world.instanceCount() == 2 and moving.slot >= retired.count)
        }

        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(renderer.temporal.sparseSnapshot == sparse)
        world.setTransform(moving, Matrix4x4.createTranslation({0.1, 0, 0}))
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        let image = expect Prism.readTarget(gpu, target)
        let moved = image.pixelColor(onCube.x, onCube.y)
        let still = image.pixelColor(onFloor.x, onFloor.y)
        Console.printf("screen-space motion: sparse %, cube % %, floor % %\n", sparse, moved.r, moved.g, still.r, still.g)
        Swag.require(moved.r > 150, "the cube moves toward +X")
        Swag.require(Math.abs(cast(s32, still.r) - 128) <= 3 and Math.abs(cast(s32, still.g) - 128) <= 3, "the floor does not move")
    }
}

// The contact-shadow pass reads the G-buffer and feeds the selected directional light in the
// forward pass through a sampled graph resource.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}})
    let boxes: [1] ScreenTestBox = [{{-1, -0.2, -1}, {1, 0, 1}}]
    addBoxes(ref scene, boxes, 0)

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled    = true
    renderer.settings.contactShadows.enabled = true
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    discard world.addLight(Prism.Light{kind: .Directional, intensity: 3}, Matrix4x4.createIdentity())

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 3
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 2
    let target = expect gpu.createTarget({width: 65, height: 49})
    defer gpu.destroyTarget(target)
    renderer.settings.contactShadows.strength = 0
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    Swag.require(not renderer.contactShadows.isPrepared())
    renderer.settings.contactShadows.strength = 0.7
    for resolution in [ScreenSpaceResolution.Half, .Full]
    {
        renderer.settings.contactShadows.resolution = resolution
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(livePasses(ref renderer, "contact shadows") == 1)
        let mask = accessOf(ref renderer, "forward", "contact shadows", .Sampled)
        Swag.require(mask != null and mask.textureDesc.format == .Rg16Float)
        Swag.require(mask.textureDesc.width == 65)
        Swag.require(mask.textureDesc.height == 49)
    }
}

// Every screen-space pass of a frame is timed on the GPU, and the test prints what each costs,
// with ambient occlusion, reflections, diffuse light and contact shadows on a small frame,
// against the same frames without them. Each pass keeps its shortest time after a warm-up, and
// the frame its shortest GPU time, which other work on a shared machine only lengthens.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.8, 0.8, 1}, metallic: 0.5, roughness: 0.3})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0.2, 0}, emissiveStrength: 4})
    let room: [3] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-4, 0, -1.2}, {4, 2, -1}}, {{-2.2, 0, -1}, {-2, 2, 2}}]
    let cube: [1] ScreenTestBox = [{{-0.4, 0.6, -0.4}, {0.4, 1.4, 0.4}}]
    addBoxes(ref scene, room, 0)
    addBoxes(ref scene, cube, 1)
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Prism.Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 4)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.5, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(25)
    camera.sceneRadius = 5

    const Names: [15] string = ["g-buffer", "hierarchical depth", "signal guide", "camera cut", "ambient occlusion", "ambient occlusion history",
                                "reflection trace", "reflection resolve", "reflections", "diffuse trace", "diffuse resolve",
                                "indirect diffuse", "contact shadows", "lit scene copy", "forward"]
    const WarmUp = 8
    const Frames = 48
    var gpuMs: [2] f64
    var best:  [15] f64
    for enabled in 2
    {
        var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled         = enabled == 1
        renderer.settings.screenSpace.diffuse.enabled = true
        renderer.settings.contactShadows.enabled      = enabled == 1
        expect renderer.upload(ref scene)
        var world: Prism.RenderWorld
        world.extract(ref scene)

        let target = expect gpu.createTarget({width: 320, height: 180})
        defer gpu.destroyTarget(target)
        gpuMs[enabled] = Swag.F64.Max
        for i in Frames
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            let stats = renderer.frameStats()
            if i < WarmUp or not stats.gpuTimed
            {
                continue
            }

            Swag.require(stats.passesMs <= stats.gpuMs)
            gpuMs[enabled] = Math.min(gpuMs[enabled], stats.gpuMs)
            if enabled
            {
                for name, j in Names
                {
                    let ms = stats.passMs(name)
                    if ms > 0
                    {
                        best[j] = best[j] == 0 ? ms : Math.min(best[j], ms)
                    }
                }
            }
        }
    }

    for name, j in Names
    {
        Swag.require(best[j] > 0, "a screen-space pass is timed")
        Console.printf("screen-space cost at 320x180: % % ms\n", name, best[j])
    }

    Console.printf("screen-space cost at 320x180: frame GPU best % ms without, % ms with\n", gpuMs[0], gpuMs[1])
}

// Returns a renderer for the anti-aliasing tests: single-sampled, the screen-space lighting on
// with its lighting passes off, the contact shadows of the solar sky's sun included, and temporal
// anti-aliasing as `antiAliasing` says.
func antiAliasingRenderer(gpu: Prism.IDevice, scene: *Prism.Scene, antiAliasing: bool, samples: u32 = 1)->Prism.Renderer
{
    var result = expect Prism.Renderer.create(gpu, {quality: .Reference})
    with ref result.settings
    {
        .samples = samples
        .screenSpace.enabled              = true
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.antiAliasing.enabled = antiAliasing
        .contactShadows.enabled           = false
    }

    expect result.upload(scene)
    return result
}

// Returns how many pixels of `image` have a red between 10 and 90 percent of `full`, the red of a
// covered pixel, and the mean absolute difference of their red with `other`.
func partialPixels(image, other: Pixel.Image, full: f32)->struct {count: u32, difference: f32}
{
    var result: #returntype
    var sum = 0_f32
    for y in image.height
    {
        for x in image.width
        {
            let red = cast(f32, image.pixelColor(cast(s32, x), cast(s32, y)).r)
            if red > full * 0.1 and red < full * 0.9
            {
                result.count += 1
                sum += Math.abs(red - cast(f32, other.pixelColor(cast(s32, x), cast(s32, y)).r))
            }
        }
    }

    result.difference = result.count ? sum / result.count : 0
    return result
}

// A bright panel uncovers a stationary dim grille. The newly visible bars can lock
// their subpixel coverage, but must not keep the panel's light from earlier frames.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {0.1, 0.1, 0.1, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, unlit: true})
    let wall:  [1] ScreenTestBox = [{{-8, -8, -0.2}, {8, 8, -0.1}}]
    let panel: [1] ScreenTestBox = [{{-0.8, -0.8, 0.2}, {0.8, 0.8, 0.3}}]
    var bars:  Array!{ScreenTestBox}
    for i in 9
    {
        let x = cast(f32, i) * 0.16 - 0.64
        bars.add({{x - 0.018, -1, 0}, {x + 0.018, 1, 0.01}})
    }

    addBoxes(ref scene, wall, 0)
    addBoxes(ref scene, bars.toSlice(), 1)
    addBoxes(ref scene, panel, 2)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.distance    = 4
    camera.sceneRadius = 8
    var renderer = antiAliasingRenderer(gpu, ref scene, true)
    renderer.settings.toneMapper     = .Clamp
    renderer.settings.exposure.scale = 1
    let target = expect gpu.createTarget({width: 97, height: 65})
    defer gpu.destroyTarget(target)
    for _ in 12
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    world.setTransform(world.instanceOf(2), Matrix4x4.createTranslation({4, 0, 0}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)
    var peak  = 0_f32
    for x in 40 until 57
    {
        peak = Math.max(peak, image.pixelColor(x, 32).toLinear().x)
    }

    Swag.require(peak > 0.02 and peak < 0.13, "the uncovered grille should retain its bars without the bright panel's history")
}

// Temporal anti-aliasing resolves the jitter: a glowing box seen against a black background has
// only covered and empty pixels in a single-sampled frame, and partly covered pixels along its
// edges once the jittered frames accumulate, close to those of four samples per pixel.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 1, 1}, emissiveStrength: 1})
    let box: [1] ScreenTestBox = [{{-0.6, -0.6, -0.6}, {0.6, 0.6, 0.6}}]
    addBoxes(ref scene, box, 0)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0, 0}
    camera.distance    = 4
    camera.yaw         = Angle.fromDegrees(27)
    camera.pitch       = Angle.fromDegrees(19)
    camera.sceneRadius = 3

    var images: [3] Pixel.Image
    for variant in 3
    {
        var renderer = antiAliasingRenderer(gpu, ref scene, variant == 1, variant == 2 ? 4 : 1)
        images[variant] = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, variant == 1 ? 16 : 1)
    }

    let center   = pixelOf(camera, {0, 0, 0}, 96, 64)
    let full     = cast(f32, images[0].pixelColor(center.x, center.y).r)
    let aliased  = partialPixels(images[0], images[2], full)
    let resolved = partialPixels(images[1], images[2], full)
    let msaa     = partialPixels(images[2], images[1], full)
    Console.printf("anti-aliasing: covered red %, partial pixels % aliased, % resolved (%), % with 4 samples (%)\n", full, aliased.count, resolved.count, resolved.difference, msaa.count, msaa.difference)
    Swag.require(full > 100, "the box glows")
    Swag.require(aliased.count <= 4, "a single-sampled frame has no partly covered pixel")
    Swag.require(resolved.count * 2 >= msaa.count, "the resolved edges are partly covered, as with four samples")
    Swag.require(resolved.difference < full * 0.25, "the coverage of the resolved edges is close to four samples'")
    Swag.require(Math.abs(cast(f32, images[1].pixelColor(center.x, center.y).r) - full) <= 2, "the inside keeps its color")

    // At rest exposure scales radiance uniformly, including pixels on the box's silhouette.
    // Use Clamp and two exposures below saturation to measure that property in linear light.
    // The black environment keeps the sky in the linear scene color with opaque coverage.
    var exposures: [2] Pixel.Image
    for variant in 2
    {
        var renderer = antiAliasingRenderer(gpu, ref scene, true)
        renderer.settings.toneMapper           = .Clamp
        renderer.settings.background           = .Environment
        renderer.settings.environmentIntensity = 0
        renderer.settings.exposure.scale       = variant == 0 ? 0.125 : 1
        exposures[variant] = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 32)
    }

    var lowEnergy, highEnergy: f32
    for row in exposures[0].height
    {
        for column in exposures[0].width
        {
            let x      = cast(s32, column)
            let y      = cast(s32, row)
            let linear = exposures[0].pixelColor(x, y).toLinear().x * 8
            if linear > 0.15 and linear < 0.75
            {
                lowEnergy  += linear
                highEnergy += exposures[1].pixelColor(x, y).toLinear().x
            }
        }
    }

    Console.printf("anti-aliasing edge radiance at two exposures: % and %\n", lowEnergy, highEnergy)
    Swag.require(lowEnergy > 1 and Math.abs(highEnergy - lowEnergy) < lowEnergy * 0.05,
                 "static antialiasing preserves silhouette radiance across exposures")
}

// A glowing cube that moves over a dark floor leaves no trail with temporal anti-aliasing: where
// it stood two frames ago the floor shows as without anti-aliasing, and the cube shows at once
// where it is.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {0.1, 0.1, 0.1}, emissiveStrength: 1})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, emissive: {1, 0.9, 0.8}, emissiveStrength: 2})
    let floor: [1] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}]
    let cube:  [1] ScreenTestBox = [{{-0.3, 0, -0.3}, {0.3, 0.6, 0.3}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 1)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.3, 0}
    camera.distance    = 4
    camera.pitch       = Angle.fromDegrees(30)
    camera.sceneRadius = 5

    // The cube rests at -1.2 for twelve frames, then moves 0.35 per frame to +0.2.
    var images: [2] Pixel.Image
    for variant in 2
    {
        var renderer = antiAliasingRenderer(gpu, ref scene, variant == 1)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let moving = world.instanceOf(1)
        let target = expect gpu.createTarget({width: 96, height: 64})
        defer gpu.destroyTarget(target)
        for frame in 16
        {
            let x = frame < 12 ? -1.2 : -1.2 + cast(f32, frame - 11) * 0.35
            world.setTransform(moving, Matrix4x4.createTranslation({x, 0, 0}))
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        images[variant] = expect Prism.readTarget(gpu, target)
    }

    let rested  = pixelOf(camera, {-1.2, 0.3, 0.3}, 96, 64)
    let passed  = pixelOf(camera, {-0.5, 0.3, 0.3}, 96, 64)
    let arrived = pixelOf(camera, {0.2, 0.3, 0.3}, 96, 64)
    let trail   = [meanRed(images[0], rested), meanRed(images[1], rested), meanRed(images[0], passed), meanRed(images[1], passed)]
    let cubes   = [meanRed(images[0], arrived), meanRed(images[1], arrived)]
    Console.printf("anti-aliasing: rest % then %, passed % then %, cube % then %\n", trail[0], trail[1], trail[2], trail[3], cubes[0], cubes[1])
    Swag.require(Math.abs(trail[1] - trail[0]) <= 6, "no trail where the cube rested")
    Swag.require(Math.abs(trail[3] - trail[2]) <= 6, "no trail where the cube passed")
    Swag.require(Math.abs(cubes[1] - cubes[0]) <= cubes[0] * 0.05, "the cube shows where it is")

    // Turn about a fixed eye as the cube uncovers the floor. The floor's
    // motion agrees with pure camera rotation even behind the moving cube.
    var renderer = antiAliasingRenderer(gpu, ref scene, true)
    renderer.settings.resolution.maxScale  = 0.5
    renderer.settings.resolution.upscaling = .Temporal
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 96, height: 64})
    defer gpu.destroyTarget(target)
    let moving = world.instanceOf(1)
    world.setTransform(moving, Matrix4x4.createTranslation({-1.2, 0, 0}))
    for _ in 12
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let eye = camera.position()
    camera.yaw    = Angle.fromDegrees(4)
    camera.target += eye - camera.position()
    world.setTransform(moving, Matrix4x4.createTranslation({1.2, 0, 0}))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let exposed = pixelOf(camera, {-1.2, 0.3, 0.3}, 96, 64)
    let turned  = expect Prism.readTarget(gpu, target)
    Swag.require(Math.abs(meanRed(turned, exposed) - trail[0]) <= 6, "a pure turn cannot carry the moving cube onto the floor")
}

// A single-sampled frame takes the depth of its G-buffer instead of a depth prepass: with the
// lighting passes off, it shows exactly the frame without screen-space passes, every visible
// fragment kept by the forward pass's test for equality.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.8, 0.5, 0.3, 1}, roughness: 0.4})
    scene.materials.add(Prism.Material{baseColor: {0.2, 0.6, 0.9, 1}, metallic: 1, roughness: 0.2})
    let floor: [2] ScreenTestBox = [{{-4, -0.2, -4}, {4, 0, 4}}, {{-1, 0, -1.2}, {1, 1, -1}}]
    let cube:  [1] ScreenTestBox = [{{-0.4, 0, -0.4}, {0.4, 0.8, 0.4}}]
    addBoxes(ref scene, floor, 0)
    addBoxes(ref scene, cube, 1)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.4, 0}
    camera.distance    = 4
    camera.yaw         = Angle.fromDegrees(31)
    camera.pitch       = Angle.fromDegrees(22)
    camera.sceneRadius = 5

    var images: [2] Pixel.Image
    for variant in 2
    {
        var renderer = antiAliasingRenderer(gpu, ref scene, false)
        renderer.settings.screenSpace.enabled = variant == 1
        images[variant] = renderFrames(gpu, ref renderer, ref world, camera, 96, 64, 1)
    }

    var different = 0
    for y in 64
    {
        for x in 96
        {
            let a = images[0].pixelColor(cast(s32, x), cast(s32, y))
            let b = images[1].pixelColor(cast(s32, x), cast(s32, y))
            if a.r != b.r or a.g != b.g or a.b != b.b
            {
                different += 1
            }
        }
    }

    Console.printf("depth copy: % pixels differ from the depth prepass\n", different)
    Swag.require(different == 0, "the copied depth keeps every fragment the prepass keeps")
}

// Returns the mean and the standard deviation of the red of the pixels of `image` from
// `low` to `high`, excluded.
func redMoments(image: Pixel.Image, low, high: struct {x: s32, y: s32})->struct {mean: f32, deviation: f32}
{
    var sum     = 0_f32
    var squares = 0_f32
    var count   = 0_f32
    for y in low.y until high.y
    {
        for x in low.x until high.x
        {
            let red = cast(f32, image.pixelColor(x, y).r)
            sum     += red
            squares += red * red
            count   += 1
        }
    }

    let mean = sum / count
    return {mean, Math.sqrt(Math.max(squares / count - mean * mean, 0))}
}

// Returns the mean linear red, from 0 to 1, of the five by five pixels around `at` of an sRGB
// image, which compares an aliased image with an anti-aliased one by the light they show.
func meanLinearRed(image: Pixel.Image, at: struct {x: s32, y: s32})->f32
{
    var total = 0_f32
    for dy in 5
    {
        for dx in 5
        {
            let c = cast(f32, image.pixelColor(at.x + cast(s32, dx) - 2, at.y + cast(s32, dy) - 2).r) / 255
            total += c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
        }
    }

    return total / 25
}

// A smoky transparent box that moves over fine white bars leaves no trail with temporal
// anti-aliasing: its pixels follow the bars behind it, whose wide neighborhood would keep its
// history, so the reactive mask of the transparent draws gives the current frame the weight where
// it is and where it was. The reference is the box resting where it arrives for all the frames:
// without the mask, where the moving box rested shows darker than there.
func checkTransparentMotion(gpu: Prism.IDevice, scale: f32, leaves: bool = false, opacity = 0.7_f32, upscaledTolerance = 0.03_f32)
{
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, opacity}, unlit: true, alphaMode: .Blend})
    var bars: Array!{ScreenTestBox}
    for i in 40
    {
        let x = -3 + cast(f32, i) * 0.15
        bars.add({{x, -2, -0.1}, {x + 0.075, 2, 0}})
    }

    let smoke: [1] ScreenTestBox = [{{-0.3, -0.3, 0.3}, {0.3, 0.3, 0.5}}]
    addBoxes(ref scene, bars.toSlice(), 0)
    addBoxes(ref scene, smoke, 1)

    var camera: Prism.OrbitCamera
    camera.distance    = 4
    camera.sceneRadius = 4

    // The box rests at -1.2 for twelve frames, then moves 0.35 per frame to +0.2, without the
    // reactive mask, then with it; the reference rests at +0.2. A departure and an upscale compare
    // with one frame without history, whose view of the thin bars depends on the point of the jitter
    // sequence it falls on: the last frame falls on each of them in turn, and their means compare.
    let single  = scale < 1 or leaves
    let endings = single ? TemporalState.JitterPhases : 1
    let rested  = pixelOf(camera, {-1.3, 0, 0.5}, 96, 64)
    let arrived = pixelOf(camera, {0.2, 0, 0.5}, 96, 64)
    var trail: [3] f32
    var box:   [3] f32
    for step in 3 * endings
    {
        let variant  = step % 3
        let last     = 15 + step / 3
        var renderer = antiAliasingRenderer(gpu, ref scene, true)
        renderer.settings.resolution.maxScale = scale
        renderer.settings.screenSpace.antiAliasing.transparencyResponse = variant == 1 ? 0 : 4
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let moving = world.instanceOf(1)
        let target = expect gpu.createTarget({width: 96, height: 64})
        defer gpu.destroyTarget(target)
        for frame in last + 1
        {
            var x = frame < 12 ? -1.2 : -1.2 + (cast(f32, frame) - 11) * 0.35

            // For a departure or an upscale, jump on the last frame to isolate the
            // previous mask. Compare to the same jitter phase without history:
            // a converged reference averages different samples of the thin bars.
            if single
            {
                x = frame == last ? 0.2 : -1.2
                if variant == 0 and frame == last
                {
                    renderer.temporal.finished = false
                }
            }

            if variant == 0
            {
                x = 0.2

                // The bars the moving box uncovers hold the frames since it left. The thin-feature
                // locks let still bars average the whole jitter sequence, so the reference starts
                // its history where the box starts to move.
                if frame == 12 and not single
                {
                    renderer.temporal.finished = false
                }
            }

            if leaves
            {
                x = variant == 0 or frame == last ? 100 : -1.2
            }

            world.setTransform(moving, Matrix4x4.createTranslation({x, 0, 0}))
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image = expect Prism.readTarget(gpu, target)
        trail[variant] += meanLinearRed(image, rested) / endings
        box[variant]   += meanLinearRed(image, arrived) / endings
    }

    Console.printf("transparent box at scale %: where it rested % against %, % with the mask; where it is % against %, % with the mask\n", scale, trail[1], trail[0], trail[2], box[1], box[0], box[2])
    Swag.require(trail[0] > 0.3, "the bars show where the box rested")
    Swag.require(trail[1] < trail[0] * 0.95, "without the mask, the box leaves a trail")

    // A trail darkens where the box rested. Where the box moves on, the mask still edges the
    // uncovered bars for a frame and keeps their locks off, so those bars may average a few
    // phases of the jitter fewer than the reference, which can only show them brighter. A box that
    // leaves at once uncovers all its bars in that frame.
    let below = trail[0] - trail[2]
    let apart = scale < 1 ? upscaledTolerance : leaves ? 0.1 : 0.08
    Swag.require(below <= trail[0] * 0.03 and Math.abs(below) <= trail[0] * apart, "with the mask, no trail where the box rested")
    if not leaves
    {
        Swag.require(Math.abs(box[2] - box[0]) <= box[0] * 0.1, "the box shows where it is")
    }
}

// Check native TAA and temporal upscaling against the same stationary reference.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if ScreenSpaceLighting.supports(gpu.features())
    {
        checkTransparentMotion(gpu, 1)
        checkTransparentMotion(gpu, 0.75)
        checkTransparentMotion(gpu, 1, true)
        checkTransparentMotion(gpu, 0.75, true)
    }
}

// A faint veil can disappear while changing the absolute reactive mask only a
// little. Its shadow must still release on both temporal reconstruction paths.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if ScreenSpaceLighting.supports(gpu.features())
    {
        checkTransparentMotion(gpu, 1, true, 0.18)
        // The small residual history can differ from a single jitter phase on the thin bars.
        checkTransparentMotion(gpu, 0.75, true, 0.18, 0.05)
    }
}

// A camera cut drops the history of the anti-aliasing at once. After twelve frames of a grey
// wall, either the camera jumps through it to a fine checker further away, which reprojects onto
// the wall in the previous frame, or, under a still camera, the scene changes to one without the
// wall. The first frame after either shows the checker as a frame without history does, drawn
// with the same jitter. The jump moves most pixels, whose depth test drops their history; the
// change of scene moves none, and only the cut, told from the depth history, drops it, where the
// clipping alone keeps the grey wherever the checker's neighborhood spans it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.4, 0.4, 0.4, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {0, 0, 0, 1}, unlit: true})
    let back:  [1] ScreenTestBox = [{{-8, -8, -10.3}, {8, 8, -10.2}}]
    var cells: Array!{ScreenTestBox}
    for j in 30
    {
        for i in 44 where (i + j) % 2 == 0
        {
            let x = -3.3 + cast(f32, i) * 0.15
            let y = -2.25 + cast(f32, j) * 0.15
            cells.add({{x, y, -10.2}, {x + 0.15, y + 0.15, -10.1}})
        }
    }

    addBoxes(ref scene, cells.toSlice(), 1)
    addBoxes(ref scene, back, 2)
    var checker: Prism.RenderWorld
    checker.extract(ref scene)

    // The wall stands before the camera of the jump, then before the still camera.
    let walls:  [2] [1] ScreenTestBox = [[{{-8, -8, -4.1}, {8, 8, -4}}], [{{-8, -8, -7.1}, {8, 8, -7}}]]
    var worlds: [2] Prism.RenderWorld
    for i in 2
    {
        addBoxes(ref scene, walls[i], 0)
        worlds[i].extract(ref scene)
        scene.roots.removeBack()
    }

    var before: Prism.OrbitCamera
    before.target      = {0, 0, -10}
    before.distance    = 10
    before.sceneRadius = 12
    var after = before
    after.distance = 4

    // The reference draws its twelve frames at another size, which leaves it no history.
    let names: [2] string = ["jump", "change of scene"]
    for test in 2
    {
        var images: [2] Pixel.Image
        for variant in 2
        {
            var renderer = antiAliasingRenderer(gpu, ref scene, true)
            let target   = expect gpu.createTarget({width: 96, height: 64})
            defer gpu.destroyTarget(target)
            let other = expect gpu.createTarget({width: 48, height: 32})
            defer gpu.destroyTarget(other)
            for _ in 12
            {
                expect renderer.render(ref worlds[test], test == 0 ? before : after, variant == 1 ? target : other, {0, 0, 0, 1})
            }

            if test == 0
            {
                expect renderer.render(ref worlds[0], after, target, {0, 0, 0, 1})
            }
            else
            {
                expect renderer.render(ref checker, after, target, {0, 0, 0, 1})
            }

            images[variant] = expect Prism.readTarget(gpu, target)
        }

        let reference = redMoments(images[0], {24, 16}, {72, 48})
        let cut       = redMoments(images[1], {24, 16}, {72, 48})
        Console.printf("camera cut, %: checker red % (deviation %) without history, % (deviation %) after the cut\n", names[test], reference.mean, reference.deviation, cut.mean, cut.deviation)
        Swag.require(reference.deviation > 60, "the checker shows")
        Swag.require(cut.deviation >= reference.deviation * 0.95, "the frame after the cut keeps nothing of the wall")
        Swag.require(Math.abs(cut.mean - reference.mean) <= 5, "the frame after the cut shows the checker")
    }
}

// Returns the standard deviation of the linear red of the pixels of `image` from `low` to `high`,
// excluded: the contrast a pattern keeps.
func linearContrast(image: Pixel.Image, low, high: struct {x: s32, y: s32})->f32
{
    var sum     = 0_f32
    var squares = 0_f32
    var count   = 0_f32
    for y in low.y until high.y
    {
        for x in low.x until high.x
        {
            let c   = cast(f32, image.pixelColor(x, y).r) / 255
            let red = c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
            sum     += red
            squares += red * red
            count   += 1
        }
    }

    let mean = sum / count
    return Math.sqrt(Math.max(squares / count - mean * mean, 0))
}

// Compare the contrast of bars six pixels apart at rest, moving slowly, and
// crossing a pixel and a half per frame. The half-pixel phase is where
// successive reconstructions of the history lose the most contrast.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, unlit: true})
    var bars: Array!{ScreenTestBox}
    for i in 24
    {
        let x = -3.6 + cast(f32, i) * 0.3
        bars.add({{x, -2, -0.1}, {x + 0.15, 2, 0}})
    }

    addBoxes(ref scene, bars.toSlice(), 0)
    var camera: Prism.OrbitCamera
    camera.distance    = 4
    camera.sceneRadius = 4

    // One sample, four samples, anti-aliasing still, then moving: 64 pixels span 3.31 meters at
    // the bars' distance.
    const Frames = 24
    const Cycle  = 8
    var contrast: [5] f32
    for variant in 5
    {
        var renderer = antiAliasingRenderer(gpu, ref scene, variant >= 2, variant == 1 ? 4 : 1)
        var world: Prism.RenderWorld
        world.extract(ref scene)
        let moving = world.instanceOf(0)
        let target = expect gpu.createTarget({width: 96, height: 64})
        defer gpu.destroyTarget(target)
        for frame in Frames
        {
            var x = variant == 3 ? cast(f32, frame) * (3.31 / 64 / 3) : 0
            if variant == 4
            {
                x = (cast(f32, frame) - 12) * (3.31 / 64 * 1.5)
            }

            world.setTransform(moving, Matrix4x4.createTranslation({x, 0, 0}))
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

            // At 1.5 pixels per frame the last sample alone selects one
            // particular half-pixel phase. Check every phase and the mean.
            if variant == 4 and frame >= Frames - Cycle
            {
                let sample = expect Prism.readTarget(gpu, target)
                let value  = linearContrast(sample, {16, 16}, {80, 48})
                Swag.require(value >= contrast[2] * 0.75, "no jitter phase loses a quarter of the contrast")
                contrast[variant] += value / Cycle
            }
        }

        if variant != 4
        {
            let image = expect Prism.readTarget(gpu, target)
            contrast[variant] = linearContrast(image, {16, 16}, {80, 48})
        }
    }

    Console.printf("anti-aliasing bar contrast % with one sample, % with four, % resolved still, % moving slowly, % moving quickly\n", contrast[0], contrast[1], contrast[2], contrast[3], contrast[4])

    // Four samples hold no history: a sharper still resolve does not raise what motion must keep.
    let steady = Math.min(contrast[1], contrast[2])
    Swag.require(contrast[3] >= steady * 0.8, "the moving bars keep most of their contrast")
    Swag.require(contrast[4] >= steady * 0.8, "fast motion preserves bar contrast over a jitter cycle")
    if device.supportedSamples(4) == 4
    {
        Swag.require(contrast[2] >= contrast[1] * 0.97, "the stationary resolve keeps the contrast of multisampling")
    }
}

// Compare a display's first changed frame against the same display held at that palette.
private func checkTransparentDisplay!{Bars: u32}(gpu: Prism.IDevice, scale: f32, verifySwitch: bool = true)
{
    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {0.023, 0.037, 0.054, 1}, unlit: true})
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 0.74}, unlit: true, alphaMode: .Blend})
    scene.samplers.add(Prism.Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    addSquare(ref scene, 1.1, 0, 0)
    addSquare(ref scene, 1, 0.04, 1)
    for pattern in 2_u32
    {
        var texels: [4 * Bars] u8
        for stripe in Bars
        {
            let at   = 4 * stripe
            let warm = (stripe + pattern) & 1 == 0
            texels[at]     = warm ? 254 : 60
            texels[at + 1] = warm ? 151 : 226
            texels[at + 2] = warm ? 89 : 254
            texels[at + 3] = 255
        }

        scene.images.add(Pixel.Image.create(Bars, 1, .RGBA8, texels))
        scene.textures.add(Prism.Texture{image: pattern, sampler: 0})
        var material = Prism.Material{unlit: true}
        material.setTexture(.BaseColor, {texture: pattern})
        let id = cast(u32, scene.materials.count)
        scene.materials.add(material)
        addSquare(ref scene, 1, 0, id, translation: {50 * cast(f32, pattern + 1), 0, 0})
    }

    var renderer = antiAliasingRenderer(gpu, ref scene, true)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let oldFeed = expect gpu.createTarget({width: 216, height: 216, sampled: true})
    let newFeed = expect gpu.createTarget({width: 216, height: 216, sampled: true})
    let live    = expect gpu.createTarget({width: 192, height: 108})
    let control = expect gpu.createTarget({width: 192, height: 108})
    defer
    {
        gpu.destroyTarget(control)
        gpu.destroyTarget(live)
        gpu.destroyTarget(newFeed)
        gpu.destroyTarget(oldFeed)
    }

    let camera     = Prism.OrbitCamera{distance: 4, halfHeight: 1, sceneRadius: 2, nearClip: 0.04}
    var feedCamera = camera
    feedCamera.target.x = 50
    var feedSettings = renderer.settings
    feedSettings.screenSpace.enabled = false
    var feed = Prism.RenderView{view: renderer.createView(), camera: feedCamera, target: oldFeed, settings: feedSettings}
    expect renderer.renderViews(ref world, [feed])
    feed.camera.target.x = 100
    feed.target = newFeed
    expect renderer.renderViews(ref world, [feed])

    var liveBinding:    [1] Prism.ViewTexture = [{material: 1, target: oldFeed}]
    let controlBinding: [1] Prism.ViewTexture = [{material: 1, target: newFeed}]
    var settings = renderer.settings
    settings.resolution.maxScale = scale
    let requests: [2] Prism.RenderView = [
        {view: renderer.createView(), camera, target: live,    settings: settings, textures: liveBinding},
        {view: renderer.createView(), camera, target: control, settings: settings, textures: controlBinding}]
    for _ in 24
    {
        expect renderer.renderViews(ref world, requests)
    }

    let stale  = expect Prism.readTarget(gpu, live)
    let steady = expect Prism.readTarget(gpu, control)
    liveBinding[0].target = newFeed
    expect renderer.renderViews(ref world, requests)
    let changed   = expect Prism.readTarget(gpu, live)
    let reference = expect Prism.readTarget(gpu, control)
    var switchedError, steadyError, staleError: u32
    for y in 35_s32 until 72
    {
        for x in 55_s32 until 136
        {
            let a = changed.pixelColor(x, y)
            let b = reference.pixelColor(x, y)
            let c = steady.pixelColor(x, y)
            let d = stale.pixelColor(x, y)
            switchedError += cast(u32, Math.abs(cast(s32, a.r) - b.r) + Math.abs(cast(s32, a.b) - b.b))
            steadyError   += cast(u32, Math.abs(cast(s32, c.r) - b.r) + Math.abs(cast(s32, c.b) - b.b))
            staleError    += cast(u32, Math.abs(cast(s32, d.r) - b.r) + Math.abs(cast(s32, d.b) - b.b))
        }
    }

    const Samples = 2 * 37 * 81
    let meanError = cast(f32, switchedError) / Samples
    let meanStale = cast(f32, staleError) / Samples
    let limit     = scale < 1 ? meanStale * 0.78 : 50.0_f32
    if verifySwitch
    {
        Swag.require(meanStale > 50 and meanError < limit,
                     Format.toString("display at scale % retains stale color: mean red and blue error % of % display codes", scale, meanError, meanStale))
    }

    let steadyMean = cast(f32, steadyError) / Samples
    Swag.require(steadyMean < 5, Format.toString("steady display at scale %, % bars: mean jitter error % display codes", scale, Bars, steadyMean))
}

// A transparent screen swaps the colors of narrow bars at fixed opacity.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    checkTransparentDisplay!{54}(gpu, 1)
    checkTransparentDisplay!{41}(gpu, 0.75)
    checkTransparentDisplay!{54}(gpu, 0.75, verifySwitch: false)
    Swag.require(device.stats().stateMismatches == 0)
}
