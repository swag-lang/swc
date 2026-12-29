#global private

using Core, Core.Math

func transmissionAt(image: *const Pixel.Image, x: s32, yStart = 28, yEnd = 35, blue = false)->f32
{
    var total: f32
    for y in yStart to yEnd
    {
        for column in x - 3 to x + 3
        {
            let pixel = image.pixelColor(column, y)
            let code  = cast(f32, blue ? pixel.b : pixel.r) / 255
            total += Pixel.srgbToLinear([code, code, code]).x
        }
    }

    return total / cast(f32, 7 * (yEnd - yStart + 1))
}

func localMedium(x, depthRadius: f32)->Matrix4x4
{
    return Matrix4x4.createScale({0.52, 0.6, depthRadius}).multiplied(Matrix4x4.createTranslation({x, 0, -4}))
}

// A local edit refreshes old and new footprints while a disjoint, noisy region
// keeps tracking its stationary temporal control.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    var scene = texturedSquares(1, {})
    scene.materials[0]       = {unlit: true}
    scene.nodes[0].hasMatrix = true
    scene.nodes[0].matrix    = Matrix4x4.createScale({5, 3, 1}).multiplied(Matrix4x4.createTranslation({0, 0, -9}))
    expect renderer.upload(ref scene)

    let activeTarget  = expect gpu.createTarget({width: 128, height: 64})
    let freshTarget   = expect gpu.createTarget({width: 128, height: 64})
    let controlTarget = expect gpu.createTarget({width: 128, height: 64})
    defer gpu.destroyTarget(activeTarget)
    defer gpu.destroyTarget(freshTarget)
    defer gpu.destroyTarget(controlTarget)

    let lens     = Camera{kind: .Orthographic, xMagnify: 4, yMagnify: 2, nearPlane: 0.1, farPlane: 20}
    let camera   = RenderCamera{view: Matrix4x4.createIdentity(), projection: lens.projectionMatrix(2)}
    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows.enabled  = false
    settings.toneMapper       = .Clamp
    settings.volumetricFog    = {enabled: true, density: 0.025, heightFalloff: 0, albedo: 0,
                                 noiseStrength: 0.3, wind: {0.6, 0.3, 0.2}, ambient: 0, maxDistance: 10,
                                 horizon: 0, slices: 128, tileSize: 4, temporalBlend: 0.04}
    var freshSettings = settings
    freshSettings.volumetricFog.temporalBlend = 1

    for rate in [30.0_f32, 60, 120]
    {
        let active  = renderer.createView()
        let fresh   = renderer.createView()
        let control = renderer.createView()
        defer renderer.destroyView(active)
        defer renderer.destroyView(fresh)
        defer renderer.destroyView(control)
        for view in [active, fresh, control]
        {
            (unwrap renderer.stateOf(view)).setFixedFrame(1 / rate)
        }

        var world, stationary: RenderWorld
        world.extract(ref scene)
        stationary.extract(ref scene)
        let medium = FogVolume{density: 0.9, edge: 0.8}
        let left   = localMedium(-2.8, 1.3)
        let right  = localMedium(2.8, 1.3)
        let volume = world.addFogVolume(medium, left)
        discard stationary.addFogVolume(medium, left)

        // Keep one overlapping draw and two distant volumes alive through all the edits.
        for x in [2.8_f32, -0.5, 0.5]
        {
            let fixed = localMedium(x, 0.6)
            discard world.addFogVolume({density: 0.2}, fixed)
            discard stationary.addFogVolume({density: 0.2}, fixed)
        }

        let requests: [2] RenderView = [{view: active, explicitCamera: ref camera, settings: settings, target: activeTarget},
                                        {view: fresh, explicitCamera: ref camera, settings: freshSettings, target: freshTarget}]
        let reference: [1] RenderView = [{view: control, explicitCamera: ref camera, settings: settings, target: controlTarget}]
        for _ in 5
        {
            expect renderer.renderViews(ref world, requests)
            expect renderer.renderViews(ref stationary, reference)
        }

        let initial         = expect Prism.readTarget(gpu, activeTarget)
        var prior           = [transmissionAt(ref initial, 19), transmissionAt(ref initial, 108)]
        var observedHistory = false
        for edit in 3
        {
            switch edit
            {
            case 0:  world.setFogVolumeTransform(volume, right)
            case 1:  world.setFogVolumeTransform(volume, localMedium(2.8, 0.55))
            default: world.removeFogVolume(volume)
            }

            var best = 1.0_f32
            for frame in 2
            {
                expect renderer.renderViews(ref world, requests)
                expect renderer.renderViews(ref stationary, reference)
                let actual     = expect Prism.readTarget(gpu, activeTarget)
                let expected   = expect Prism.readTarget(gpu, freshTarget)
                let unchanged  = expect Prism.readTarget(gpu, controlTarget)
                let leftFresh  = transmissionAt(ref expected, 19)
                let rightFresh = transmissionAt(ref expected, 108)
                let error      = Math.max(Math.abs(transmissionAt(ref actual, 19) - leftFresh),
                                          Math.abs(transmissionAt(ref actual, 108) - rightFresh))
                best = Math.min(best, error)
                if frame == 0
                {
                    Swag.require(Math.abs(prior[1] - rightFresh) > 0.045, "the edited volume must change the right footprint")
                    if edit == 0
                    {
                        Swag.require(Math.abs(prior[0] - leftFresh) > 0.045, "moving the volume must clear the old footprint")
                    }
                }

                prior = [leftFresh, rightFresh]
                let stationarySample = transmissionAt(ref unchanged, 57)
                observedHistory = observedHistory or stationarySample != transmissionAt(ref expected, 57)
                Swag.check(transmissionAt(ref actual, 57) == stationarySample,
                           "editing a distant volume changed the stationary temporal control")
            }

            Swag.check(best < 0.01, "the old fog extinction survived a local volume edit")
        }

        Swag.check(observedHistory, "the stationary control must exercise temporal filtering")
    }

    Swag.check(device.stats().stateMismatches == 0)
}

