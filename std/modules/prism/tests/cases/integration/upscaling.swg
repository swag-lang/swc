#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Width  = 96_u32
const Height = 64_u32

// Frames each image accumulates: enough for the jitter sequence of an upscale by two, twice.
const Frames = 64

// Share of the spacing of the bars a bar covers when its bars and gaps are a few texels wide at
// half the target's size, whose edges only the accumulated jitter places.
const WideBars = 0.4_f32

// Share of the spacing of the bars a bar covers when it is under a texel wide at half the
// target's size: a detail the render samples of one frame miss.
const ThinBars = 0.15_f32

// Share of their height the bars lean sideways in the slanted fence: steep enough that a bar
// under a render texel wide crosses a texel column every few rows.
const Slant = 0.2_f32

// Returns a fence of light bars, each `share` of their spacing wide and leaning `slant` of their
// height sideways, before a dark wall, slanted away from the camera, and a sphere in front of it.
// The bars are the first node, the wall and the sphere the second.
func fenceScene(share: f32, slant = 0.0_f32)->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.9, 0.85, 0.7}))
    result.materials.add(lambertian({0.05, 0.08, 0.12}))
    result.materials.add(lambertian({0.2, 0.5, 0.9}))

    var bars    = primitiveOf(0)
    let spacing = 0.17
    for bar in 12
    {
        let x = -1 + cast(f32, bar) * spacing
        addQuad(ref bars, {x - slant * 0.7, -0.7, x * 0.4}, {spacing * share, 0, spacing * share * 0.4}, {slant * 1.4, 1.4, 0})
    }

    var wall = primitiveOf(1)
    addQuad(ref wall, {-1.2, -0.9, -0.98}, {2.4, 0, 0.96}, {0, 1.8, 0})

    var sphere = primitiveOf(2)
    addSphere(ref sphere, 0.25, 16)
    for ref position in sphere.positions
    {
        deref position += {0.3, -0.2, 0.6}
    }

    var fence: Array!{Primitive}
    fence.add(#move bars)
    placeMesh(ref result, #move fence)

    var primitives: Array!{Primitive}
    primitives.add(#move wall)
    primitives.add(#move sphere)
    placeMesh(ref result, #move primitives)
    return result
}

// Returns the mean distance between the channels of `a` and those of `b`, from 0 to 255. `b` is
// as large as `a` or a whole number of times larger, as a supersampled reference: each pixel of
// `a` is then compared with the average of the block of `b` it covers.
func meanDistance(a, b: *const Pixel.Image)->f32
{
    let factor = b.width / a.width
    let block  = cast(f32, factor * factor)
    var total: f64
    for y in a.height
    {
        for x in a.width
        {
            var red, green, blue: f32
            for by in factor
            {
                for bx in factor
                {
                    let q = b.pixelColor(x * factor + bx, y * factor + by)
                    red   += q.r
                    green += q.g
                    blue  += q.b
                }
            }

            let p = a.pixelColor(x, y)
            total += Math.abs(p.r - red / block) + Math.abs(p.g - green / block) + Math.abs(p.b - blue / block)
        }
    }

    return cast(f32, total / (a.width * a.height * 3))
}

// Returns the mean light that `a` shows beyond `b`, from 0 to 255: the luminance of each pixel of
// `a` over that of the block of `b` it covers, where it is higher, as `meanDistance` compares them.
func excessLight(a, b: *const Pixel.Image)->f32
{
    let factor = b.width / a.width
    let block  = cast(f32, factor * factor)
    var total: f64
    for y in a.height
    {
        for x in a.width
        {
            var light: f32
            for by in factor
            {
                for bx in factor
                {
                    let q = b.pixelColor(x * factor + bx, y * factor + by)
                    light += 0.2126 * q.r + 0.7152 * q.g + 0.0722 * q.b
                }
            }

            let p = a.pixelColor(x, y)
            total += Math.max(0.2126 * p.r + 0.7152 * p.g + 0.0722 * p.b - light / block, 0)
        }
    }

    return cast(f32, total / (a.width * a.height))
}

// The fence uploaded to a renderer, and the camera that frames it.
struct Fence
{
    scene:  Scene
    world:  RenderWorld
    camera: OrbitCamera
}

impl Fence
{
    // Hides the bars from the frames to come, and leaves the wall and the sphere.
    mtd hideBars()
    {
        .scene.nodes[0].visible = false
        .world.refresh(ref .scene, [0_u32])
    }
}

// Uploads the fence of bars `share` of their spacing wide, leaning `slant` of their height, to
// `renderer`, framed close enough that the bars fill the target.
func uploadFence(renderer: *Renderer, share = WideBars, slant = 0.0_f32)->Fence
{
    var result = Fence{scene: fenceScene(share, slant)}
    expect renderer.upload(ref result.scene)
    result.world.extract(ref result.scene)
    result.camera.yaw   = Angle.fromDegrees(-15)
    result.camera.pitch = Angle.fromDegrees(5)
    result.camera.fit(result.scene.bounds())
    result.camera.distance *= 0.55
    return result
}

// Renders `frames` frames of `fence` with `renderer` into a target `supersample` times the size of
// the tests' images each way, and returns the last.
func drawFence(gpu: IDevice, renderer: *Renderer, fence: *const Fence, frames: u32, supersample: u32 = 1)->Pixel.Image
{
    let target = expect gpu.createTarget({width: Width * supersample, height: Height * supersample})
    defer gpu.destroyTarget(target)
    for _ in frames
    {
        expect renderer.render(ref fence.world, fence.camera, target, {0, 0, 0, 1})
    }

    return expect Prism.readTarget(gpu, target)
}

// Uploads the fence of bars `share` of their spacing wide, leaning `slant` of their height, to
// `renderer`, renders `frames` frames of it `supersample` times the size of the tests' images each
// way and returns the last.
func renderFence(gpu: IDevice, renderer: *Renderer, frames: u32, share = WideBars, supersample: u32 = 1, slant = 0.0_f32)->Pixel.Image
{
    let fence = uploadFence(renderer, share, slant)
    return drawFence(gpu, renderer, ref fence, frames, supersample)
}

// Returns the reference image of the fence of bars `share` of their spacing wide, leaning `slant`
// of their height: rendered with anti-aliasing at twice the size of the tests' images each way, to
// compare by blocks of two by two pixels.
func referenceFence(gpu: IDevice, share = WideBars, slant = 0.0_f32)->Pixel.Image
{
    var native = upscalingRenderer(gpu, {maxPixels: 0})
    return renderFence(gpu, ref native, Frames, share, 2, slant)
}

// A renderer that resolves frames over time, with the screen-space passes that give their motion
// and nothing else they compute, and `resolution`.
func upscalingRenderer(gpu: IDevice, resolution: ResolutionSettings)->Renderer
{
    var result = studioRenderer(gpu)
    with ref result.settings
    {
        .samples                          = 1
        .screenSpace.enabled              = true
        .screenSpace.occlusion.enabled    = false
        .screenSpace.reflections.enabled  = false
        .screenSpace.diffuse.enabled      = false
        .screenSpace.antiAliasing.enabled = true
        .resolution                       = resolution
    }

    return result
}

// A still frame rendered at half the target's width and height and upscaled temporally converges
// near the supersampled frame, much nearer than the same frame upscaled from one image: the jitter
// of the upscale puts samples near every output pixel over the frames, and the history keeps them.
// Sharpening moves the result a little and keeps it near.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let reference = referenceFence(gpu)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    let upscaled = renderFence(gpu, ref temporal, Frames)
    Swag.require(temporal.renderScale() == 0.5 and temporal.temporal.width == Width / 2)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false, upscaling: .Spatial})
    let single  = renderFence(gpu, ref spatial, Frames)

    var sharpened = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false, sharpness: 0.5})
    let sharp     = renderFence(gpu, ref sharpened, Frames)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    let sharpError    = meanDistance(ref sharp, ref reference)
    Swag.require(temporalError < 8, "the temporal upscale does not converge near the supersampled frame")
    Swag.require(temporalError < spatialError * 0.5, "the temporal upscale recovers no more detail than the spatial one")
    Swag.require(sharpError < 8 and meanDistance(ref sharp, ref upscaled) > 0.05)
}

