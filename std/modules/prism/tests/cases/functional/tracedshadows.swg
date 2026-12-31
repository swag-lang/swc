#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns how many live passes of the last frame of `renderer` are named `name`.
func sunPasses(renderer: *const Renderer, name: string)->u32
{
    var result = 0_u32
    for pass in renderer.graph.passes where pass.live and pass.name == name
    {
        result += 1
    }

    return result
}

// Returns the first shadow view of the directional light at position `slot` of the light grid of
// `renderer`, `Swag.U32.Max` without one.
func sunShadowView(renderer: *const Renderer, slot: u32)->u32
{
    return renderer.lightGrid.gpuLights[renderer.lightGrid.directional[slot]].shadow
}

// Renders one frame on the recording device, into a 32 by 24 target, of a floor under a sun of
// intensity 3 and, with `dimSun`, a second one of intensity 1; with `pane`, a blended pane stands
// over the floor. The frame traces the scene for its reflections.
func renderSunlitFloor(device: *RecordingDevice, renderer: *Renderer, pane: bool, dimSun: bool)
{
    let gpu:   IDevice = device
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.5})
    addBoxNode(ref scene, {-4, -0.2, -4}, {4, 0, 4})
    if pane
    {
        scene.materials.add(Material{baseColor: {0.4, 0.6, 0.9, 0.5}, alphaMode: .Blend})
        addBoxNode(ref scene, {-1, 0.5, -1}, {1, 0.52, 1})
        scene.meshes[scene.meshes.count - 1].primitives[0].material = 1
    }

    var world: RenderWorld
    world.extract(ref scene)
    let sun = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0.5}, {0, 1, 0}).inverted()
    discard world.addLight(Light{kind: .Directional, intensity: 3}, sun)
    if dimSun
    {
        let other = Matrix4x4.createLookAt({0, 0, 0}, {-1, -1, 0.5}, {0, 1, 0}).inverted()
        discard world.addLight(Light{kind: .Directional, intensity: 1}, other)
    }

    expect renderer.upload(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 32, height: 24})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
}

// Returns a renderer of `gpu` whose frames trace the sun's shadow in frames that trace the scene
// for their reflections, without contact shadows.
func tracedSunRenderer(gpu: IDevice)->Renderer
{
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    renderer.settings.contactShadows.enabled    = false
    renderer.settings.shadows.traced.enabled    = true
    return renderer
}

// When the traced shadow covers every reader of the sun's shadow, the frame draws no cascade for
// it: the opaque surfaces take the traced shadow, and nothing else samples the light. A dimmer
// sun keeps its cascades. The recording device checks the state of every resource each pass
// reads or writes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = tracedSunRenderer(gpu)
    renderSunlitFloor(ref device, ref renderer, false, false)
    Swag.require(sunPasses(ref renderer, "traced shadow") == 1)
    Swag.require(sunPasses(ref renderer, "shadow") == 0, "the traced sun draws no cascade")
    Swag.require(renderer.shadows.viewCount == 0)
    Swag.require(sunShadowView(ref renderer, 0) == Swag.U32.Max)

    var both = tracedSunRenderer(gpu)
    renderSunlitFloor(ref device, ref both, false, true)
    Swag.require(sunPasses(ref both, "traced shadow") == 1)
    Swag.require(sunShadowView(ref both, 0) == Swag.U32.Max)
    Swag.require(sunShadowView(ref both, 1) == 0, "the dimmer sun keeps its cascades")
    Swag.require(both.shadows.viewCount != 0 and sunPasses(ref both, "shadow") != 0)
}

// A reader the traced shadow cannot serve brings the sun's cascades back: a transparent surface
// and the volumetric fog sample the shadow away from the visible surfaces; the fog's coarse cells
// take a single cascade. Without the traced shadow, the sun keeps its cascades.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device

    var glass = tracedSunRenderer(gpu)
    renderSunlitFloor(ref device, ref glass, true, false)
    Swag.require(sunPasses(ref glass, "traced shadow") == 1)
    Swag.require(sunPasses(ref glass, "shadow") != 0, "a transparent surface reads the sun's cascades")
    Swag.require(sunShadowView(ref glass, 0) == 0)

    var fog = tracedSunRenderer(gpu)
    fog.settings.volumetricFog.enabled = true
    fog.settings.volumetricFog.density = 0.025
    renderSunlitFloor(ref device, ref fog, false, false)
    Swag.require(sunPasses(ref fog, "traced shadow") == 1)
    Swag.require(sunPasses(ref fog, "shadow") != 0, "the fog reads the sun's cascades")
    Swag.require(sunShadowView(ref fog, 0) == 0)
    Swag.require(fog.shadows.viewCount == 1 and sunPasses(ref fog, "shadow") == 1, "the fog alone reads a single cascade")

    var mapped = tracedSunRenderer(gpu)
    mapped.settings.shadows.traced.enabled = false
    renderSunlitFloor(ref device, ref mapped, false, false)
    Swag.require(sunPasses(ref mapped, "traced shadow") == 0)
    Swag.require(sunPasses(ref mapped, "shadow") != 0)
    Swag.require(sunShadowView(ref mapped, 0) == 0)
}