// An extinguished light loses its scattering on the same timescale at different frame rates.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    var scene = texturedSquares(1, {})
    scene.materials[0]       = {unlit: true, baseColor: {0.02, 0.02, 0.02, 1}}
    scene.nodes[0].hasMatrix = true
    scene.nodes[0].matrix    = Matrix4x4.createScale({5, 3, 1}).multiplied(Matrix4x4.createTranslation({0, 0, -9}))
    expect renderer.upload(ref scene)

    let activeTarget = expect gpu.createTarget({width: 128, height: 64})
    let freshTarget   = expect gpu.createTarget({width: 128, height: 64})
    let controlTarget = expect gpu.createTarget({width: 128, height: 64})
    defer gpu.destroyTarget(activeTarget)
    defer gpu.destroyTarget(freshTarget)
    defer gpu.destroyTarget(controlTarget)

    let lens     = Camera{kind: .Orthographic, xMagnify: 4, yMagnify: 2, nearPlane: 0.1, farPlane: 20}
    let camera   = RenderCamera{view: Matrix4x4.createIdentity(), projection: lens.projectionMatrix(2)}
    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows.enabled  = false
    settings.toneMapper       = .Clamp
    settings.volumetricFog    = {enabled: true, density: 0.15, heightFalloff: 0, ambient: 0,
                                 maxDistance: 10, horizon: 0, slices: 32, tileSize: 4, noiseStrength: 0}
    var freshSettings = settings
    freshSettings.volumetricFog.temporalBlend = 1
    let light = Light{kind: .Point, intensity: 4, range: 1.8}
    var dark = light
    dark.intensity = 0

    for rate in [30.0_f32, 60, 120]
    {
        let active = renderer.createView()
        let fresh   = renderer.createView()
        let control = renderer.createView()
        defer renderer.destroyView(active)
        defer renderer.destroyView(fresh)
        defer renderer.destroyView(control)
        let timing = RenderViewTiming{displaySeconds: 1 / rate, simulationSeconds: 1 / rate}
        var world, stationary: RenderWorld
        world.extract(ref scene)
        stationary.extract(ref scene)
        let leftPlace  = Matrix4x4.createTranslation({-2.8, 0.45, -4})
        let rightPlace = Matrix4x4.createTranslation({2.8, 1.1, -4})
        let rightLight = Light{kind: .Point, intensity: 10, range: 2.4}
        let left = world.addLight(light, leftPlace)
        discard world.addLight(rightLight, rightPlace)
        discard stationary.addLight(light, leftPlace)
        discard stationary.addLight(rightLight, rightPlace)

        let requests: [2] RenderView = [{view: active, explicitCamera: ref camera, settings: settings, target: activeTarget, timing: ref timing},
                                        {view: fresh, explicitCamera: ref camera, settings: freshSettings, target: freshTarget, timing: ref timing}]
        let reference: [1] RenderView = [{view: control, explicitCamera: ref camera, settings: settings,
                                          target: controlTarget, timing: ref timing}]
        for _ in cast(u32, rate / 3)
        {
            expect renderer.renderViews(ref world, requests)
            expect renderer.renderViews(ref stationary, reference)
        }

        let before = expect Prism.readTarget(gpu, activeTarget)
        world.setLight(left, dark)
        for _ in cast(u32, rate / 15)
        {
            expect renderer.renderViews(ref world, requests)
            expect renderer.renderViews(ref stationary, reference)
        }

        let actual   = expect Prism.readTarget(gpu, activeTarget)
        let expected = expect Prism.readTarget(gpu, freshTarget)
        let unlit    = transmissionAt(ref expected, 19)
        let drop     = transmissionAt(ref before, 19) - unlit
        let residual = transmissionAt(ref actual, 19) - unlit
        let unchanged = expect Prism.readTarget(gpu, controlTarget)
        let fixedError = Math.abs(transmissionAt(ref actual, 108) - transmissionAt(ref unchanged, 108))
        Console.println(Format.toString("Light pulse at % Hz, lit %, off %, residual %, fixed-light error %",
                                        rate, unlit + drop, unlit, residual, fixedError))
        Swag.require(drop > 0.02 and unlit + drop < 0.85, "the fog footprint must show the pulse without clipping")
        Swag.check(residual < drop * 0.22, "the extinguished lamp still lights the fog after 67 ms")
        Swag.check(fixedError < 0.01,
                   "extinguishing one lamp disturbs a disjoint lamp")
    }
}