// The render scale can change from frame to frame: the scene passes resize, the history at the
// output size is reprojected, and the frames after the change stay near the supersampled frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let reference = referenceFence(gpu)

    var moving = upscalingRenderer(gpu, {maxScale: 1, minScale: 0.25, dynamic: false})
    let fence  = uploadFence(ref moving)
    let scales: [4] f32 = [0.5, 0.75, 0.6, 0.8]
    var image:  Pixel.Image
    for scale in scales
    {
        moving.setRenderScale(scale)
        image = drawFence(gpu, ref moving, ref fence, 16)
        Swag.require(moving.temporal.outputValid, "the output grid stays valid across render scale changes")
    }

    Swag.require(meanDistance(ref image, ref reference) < 8)
}

// Bars thinner than a render texel stay whole: their samples lock the output texels they land in,
// whose history is then kept unclipped, so that the temporal upscale stays much nearer the
// supersampled frame than the spatial one, which shows them broken.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let reference = referenceFence(gpu, ThinBars)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    let upscaled = renderFence(gpu, ref temporal, Frames, ThinBars)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false, upscaling: .Spatial})
    let single  = renderFence(gpu, ref spatial, Frames, ThinBars)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    Swag.require(temporalError < spatialError * 0.6, "the temporal upscale loses the thin bars")
}

