#global private

using Core, Core.Math, Pixel, Gpu.Vulkan

func motionLuminance(color: Color)->f32
{
    return 0.2126 * cast(f32, color.r) + 0.7152 * cast(f32, color.g) + 0.0722 * cast(f32, color.b)
}

// Pan and strafe to the authored view. The walls should keep their light while the
// gather settles on the newly visible surfaces. Compare the same pixels after settling.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    let scene = expect Scene.load(testFixturePath("arcade-glow.glb"))
    var endCamera: OrbitCamera
    Swag.require(endCamera.fitScene(ref scene, 0))
    let eye   = endCamera.position()
    let right = endCamera.axes().right
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.targetMs  = 0
    renderer.settings.autoExposure.enabled = false
    expect renderer.upload(ref scene)

    const Width          = 640_u32
    const Height         = 376_u32
    const FirstWallRow   = 96_u32
    const WallRows       = 120_u32
    const TurnFrames     = 40_u32
    const StoppedFrame   = 199_u32
    const SettlingFrames = 10_u32
    const TotalFrames    = 384_u32
    const ReferenceCount = 12_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)

    var settling:  Array!{Image}
    var reference: Array!{f32}
    reference.resize(Width * WallRows)
    for frame in TotalFrames
    {
        let remaining = Math.clamp((cast(f32, StoppedFrame) - frame) / TurnFrames, 0.0, 1.0)
        var camera    = endCamera
        camera.orbit(Angle.fromDegrees(-22 * remaining), Angle.fromDegrees(0))
        camera.target = eye - right * (0.50 * remaining) - camera.axes().back * camera.distance
        expect renderer.render(ref world, camera, target, {})

        if frame >= StoppedFrame and frame < StoppedFrame + SettlingFrames
        {
            settling.add(expect Prism.readTarget(gpu, target))
        }

        if frame >= TotalFrames - ReferenceCount
        {
            let image = expect Prism.readTarget(gpu, target)
            for y in WallRows
            {
                for x in Width
                {
                    let color = image.pixelColor(cast(s32, x), cast(s32, y + FirstWallRow))
                    reference[y * Width + x] += motionLuminance(color) / ReferenceCount
                }
            }
        }
    }

    var dark, bright: u64
    for ref image in settling
    {
        for y in WallRows
        {
            for x in Width
            {
                let color = image.pixelColor(cast(s32, x), cast(s32, y + FirstWallRow))
                let error = motionLuminance(color) - reference[y * Width + x]
                dark   += error < -8 ? 1 : 0
                bright += error > 5 ? 1 : 0
            }
        }
    }

    let total      = cast(f32, settling.count * Width * WallRows)
    let darkRate   = 100.0 * cast(f32, dark) / total
    let brightRate = 100.0 * cast(f32, bright) / total
    Console.printf("arcade wall after turn: dark % percent, bright % percent\n", darkRate, brightRate)

    // Runs spread from 1.5 to 1.9 and from 7.2 to 8.5 (std.prism.gi.150).
    Swag.check(darkRate < 2.1, Format.toString("dark patches cover % percent of the measured wall pixels after the turn", darkRate))
    Swag.check(brightRate < 9, Format.toString("bright patches cover % percent of the measured wall pixels after the turn", brightRate))
}

