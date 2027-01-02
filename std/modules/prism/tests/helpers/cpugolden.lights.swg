#global internal

using Core, Core.Math

// Helpers of the lighting goldens: a small lit scene, its camera, cheap settings, and a render
// that proves the image is the same on a second frame.

// Side in pixels of the lighting goldens.
const LightingSize = 64_u32

// Returns the settings of the lighting goldens: the cheapest ones, with light only from the scene's
// own lights (no environment, no sky, no headlight) and small shadow maps.
func lightingSettings()->Prism.RenderSettings
{
    var result = cpuRenderSettings()
    result.exposure             = {1}
    result.environmentIntensity = 0
    result.shadows.enabled      = true
    result.shadows.atlasSize    = 1024
    result.shadows.cascadeCount = 2
    result.shadows.cascadeSize  = 512
    result.shadows.localMaxSize = 256
    result.shadows.localMinSize = 64
    result.shadows.softShadows  = false
    return result
}

// Returns a grey 6 meter ground with a white sphere of radius 0.6 resting on it, lit by `lights`
// placed by `places`.
func lightingScene(lights: [..] const Prism.Light, places: [..] const Matrix4x4)->Prism.Scene
{
    var result: #returntype
    var ground = primitiveOf(0)
    addQuad(ref ground, {-3, 0, 3}, {6, 0, 0}, {0, 0, -6})
    var sphere = primitiveOf(1)
    addSphere(ref sphere, 0.6, 16)
    for index in sphere.positions.count
    {
        sphere.positions[index].y += 0.6
    }

    var mesh: Prism.Mesh
    mesh.primitives.add(#move ground)
    mesh.primitives.add(#move sphere)
    result.meshes.add(#move mesh)
    result.materials.add(lambertian({0.6, 0.6, 0.6}))
    result.materials.add(lambertian({0.9, 0.9, 0.9}))
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    for light, index in lights
    {
        result.lights.add(light)
        var node = Prism.Node{light: cast(u32, index), hasMatrix: true}
        node.matrix = places[index]
        result.nodes.add(#move node)
        result.roots.add(cast(u32, result.nodes.count - 1))
    }

    return result
}

// Returns the matrix that places a light at `position` looking at `target`.
func lightAt(position, target: Vector3)->Matrix4x4
{
    return Matrix4x4.createLookAt(position, target, {0, 1, 0}).inverted()
}

// Returns the camera of the lighting scene, seen from the front and above.
func lightingCamera()->Prism.OrbitCamera
{
    var result: #returntype
    result.target      = {0, 0.4, 0}
    result.distance    = 4.5
    result.yaw         = Angle.fromDegrees(20)
    result.pitch       = Angle.fromDegrees(30)
    result.sceneRadius = 6
    return result
}

// Renders `scene` with `settings` on `renderer` into a `size` pixel square, `frames` times, and
// returns the last frame. The frame before must be the same bytes when `frames` is more than one.
func renderImage(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene, camera: Prism.OrbitCamera, settings: Prism.RenderSettings, size: u32 = LightingSize, frames: u32 = 2, check: bool = true)->Pixel.Image fail
{
    renderer.settings = settings
    try renderer.upload(scene)
    settleUploadedImages(renderer)
    var world: Prism.RenderWorld
    world.extract(scene)

    let target = try gpu.createTarget({width: size, height: size})
    defer gpu.destroyTarget(target)
    var previous: Pixel.Image
    var result:   #returntype
    for _ in frames
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        previous = #move result
        result   = try Prism.readTarget(gpu, target)
    }

    if frames > 1 and check
    {
        Swag.require(Memory.compare(previous.pixels.storage(), result.pixels.storage(), result.pixels.count) == 0, "the image changes between two frames")
    }

    return result
}

// Returns whether the images `a` and `b` have different bytes.
func differ(a, b: *const Pixel.Image)->bool
{
    return Memory.compare(a.pixels.storage(), b.pixels.storage(), a.pixels.count) != 0
}

// Returns the mean of the red channel of `image`, 0 to 255.
func meanRed(image: *const Pixel.Image)->f32
{
    var sum = 0_u64
    for y in image.height
    {
        for x in image.width
        {
            sum += image.pixelColor(x, y).r
        }
    }

    return cast(f32, sum) / cast(f32, image.width * image.height)
}

// Creates the renderer of the lighting goldens.
func createLightingRenderer(gpu: Prism.IDevice)->Prism.Renderer fail
{
    return try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
}

// Renders the first frame of `scene` on a renderer of its own, twice, and requires the same bytes:
// for the effects that blend with the frame before, which would change a second frame.
func renderFirstFrame(gpu: Prism.IDevice, scene: *const Prism.Scene, camera: Prism.OrbitCamera, settings: Prism.RenderSettings, size: u32 = LightingSize)->Pixel.Image fail
{
    var first  = try createLightingRenderer(gpu)
    var second = try createLightingRenderer(gpu)
    let image  = try renderImage(gpu, ref first, scene, camera, settings, size, 1)
    let again  = try renderImage(gpu, ref second, scene, camera, settings, size, 1)
    Swag.require(not differ(ref image, ref again), "the first frame is not the same twice")
    return image
}