// A lock ends once its feature is gone: thin bars taken out of a still frame leave no trace in the
// upscaled frames one jitter sequence later.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var native = upscalingRenderer(gpu, {maxPixels: 0})
    var bare   = uploadFence(ref native, ThinBars)
    bare.hideBars()
    let reference = drawFence(gpu, ref native, ref bare, Frames, 2)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    var fence    = uploadFence(ref temporal, ThinBars)
    let before   = drawFence(gpu, ref temporal, ref fence, Frames)
    fence.hideBars()
    let after = drawFence(gpu, ref temporal, ref fence, temporal.temporal.jitterPhases)
    Swag.require(temporal.temporal.outputValid)
    Swag.require(meanDistance(ref after, ref reference) < 2, "the locks of the bars outlive them")
}

// A moving silhouette must clear its history on the first frame that reveals the wall.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    var fence    = uploadFence(ref temporal)
    discard drawFence(gpu, ref temporal, ref fence, Frames)
    fence.hideBars()
    fence.camera.orbit(Angle.fromDegrees(4), Angle.fromDegrees(1))
    let uncovered  = drawFence(gpu, ref temporal, ref fence, 1)
    let settled    = drawFence(gpu, ref temporal, ref fence, Frames)
    let difference = meanDistance(ref uncovered, ref settled)
    Console.printf("Temporal upscale error on the first uncovered frame %\n", difference)
    Swag.require(difference < 3, "the uncovered wall still shows the moving bars")
}

// Slanted bars thinner than a render texel stay straight: where a bar crosses from one column of
// output texels to the next, it straddles two texels, which both keep their history while it is
// locked, instead of the texel a sample last landed in brightening into a step beside the bar.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let reference = referenceFence(gpu, ThinBars, Slant)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    let upscaled = renderFence(gpu, ref temporal, Frames, ThinBars, 1, Slant)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false, upscaling: .Spatial})
    let single  = renderFence(gpu, ref spatial, Frames, ThinBars, 1, Slant)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    let steps         = excessLight(ref upscaled, ref reference)
    Console.printf("Slanted thin bars: temporal upscale error %, light beside the bars %, spatial error %\n", temporalError, steps, spatialError)
    Swag.require(temporalError < spatialError * 0.25, "the temporal upscale loses the slanted thin bars")
    Swag.require(steps < 1.5, "the slanted thin bars step from one column to the next")
}