// Keep separate budgets for the whole image, the entering strip and the
// eighth frame after stopping. A good average can hide a noisy edge.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice({shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or
       not GlobalIllumination.isSupported(gpu) or
       not Upscaler.supports(gpu.features())
    {
        return
    }

    checkGatherPath(gpu, "salon-cove", travel: false, maxError: 4, maxEdge: 5, maxStopped: 3)
    checkGatherPath(gpu, "salon-cove", travel: true, maxError: 3, maxEdge: 3.5, maxStopped: 2.5)
    checkGatherPath(gpu, "courtyard-porch", travel: false, maxError: 3, maxEdge: 3, maxStopped: 2.5)
    checkGatherPath(gpu, "forge-mirror", travel: true, maxError: 6, maxEdge: 6, maxStopped: 5.5)
    checkGatherPath(gpu, "light-well-oculus", travel: true, maxError: 5.5, maxEdge: 3, maxStopped: 5)
    checkGatherPath(gpu, "relay-gold", travel: false, maxError: 4.5, maxEdge: 6, maxStopped: 4)
    checkGatherPath(gpu, "periscope-silver", travel: true, maxError: 2.5, maxEdge: 2.5, maxStopped: 2.5)
    checkGatherPath(gpu, "periscope-silver", travel: false, maxError: 4.5, maxEdge: 5, maxStopped: 3.5)
    checkGatherPath(gpu, "hall-pin", travel: false, maxError: 7, maxEdge: 9, maxStopped: 6)
    checkGatherPath(gpu, "hall-pin", travel: true, maxError: 4, maxEdge: 4, maxStopped: 3.5)
    checkGatherPath(gpu, "canopy-amberfirst", travel: false, maxError: 3.5, maxEdge: 4, maxStopped: 2.5)
    checkGatherPath(gpu, "uplink-silver", travel: false, maxError: 4.5, maxEdge: 4, maxStopped: 4)
    checkGatherPath(gpu, "shade-warm", travel: true, maxError: 3.5, maxEdge: 4, maxStopped: 3.5)
    checkGatherPath(gpu, "duo-split", travel: false, maxError: 3.5, maxEdge: 4.5, maxStopped: 3)
    checkGatherPath(gpu, "dye-honey", travel: false, maxError: 3, maxEdge: 4, maxStopped: 3)
    checkGatherPath(gpu, "relay-silver", travel: false, maxError: 5.5, maxEdge: 9, maxStopped: 4.5)
    checkGatherPath(gpu, "uplink-gold", travel: false, maxError: 5, maxEdge: 7, maxStopped: 4)
    checkGatherPath(gpu, "periscope-black", travel: false, maxError: 5, maxEdge: 6, maxStopped: 5)
    checkGatherPath(gpu, "periscope-black", travel: true, maxError: 3.5, maxEdge: 4, maxStopped: 3)
    checkGatherPath(gpu, "shade-cool", travel: true, maxError: 3.5, maxEdge: 4, maxStopped: 3.5)
    checkGatherPath(gpu, "arcade-gold", travel: true, maxError: 4, maxEdge: 5, maxStopped: 3.5)
    checkGatherPath(gpu, "arcade-gold", travel: false, maxError: 4, maxEdge: 4.5, maxStopped: 3.5)
    checkGatherPath(gpu, "canopy-cyanfirst", travel: true, maxError: 3, maxEdge: 3, maxStopped: 2.5)
    checkGatherPath(gpu, "dye-ocean", travel: false, maxError: 3, maxEdge: 4, maxStopped: 3)
    checkGatherPath(gpu, "duo-blue", travel: false, maxError: 3.5, maxEdge: 4.5, maxStopped: 3)
    checkGatherPath(gpu, "duo-amber", travel: false, maxError: 3.5, maxEdge: 4.5, maxStopped: 3)
    checkGatherPath(gpu, "dye-dense", travel: true, maxError: 3, maxEdge: 4, maxStopped: 3)
    checkGatherPath(gpu, "canopy-single", travel: false, maxError: 3.5, maxEdge: 4, maxStopped: 3)
    checkGatherPath(gpu, "pbr-material-gallery", travel: true, maxError: 1.8, maxEdge: 1, maxStopped: 1.5)
}