func shadowPanel(x: f32)->Matrix4x4
{
    return Matrix4x4.createScale({0.52, 0.53, 1}).multiplied(Matrix4x4.createTranslation({x, 1.31, -1.35}))
}

// A moving panel dims and restores one beam without disturbing another light.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features()) or not gpu.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    var scene = texturedSquares(2, {})
    scene.materials[0]       = {unlit: true, baseColor: {0.037, 0.052, 0.073, 1}}
    scene.materials[1]       = {unlit: true, doubleSided: true, baseColor: {0.013, 0.019, 0.025, 1}}
    scene.nodes[0].hasMatrix = true
    scene.nodes[0].matrix    = Matrix4x4.createScale({6.5, 3.2, 1}).multiplied(Matrix4x4.createTranslation({0, 0.1, -6.5}))
    scene.roots.clear()
    scene.roots.add(0)
    expect renderer.upload(ref scene)

    let activeTarget  = expect gpu.createTarget({width: 320, height: 180})
    let freshTarget   = expect gpu.createTarget({width: 320, height: 180})
    let controlTarget = expect gpu.createTarget({width: 320, height: 180})
    defer gpu.destroyTarget(activeTarget)
    defer gpu.destroyTarget(freshTarget)
    defer gpu.destroyTarget(controlTarget)

    let camera = RenderCamera{view: Matrix4x4.createLookAt({0, 0.55, 4.5}, {0, 0.1, -4}, Vector3.UnitY),
                              projection: Camera{verticalFov: Angle.fromDegrees(52), nearPlane: 0.12, farPlane: 24}.projectionMatrix(16.0_f32 / 9)}
    var settings = renderer.settings
    settings.solarSky.enabled = false
    settings.shadows          = {enabled: true, atlasSize: 1024, cascadeCount: 0, localViews: 4, localMinSize: 256, localMaxSize: 256}
    settings.toneMapper       = .Clamp
    settings.volumetricFog    = {enabled: true, density: 0.16, heightFalloff: 0, ambient: 0, maxDistance: 14,
                                 horizon: 0, slices: 64, tileSize: 4, temporalBlend: 0.05, noiseStrength: 0.22}
    var freshSettings = settings
    freshSettings.volumetricFog.temporalBlend = 1

    let amber = Light{kind: .Spot, color: {1, 0.64, 0.31}, intensity: 270, range: 11,
                      innerConeAngle: Angle.fromDegrees(5), outerConeAngle: Angle.fromDegrees(10)}
    let blue = Light{kind: .Spot, color: {0.25, 0.62, 1}, intensity: 110, range: 8,
                     innerConeAngle: Angle.fromDegrees(6), outerConeAngle: Angle.fromDegrees(14)}
    let amberPlace = Matrix4x4.createLookAt({0, 2.25, 0.7}, {1.8, -0.5, -5.3}, Vector3.UnitY).inverted()
    let bluePlace  = Matrix4x4.createLookAt({-3.85, 2.0, -0.3}, {-3.75, -1.3, -5.3}, Vector3.UnitY).inverted()
    var world, stationary: RenderWorld
    world.extract(ref scene)
    stationary.extract(ref scene)
    let panel = world.add(1, shadowPanel(2.45))
    discard stationary.add(1, shadowPanel(2.45))
    discard world.addLight(amber, amberPlace)
    discard world.addLight(blue, bluePlace)
    discard stationary.addLight(amber, amberPlace)
    discard stationary.addLight(blue, bluePlace)

    let active  = renderer.createView()
    let fresh   = renderer.createView()
    let control = renderer.createView()
    defer renderer.destroyView(active)
    defer renderer.destroyView(fresh)
    defer renderer.destroyView(control)
    let timing = RenderViewTiming{displaySeconds: 1.0_f32 / 60, simulationSeconds: 1.0_f32 / 60}
    let requests: [2] RenderView = [{view: active, explicitCamera: ref camera, settings: settings, target: activeTarget, timing: ref timing},
                                    {view: fresh, explicitCamera: ref camera, settings: freshSettings, target: freshTarget, timing: ref timing}]
    let reference: [1] RenderView = [{view: control, explicitCamera: ref camera, settings: settings, target: controlTarget, timing: ref timing}]
    for _ in 12
    {
        expect renderer.renderViews(ref world, requests)
        expect renderer.renderViews(ref stationary, reference)
    }

    let before = expect Prism.readTarget(gpu, activeTarget)
    world.setTransform(panel, shadowPanel(0.61))
    for _ in 4
    {
        expect renderer.renderViews(ref world, requests)
        expect renderer.renderViews(ref stationary, reference)
    }

    let actual     = expect Prism.readTarget(gpu, activeTarget)
    let expected   = expect Prism.readTarget(gpu, freshTarget)
    let unchanged  = expect Prism.readTarget(gpu, controlTarget)
    let shadow     = transmissionAt(ref expected, 196, 76, 102)
    let drop       = transmissionAt(ref before, 196, 76, 102) - shadow
    let residual   = transmissionAt(ref actual, 196, 76, 102) - shadow
    let fixed      = transmissionAt(ref unchanged, 48, 54, 94, blue: true)
    let fixedError = Math.abs(transmissionAt(ref actual, 48, 54, 94, blue: true) - fixed)
    Console.println(Format.toString("Fog shadow after 67 ms, drop %, residual %, fixed light %, fixed-light error %", drop, residual, fixed, fixedError))
    Swag.require(drop > 0.025, "the panel must darken the amber beam")
    Swag.check(residual < drop * 0.45, "the blocked beam still lights the fog after 67 ms")
    Swag.check(fixedError < 0.003, "moving the panel disturbs the unblocked beam")

    for _ in 12
    {
        expect renderer.renderViews(ref world, requests)
        expect renderer.renderViews(ref stationary, reference)
    }

    world.setTransform(panel, shadowPanel(2.45))
    for _ in 4
    {
        expect renderer.renderViews(ref world, requests)
        expect renderer.renderViews(ref stationary, reference)
    }

    let reopened    = expect Prism.readTarget(gpu, activeTarget)
    let openFresh   = expect Prism.readTarget(gpu, freshTarget)
    let openControl = expect Prism.readTarget(gpu, controlTarget)
    let lit         = transmissionAt(ref openFresh, 196, 76, 102)
    let rise        = lit - shadow
    let missing     = lit - transmissionAt(ref reopened, 196, 76, 102)
    let blueError   = Math.abs(transmissionAt(ref reopened, 48, 54, 94, blue: true) - transmissionAt(ref openControl, 48, 54, 94, blue: true))
    Console.println(Format.toString("Fog shadow reopened after 67 ms, rise %, missing %, fixed-light error %", rise, missing, blueError))
    Swag.require(rise > 0.025, "the opening must restore the amber beam")
    Swag.check(Math.abs(missing) < rise * 0.67, "the open beam is still dim after 67 ms")
    Swag.check(blueError < 0.003, "reopening the shadow disturbs the unblocked beam")
    Swag.check(device.stats().stateMismatches == 0)
}