// Distance the bars of the fence move along X each frame, and the frames they move: a few render
// texels in all, under one texel a frame, so that most of the wall they uncover lies next to a bar,
// where the neighborhood of the history holds the bars' color.
const BarStep  = 0.03_f32
const BarSteps = 7_u32

// Moves the bars of `fence` by `BarStep` along X, and renders one frame of it with `renderer`, at
// the size of the tests' images.
func slideBars(gpu: IDevice, renderer: *Renderer, fence: *Fence)->Pixel.Image
{
    let bars: [1] u32 = [0]
    fence.scene.nodes[0].translation.x += BarStep
    fence.world.refresh(ref fence.scene, bars)
    return drawFence(gpu, renderer, fence, 1)
}

// A wall that bars moving before a still camera uncover takes its own light at once: its history
// shows the bars, which the depth of the previous frame places in front of it, and which a moving
// surface next to it shows to have left. One jitter sequence after the bars stop, the frame is
// as near the supersampled frame as a still one.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var native  = upscalingRenderer(gpu, {maxPixels: 0})
    var resting = uploadFence(ref native)
    resting.scene.nodes[0].translation.x += BarStep * BarSteps
    resting.world.extract(ref resting.scene)
    let reference = drawFence(gpu, ref native, ref resting, Frames, 2)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    var fence    = uploadFence(ref temporal)
    discard drawFence(gpu, ref temporal, ref fence, Frames)
    var moving: Pixel.Image
    for _ in BarSteps
    {
        moving = slideBars(gpu, ref temporal, ref fence)
    }

    let stopped      = drawFence(gpu, ref temporal, ref fence, temporal.temporal.jitterPhases)
    let movingError  = meanDistance(ref moving, ref reference)
    let stoppedError = meanDistance(ref stopped, ref reference)
    Console.printf("Bars moving before a still camera: temporal upscale error % while moving, % once stopped\n", movingError, stoppedError)
    Swag.require(movingError < 20, "the wall the bars uncover shows them")
    Swag.require(stoppedError < 6, "the wall the bars uncovered keeps their trail")
}

// Size of the feed a screen shows, in texels: about one per render texel of the screen at half the
// size of the tests' images.
const FeedWidth  = 48_u32
const FeedHeight = 32_u32

// Spacing of the stripes of the feed, and the frames the feed holds them before they jump by half
// of it, which turns each stripe into a gap.
const StripeSpacing = 0.5_f32
const StripeHold    = 16_u32

// A screen showing a camera feed of stripes, and the feed's camera.
struct Monitor
{
    scene:  Scene
    world:  RenderWorld
    screen: OrbitCamera     // Frames the screen, which fills the view.
    feed:   OrbitCamera     // Frames the stripes, far from the screen.
}

impl Monitor
{
    // Moves the stripes of the feed by half their spacing along X.
    mtd jump()
    {
        .scene.nodes[1].translation.x += StripeSpacing * 0.5
        let stripes: [1] u32 = [1]
        .world.refresh(ref .scene, stripes)
    }
}

