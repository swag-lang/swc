#global internal

using Core.Math, Core, Gpu.Vulkan

// A change of the fixture's materials that switches a feature off, so that a test can prove the
// golden depends on that feature.
enum FixtureEdit
{
    None
    Opaque           // Every material ignores its alpha.
    NoAbsorption     // No volume absorbs light.
}

// Creates the renderer a golden file shares between its scenes, so that the studio environment is
// baked once.
func createGoldenRenderer(gpu: Prism.IDevice)->Prism.Renderer fail
{
    return try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
}

// Renders the glb fixture `fixture` with `settings` from the orbit camera that fits it, twice,
// requires the two frames to hold the same bytes, and returns the second. The camera looks from
// `yawDegrees` and `pitchDegrees`.
func renderFixture(gpu: Prism.IDevice, renderer: *Prism.Renderer, target: Prism.TargetHandle, fixture: string, settings: Prism.RenderSettings, yawDegrees: f32 = 0, pitchDegrees: f32 = 0, edit = FixtureEdit.None)->Pixel.Image fail
{
    var scene = try Prism.Scene.load(testFixturePath(fixture))
    for ref material in scene.materials
    {
        switch edit
        {
        case .None:         break
        case .Opaque:       material.alphaMode = .Opaque
        case .NoAbsorption: material.volume.attenuationDistance = Swag.F32.Inf
        }
    }

    renderer.settings = settings
    try renderer.upload(ref scene)
    settleUploadedImages(renderer)

    var world: Prism.RenderWorld
    world.extract(ref scene)
    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(yawDegrees)
    camera.pitch = Angle.fromDegrees(pitchDegrees)
    discard camera.fitScene(ref scene)

    try renderer.render(ref world, camera, target, Vector4{0, 0, 0, 1})
    let first = try Prism.readTarget(gpu, target)
    try renderer.render(ref world, camera, target, Vector4{0, 0, 0, 1})
    let second = try Prism.readTarget(gpu, target)
    Swag.require(sameBytes(first, second), "a frame rendered twice must be identical")
    return second
}

// Whether two images hold the same bytes.
func sameBytes(a, b: Pixel.Image)->bool
{
    return a.pixels.count == b.pixels.count and Memory.compare(a.pixels.storage(), b.pixels.storage(), a.pixels.count) == 0
}

// Checks `image` against the golden `name`. Goldens are recorded and compared in Release only: in
// the other configurations the bytes are compared with the stored PNG, as the CPU device gives the
// same image in every configuration.
func assertGolden(image: *Pixel.Image, name: string, loc = #callerlocation)
{
    #static if #cfg == "release"
    {
        Pixel.Testing.assertImageGolden(image, name, loc: loc)
    }
    else
    {
        let path     = Path.combine(Path.combine(testSourceRoot(loc), "goldens"), Format.toString("%.png", name))
        let expected = catch Pixel.Image.load(path.toString())
        {
            Swag.check(false, "the golden cannot be read", loc)
            return
        }

        Swag.require(sameBytes(deref image, expected), name, loc)
    }
}
