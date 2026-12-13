#global if #command == Swag.CompilerCommand.Test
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

// Returns a fence of light bars, each `share` of their spacing wide, before a dark wall, slanted
// away from the camera, and a sphere in front of it. The bars are the first node, the wall and the
// sphere the second.
func fenceScene(share: f32)->Scene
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
        addQuad(ref bars, {x, -0.7, x * 0.4}, {spacing * share, 0, spacing * share * 0.4}, {0, 1.4, 0})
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

// The fence uploaded to a renderer, and the camera that frames it.
struct Fence
{
    scene:  Scene
    world:  RenderWorld
    camera: OrbitCamera
}

impl Fence
{
    // Takes the bars out of the frames to come, far above the view, and leaves the wall and the
    // sphere.
    mtd hideBars()
    {
        .scene.nodes[0].translation = {0, 100, 0}
        .world.extract(ref .scene)
    }
}

// Uploads the fence of bars `share` of their spacing wide to `renderer`, framed close enough that
// the bars fill the target.
func uploadFence(renderer: *Renderer, share = WideBars)->Fence
{
    var result = Fence{scene: fenceScene(share)}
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
    for frames
    {
        expect renderer.render(ref fence.world, fence.camera, target, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(target)
}

// Uploads the fence of bars `share` of their spacing wide to `renderer`, renders `frames` frames of
// it `supersample` times the size of the tests' images each way and returns the last.
func renderFence(gpu: IDevice, renderer: *Renderer, frames: u32, share = WideBars, supersample: u32 = 1)->Pixel.Image
{
    let fence = uploadFence(renderer, share)
    return drawFence(gpu, renderer, ref fence, frames, supersample)
}

// Returns the reference image of the fence of bars `share` of their spacing wide: rendered with
// anti-aliasing at twice the size of the tests' images each way, to compare by blocks of two by
// two pixels.
func referenceFence(gpu: IDevice, share = WideBars)->Pixel.Image
{
    var native = upscalingRenderer(gpu, {maxPixels: 0})
    return renderFence(gpu, ref native, Frames, share, 2)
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
        return
    }

    let reference = referenceFence(gpu)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25})
    let upscaled = renderFence(gpu, ref temporal, Frames)
    Swag.require(temporal.renderScale() == 0.5 and temporal.temporal.width == Width / 2)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, upscaling: .Spatial})
    let single  = renderFence(gpu, ref spatial, Frames)

    var sharpened = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, sharpness: 0.5})
    let sharp     = renderFence(gpu, ref sharpened, Frames)

    let temporalError = meanDistance(ref upscaled, ref reference)
    let spatialError  = meanDistance(ref single, ref reference)
    let sharpError    = meanDistance(ref sharp, ref reference)
    Swag.require(temporalError < 8, "the temporal upscale does not converge near the supersampled frame")
    Swag.require(temporalError < spatialError * 0.5, "the temporal upscale recovers no more detail than the spatial one")
    Swag.require(sharpError < 8 and meanDistance(ref sharp, ref upscaled) > 0.05)
}

// The render scale can change from frame to frame: the scene passes resize, the history at the
// output size is seeded again, and the frames after the change stay near the supersampled frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not Upscaler.supports(gpu.features())
    {
        return
    }

    let reference = referenceFence(gpu)

    var moving = upscalingRenderer(gpu, {maxScale: 1, minScale: 0.25})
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
        return
    }

    let reference = referenceFence(gpu, ThinBars)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25})
    let upscaled = renderFence(gpu, ref temporal, Frames, ThinBars)

    var spatial = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25, upscaling: .Spatial})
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
        return
    }

    var native = upscalingRenderer(gpu, {maxPixels: 0})
    var bare   = uploadFence(ref native, ThinBars)
    bare.hideBars()
    let reference = drawFence(gpu, ref native, ref bare, Frames, 2)

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25})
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
        return
    }

    var temporal = upscalingRenderer(gpu, {maxScale: 0.5, minScale: 0.25})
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