// Returns a monitor: an unlit screen, the first node, whose base color the caller binds to a
// feed, and unlit light stripes far from it, the second, which the feed frames over a dark
// background.
func monitorScene()->Monitor
{
    var result: Monitor
    result.scene = texturedSquares(1, {})
    result.scene.materials[0] = Material{unlit: true}
    result.scene.materials.add(Material{unlit: true, baseColor: {0.9, 0.85, 0.7, 1}})

    var stripes = primitiveOf(1)
    for stripe in 10
    {
        addQuad(ref stripes, {-2.5 + cast(f32, stripe) * StripeSpacing, -2, 0}, {StripeSpacing * 0.5, 0, 0}, {0, 4, 0})
    }

    var primitives: Array!{Primitive}
    primitives.add(#move stripes)
    placeMesh(ref result.scene, #move primitives)
    result.scene.nodes[1].translation = {1000, 0, 0}

    var bounds: Bounds
    bounds.add({999, -1, 0})
    bounds.add({1001, 1, 0})
    result.feed.fit(bounds)
    result.feed.distance *= 0.6
    result.screen.fit(squareBounds(0))
    result.screen.distance *= 0.4
    result.world.extract(ref result.scene)
    return result
}

// Uploads a monitor to `renderer`, renders `frames` frames of it with `settings` into a target
// `supersample` times the size of the tests' images each way, the stripes of the feed jumping
// every `StripeHold` frames, and returns the last.
func renderMonitor(gpu: IDevice, renderer: *Renderer, settings: RenderSettings, frames: u32, supersample: u32 = 1)->Pixel.Image
{
    var monitor = monitorScene()
    expect renderer.upload(ref monitor.scene)
    let feed   = expect gpu.createTarget({width: FeedWidth, height: FeedHeight, sampled: true})
    let target = expect gpu.createTarget({width: Width * supersample, height: Height * supersample})
    defer
    {
        gpu.destroyTarget(target)
        gpu.destroyTarget(feed)
    }

    let texture: [1] ViewTexture = [{material: 0, slot: .BaseColor, target: feed}]
    let views:   [2] RenderView  = [
        {view: renderer.createView(), camera: monitor.feed, target: feed, settings: {environmentIntensity: 0, toneMapper: .Clamp, samples: 1}, background: {0.05, 0.08, 0.12, 1}},
        {view: renderer.createView(), camera: monitor.screen, target: target, settings: settings, background: {0, 0, 0, 1}, textures: texture}]
    for frame in frames
    {
        if frame and frame % StripeHold == 0
        {
            monitor.jump()
        }

        expect renderer.renderViews(ref monitor.world, views)
    }

    return expect Prism.readTarget(gpu, target)
}

// A screen whose feed changes without motion keeps little history of it: the G-buffer pass marks a
// material that shows a view reactive, so that on the frame its stripes jump into its gaps, the
// upscaled frame shows the new stripes, near a supersampled frame drawn without history, where the
// history alone, which the neighborhood holding both colors cannot clip, would show the old ones.
// The anti-aliasing at the target's size follows the same mask.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    // The renderer takes the settings of each view it enters: it is given a copy of its own.
    let frames   = StripeHold * 3 + 1
    var native   = upscalingRenderer(gpu, {maxPixels: 0})
    var settings = native.settings
    settings.screenSpace.antiAliasing.enabled = false
    let reference = renderMonitor(gpu, ref native, settings, frames, 2)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false})
    settings = temporal.settings
    let upscaled = renderMonitor(gpu, ref temporal, settings, frames)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, dynamic: false, upscaling: .Spatial})
    settings = spatial.settings
    let single = renderMonitor(gpu, ref spatial, settings, frames)

    var resolved = upscalingRenderer(gpu, {maxPixels: 0})
    settings = resolved.settings
    let smooth = renderMonitor(gpu, ref resolved, settings, frames)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    let nativeError   = meanDistance(ref smooth, ref reference)
    Console.printf("Feed jumping: temporal upscale error %, spatial %, anti-aliased at the target's size %\n", temporalError, spatialError, nativeError)
    Swag.require(temporalError < 20, "the upscaled screen shows the stripes before the jump")
    Swag.require(spatialError < 24 and nativeError < 14, "the anti-aliased screen shows the stripes before the jump")
}