func checkGatherPath(gpu: IDevice, name: string, travel: bool, maxError, maxEdge, maxStopped: f32)
{
    let scene = expect Scene.load(testFixturePath(Format.toString("%.glb", name)))
    var start: OrbitCamera
    let gallery = name == "pbr-material-gallery"
    if gallery
    {
        // The gallery has no camera. Match the benchmark's orbit around the bounds.
        start.verticalFov = Angle.fromDegrees(45)
        start.fit(scene.bounds())
        start.orbit(Angle.fromDegrees(-30), Angle.fromDegrees(15))
    }
    else
    {
        Swag.require(start.fitScene(ref scene, 0))
    }

    let eye = start.position()
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic  = false
    renderer.settings.resolution.maxScale = 0.5
    renderer.settings.autoExposure.adaptationSpeed = 0
    let duo    = name == "duo-blue" or name == "duo-amber"
    let pillar = duo or name == "duo-split" or name == "dye-honey" or name == "dye-ocean"
    let wall   = name == "relay-silver" or name == "uplink-gold"
    let canopy = name == "canopy-amberfirst" or name == "canopy-cyanfirst" or name == "canopy-single"
    if name == "courtyard-porch" or canopy
    {
        renderer.settings.solarSky = {enabled: true, hour: 12}
        if canopy
        {
            renderer.settings.exposure = {0.3}
        }
    }
    else if pillar or name == "dye-dense" or name == "shade-warm" or name == "shade-cool"
    {
        renderer.settings.environmentIntensity = 0
        renderer.settings.exposure = {1}
    }
    else if wall or
            name == "relay-gold" or
            name == "uplink-silver" or
            name == "hall-pin" or
            name == "arcade-gold"
    {
        renderer.settings.environmentIntensity = 0
        renderer.settings.exposure = {name == "hall-pin" ? 4.0 : 6.0}
    }

    renderer.setRenderScale(0.5)
    expect renderer.upload(ref scene)
    const Width  = 960
    const Height = 540
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)

    // Reproduce the benchmark's nine loading frames before the 64 warmup
    // and twelve still frames for the pin lights' near-field paths.
    let pins = travel and name == "hall-pin"
    let warmup = pins ? 85 : 76
    for _ in warmup
    {
        expect renderer.render(ref world, start, target, {})
    }

    var camera: OrbitCamera
    var pinViews: [2] Pixel.Image

    // Stop with the pillar or the unbroken wall just inside the left edge.
    var firstContrast: f32
    let shortTravel = name == "shade-cool" or name == "dye-dense"
    let frames = (pillar or name == "periscope-black") ? 31 : (wall or shortTravel ? 24 : 32)
    for frame in frames
    {
        camera = start
        if travel
        {
            camera.target += camera.axes().right * (0.006 * camera.distance * cast(f32, frame))
        }
        else
        {
            camera.orbit(Angle.fromDegrees(cast(f32, frame)), Angle.fromDegrees(0))
            camera.target += eye - camera.position()
        }

        expect renderer.render(ref world, camera, target, {})

        if pins and (frame == 7 or frame == 14)
        {
            pinViews[frame == 7 ? 0 : 1] = expect Prism.readTarget(gpu, target)
        }

        // Measure the two consecutive views of the same wall. A single
        // random probe packet can raise the contrast for one frame.
        if wall and frame == 22
        {
            let first = expect Prism.readTarget(gpu, target)
            firstContrast = wallContrast(ref first, name)
        }
    }

    let moving = expect Prism.readTarget(gpu, target)
    for _ in 8
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let stopped = expect Prism.readTarget(gpu, target)
    for _ in 71
    {
        expect renderer.render(ref world, camera, target, {})
    }

    let previous = expect Prism.readTarget(gpu, target)
    expect renderer.render(ref world, camera, target, {})
    let settled = expect Prism.readTarget(gpu, target)
    if pins
    {
        // A hot cache cell can contaminate a settled view while the last
        // frame of the path still looks clean. Keep pose six in the sequence
        // to reproduce the same history at the two affected poses.
        for frame, index in [6, 7, 14]
        {
            camera = start
            camera.target += camera.axes().right * (0.006 * camera.distance * cast(f32, frame))
            for _ in 64
            {
                expect renderer.render(ref world, camera, target, {})
            }

            if not index
            {
                continue
            }

            let reference = expect Prism.readTarget(gpu, target)
            var error: f32
            for y in Height
            {
                for x in Width
                {
                    let px = cast(s32, x)
                    let py = cast(s32, y)
                    error += Math.abs(motionLuminance(pinViews[index - 1].pixelColor(px, py)) - motionLuminance(reference.pixelColor(px, py)))
                }
            }

            error /= Width * Height
            Swag.check(error < 4.5, Format.toString("pin lights change the settled view by % levels at frame %", error, frame))
        }
    }

    var motionError, edge, after, flicker, totalLight, lightChange: f32
    const Strip = 160
    for y in Height
    {
        for x in Width
        {
            let px        = cast(s32, x)
            let py        = cast(s32, y)
            let reference = motionLuminance(settled.pixelColor(px, py))
            let change    = motionLuminance(moving.pixelColor(px, py)) - reference
            let delta     = Math.abs(change)
            lightChange += change
            totalLight  += reference
            motionError += delta
            after       += Math.abs(motionLuminance(stopped.pixelColor(px, py)) - reference)
            flicker     += Math.abs(motionLuminance(previous.pixelColor(px, py)) - reference)
            if travel ? x >= Width - Strip : x < Strip
            {
                edge += delta
            }
        }
    }

    motionError /= Width * Height
    after       /= Width * Height
    edge        /= Strip * Height
    flicker     /= Width * Height
    Console.printf("%: motion %, entering edge %, stopped %, flicker %\n", name, motionError, edge, after, flicker)
    Swag.check(flicker < 0.5, Format.toString("% changes by % levels between the last two still frames", name, flicker))
    Swag.check(totalLight > Width * Height * (gallery ? 5 : 20), Format.toString("% has no usable lighting reference", name))
    Swag.check(motionError < maxError, Format.toString("% differs from its settled image by % levels in motion", name, motionError))
    Swag.check(edge < maxEdge, Format.toString("% differs by % levels at the entering edge", name, edge))
    Swag.check(after < maxStopped, Format.toString("% still differs by % levels eight frames after stopping", name, after))
    if gallery
    {
        // The spheres have moved left of this strip. A stale thin-feature
        // lock leaves bright dots in the sky and biases the exposure meter.
        var trail: u32
        for y in 100 until 440
        {
            for x in 550 until 660
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                let delta = motionLuminance(moving.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py))
                trail += delta > 32 ? 1 : 0
            }
        }

        // Compare the face of the gray sphere away from its silhouette.
        var drift: f32
        for y in 320 until 384
        {
            for x in 192 until 256
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                drift += motionLuminance(moving.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py))
            }
        }

        drift /= 64 * 64
        Swag.check(trail < 8, Format.toString("gallery spheres leave % bright pixels behind", trail))
        Swag.check(Math.abs(drift) < 10, Format.toString("gallery sphere changes by % levels during travel", drift))
    }

    if duo
    {
        // A missing tangent darkens just the top of the entering pillar.
        // Compare two strips of the same face, removing the settled gradient.
        var step: f32
        for y in 6 until 26
        {
            for x in 9
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                step += motionLuminance(moving.pixelColor(px, py)) - motionLuminance(moving.pixelColor(px, py + 24))
                step -= motionLuminance(settled.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py + 24))
            }
        }

        step /= 9 * 20
        Swag.check(Math.abs(step) < 4, Format.toString("% corner changes by % levels in the turn", name, step))
    }

    if name == "dye-dense"
    {
        // Adjacent output columns alternate in weight just past the pillar.
        // Measure the ripple along the flat face without counting its edge.
        var columns: [13] f32
        var ripple: f32
        for x in columns.count
        {
            for y in 64
            {
                columns[x] += motionLuminance(moving.pixelColor(887 + cast(s32, x), cast(s32, y))) / 64
            }

            if x >= 2
            {
                ripple += Math.abs(columns[x - 1] - (columns[x - 2] + columns[x]) * 0.5)
            }
        }

        ripple /= columns.count - 2
        Swag.check(ripple < 1.8, Format.toString("dye pillar stripes average % levels during travel", ripple))
    }

    if pillar
    {
        // A bright rectangle on the narrow face can disappear in the strip average.
        var excess: f32
        for y in 190 until 218
        {
            for x in 1 until 12
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                excess += motionLuminance(moving.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py))
            }
        }

        excess /= 11 * 28
        Swag.check(Math.abs(excess) < 8, Format.toString("% pillar differs by % levels during the turn", name, excess))
    }

    if wall
    {
        let secondContrast = wallContrast(ref moving, name)
        let bands = (firstContrast + secondContrast) * 0.5
        Console.printf("%: stripe contrast % and %\n", name, firstContrast, secondContrast)
        Swag.check(bands < 1, Format.toString("% wall stripes average % levels during the turn", name, bands))
    }

    if name == "shade-cool"
    {
        // The entering ceiling corner is a small fraction of the full edge strip.
        var excess: f32
        for y in 64
        {
            for x in 880 until 944
            {
                let px = cast(s32, x)
                let py = cast(s32, y)
                excess += motionLuminance(moving.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py))
            }
        }

        excess /= 64 * 64
        Swag.check(Math.abs(excess) < 7, Format.toString("shade corner differs by % levels during travel", excess))
    }

    if (name == "periscope-silver" or name == "periscope-black") and not travel
    {
        // The floor seam fills only a few rows. A frame average misses it.
        var bright:    u32
        var seamError: f32
        for y in 480 until 540
        {
            for x in 140 until 220
            {
                let px     = cast(s32, x)
                let py     = cast(s32, y)
                let excess = motionLuminance(moving.pixelColor(px, py)) - motionLuminance(settled.pixelColor(px, py))
                bright    += excess > 60 ? 1 : 0
                seamError += Math.abs(excess)
            }
        }

        seamError /= 80 * 60
        Swag.check(bright < 48, Format.toString("% floor seam covers % bright pixels", name, bright))
        Swag.check(seamError < 11, Format.toString("% floor seam differs by % levels", name, seamError))
    }

    if name != "salon-cove"
    {
        return
    }

    // The turn frames a blank wall. Travel ends on the pillars instead.
    if travel
    {
        lightChange /= Width * Height
        Swag.check(Math.abs(lightChange) < 1, Format.toString("salon brightness changes by % levels during travel", lightChange))
        return
    }

    // Measure the contrast between columns half a probe tile apart.
    // Thin stripes can be visible even when the average error is low.
    const Columns = 150
    const Rows    = 250
    const Step    = 16
    var column: [Columns] f32
    var bias, error, contrast: f32
    for x in Columns
    {
        for y in Rows
        {
            let px    = 30 + cast(s32, x)
            let py    = 160 + cast(s32, y)
            let light = motionLuminance(moving.pixelColor(px, py))
            let delta = light - motionLuminance(settled.pixelColor(px, py))
            column[x] += light / Rows
            bias      += delta
            error     += Math.abs(delta)
        }

        if x >= Step
        {
            contrast = Math.max(contrast, Math.abs(column[x] - column[x - Step]))
        }
    }

    const Pixels = Columns * Rows
    bias  /= Pixels
    error /= Pixels
    Swag.check(contrast < 2.5, Format.toString("vertical bands on the salon wall differ by % levels", contrast))
    Swag.check(Math.abs(bias) < 3, Format.toString("the salon wall changes brightness by % levels after the turn", bias))
    Swag.check(error < 4, Format.toString("the salon wall differs from its settled image by % levels", error))
}

func wallContrast(moving: *const Image, name: string)->f32
{
    // Subtract the linear lighting gradient across each projected tile.
    var columns: [100] f32
    const Width = 12
    var window: [Width] f32
    var bands, sum, peak: f32
    for x in columns.count
    {
        for y in 180 until 320
        {
            columns[x] += motionLuminance(moving.pixelColor(cast(s32, x + 8), cast(s32, y))) / 140
        }

        if x >= 32
        {
            let contrast = columns[x - 16] - (columns[x] + columns[x - 32]) * 0.5
            bands += Math.abs(contrast)
            if x >= 48
            {
                // A stripe reverses contrast every half tile. Subtract the
                // adjacent contrast to cancel smooth curvature near the pillar.
                let adjacent = columns[x - 32] - (columns[x - 16] + columns[x - 48]) * 0.5
                let ripple   = Math.abs(contrast - adjacent) * 0.5
                let slot     = (x - 48) % Width
                sum += ripple - window[slot]
                window[slot] = ripple
                peak = Math.max(peak, sum / Width)
            }
        }
    }

    Swag.check(peak < 1, Format.toString("% wall has a local stripe of % levels", name, peak))
    return bands / 68
}