func turningFencePanel(scene: *Scene, center, half: Vector2, depth: f32, radiance: Vector3)
{
    let low      = center - half
    let high     = center + half
    let material = cast(u32, scene.materials.count)
    scene.materials.add({baseColor: {0, 0, 0, 1}, emissive: radiance, visibleEmissionOnly: true})
    var primitive = primitiveOf(material)
    addQuad(ref primitive, {low.x, low.y, depth}, {high.x - low.x, 0, 0}, {0, high.y - low.y, 0})
    scene.meshes[0].primitives.add(#move primitive)
}

func turningFenceScene()->Scene
{
    var scene: Scene
    scene.meshes.resize(1)
    scene.nodes.add({mesh: 0})
    scene.roots.add(0)
    turningFencePanel(ref scene, {}, {6, 3}, -0.5, {0.037, 0.065, 0.080})
    turningFencePanel(ref scene, {0.48, 0.06}, {1.62, 0.66}, -0.48, {0.13, 0.15, 0.16})
    for i in 95
    {
        let x = -1.11 + cast(f32, i) * 0.034
        let t = cast(f32, i % 7) * 0.012
        turningFencePanel(ref scene, {x, 0.06}, {0.0065, 0.65}, -0.47, {0.19 + t, 0.21 + t, 0.23 + t})
    }

    for i in 44
    {
        let x = -2.13 + cast(f32, i) * 0.095
        turningFencePanel(ref scene, {x, -0.10}, {0.0045 + cast(f32, i % 3) * 0.0018, 0.97}, 0.02, {0.69, 0.35, 0.12})
    }

    turningFencePanel(ref scene, {0, 0.87}, {2.13, 0.025}, 0.03, {0.44, 0.22, 0.08})
    turningFencePanel(ref scene, {0, -1.07}, {2.13, 0.035}, 0.03, {0.44, 0.22, 0.08})
    return scene
}

func turningFenceError(gpu: IDevice, scale, degreesPerFrame: f32)->f32 fail
{
    const TargetWidth  = 480_u32
    const TargetHeight = 270_u32
    const Warmup       = 32_u32
    const TurnFrames   = 20_u32
    const ReferenceStep = 4_u32
    var temporal = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    temporal.settings = {toneMapper: .PbrNeutral, samples: 1, shadows: {enabled: false},
                         solarSky: {enabled: false}, environmentIntensity: 0,
                         resolution: {maxPixels: 0, maxScale: scale, minScale: 0.25, dynamic: false}}
    temporal.settings.screenSpace.enabled = true
    temporal.settings.screenSpace.antiAliasing.enabled = true
    temporal.settings.screenSpace.occlusion.enabled = false
    temporal.settings.screenSpace.diffuse.enabled = false
    temporal.settings.screenSpace.reflections.enabled = false

    var native = try Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    native.settings = temporal.settings
    native.settings.screenSpace.enabled = false
    native.settings.resolution.maxScale = 1
    let scene = turningFenceScene()
    try temporal.upload(ref scene)
    try native.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = try gpu.createTarget({width: TargetWidth, height: TargetHeight})
    defer gpu.destroyTarget(target)
    let reference = try gpu.createTarget({width: TargetWidth * 3, height: TargetHeight * 3})
    defer gpu.destroyTarget(reference)
    let start = OrbitCamera{distance: 3.2, sceneRadius: 4, verticalFov: Angle.fromDegrees(39)}
    let eye   = start.position()
    let clear = Vector4{0, 0, 0, 1}
    for _ in Warmup
    {
        try temporal.render(ref world, start, target, clear)
    }

    var error: f32
    for step in 0_u32 to TurnFrames
    {
        var camera = start
        camera.orbit(Angle.fromDegrees(degreesPerFrame * cast(f32, step)), Angle.fromDegrees(0))
        camera.target = eye - camera.axes().back * camera.distance
        try temporal.render(ref world, camera, target, clear)
        if step != 0 and step % ReferenceStep == 0
        {
            try native.render(ref world, camera, reference, clear)
            let actual   = try Prism.readTarget(gpu, target)
            let expected = try Prism.readTarget(gpu, reference)
            error += meanDistance(ref actual, ref expected) / (TurnFrames / ReferenceStep)
        }
    }

    return error
}

// A pan across a fine fence retains its narrow bars rather than dropping them between jitter phases.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let halfSize = expect turningFenceError(gpu, 0.5, 0.56)
    Swag.check(halfSize < 8.1, Format.toString("the half-size panning fence differs from its supersampled reference by % levels", halfSize))

    let quarterSize = expect turningFenceError(gpu, 0.25, 0.33)
    Swag.check(quarterSize < 11.4, Format.toString("the quarter-size panning fence differs from its supersampled reference by % levels", quarterSize))
}
