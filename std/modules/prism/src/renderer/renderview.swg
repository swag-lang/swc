#global public

using Core, Core.Math

// Identifies a persistent rendering view owned by a [[Prism.Renderer]].
#[Swag.Opaque]
struct RenderViewHandle
{
    slot:       u32
    generation: u64
}

impl RenderViewHandle
{
    // Reports whether this handle names a slot. The renderer checks whether its generation is live.
    mtd const isValid()->bool => .slot != 0
}

// Host clocks for a logical [[Prism.RenderView]].
//
// Supply the time since this view last drew, including time elapsed while it was skipped.
// Both durations must be finite and at least zero. A batch error identifies the clock and the
// one-based view position. Each effect initializes on its first draw.
// The clocks leave dynamic resolution and streaming under [[Prism.FramePacing]].
struct RenderViewTiming
{
    public
    {
        displaySeconds:    f32     // Advances timed exposure adaptation and seconds-based LOD fades.
        simulationSeconds: f32     // Advances fog drift. Use zero while the simulation is paused.
    }
}

internal impl RenderViewTiming
{
    func validate(display, simulation: f64, viewNumber = 0_u64) fail
    {
        let maximum      = cast(f64, Swag.F32.Max)
        let validDisplay = display >= 0 and display <= maximum
        if validDisplay and simulation >= 0 and simulation <= maximum
        {
            return
        }

        let clock   = validDisplay ? "simulation" : "display"
        let message = viewNumber ?
                      Format.toString("view % needs a finite nonnegative % duration that fits in f32", viewNumber, clock) :
                      Format.toString("the % duration must be finite, nonnegative and fit in f32", clock)
        fail Errors.BadParameterError{Errors.mkString(message)}
    }
}

// A host's absolute display and simulation times for a logical [[Prism.RenderView]].
//
// Keep the sample of each view's last submitted draw. Consecutive display samples may use
// the same simulation time, and a view can skip several simulation ticks between draws.
struct RenderViewClockSample
{
    public
    {
        displaySeconds:    f64     // Time on the host's monotonic display clock.
        simulationSeconds: f64     // Time of the simulation state supplied for this draw.
    }
}

impl RenderViewClockSample
{
    // Returns the elapsed clocks since the view's `previous` sample.
    //
    // Subtracts in double precision before converting to [[Prism.RenderViewTiming]]. Fails when
    // either clock goes backward or a duration cannot be represented as a finite `f32`.
    mtd const elapsedSince(previous: RenderViewClockSample)->RenderViewTiming fail
    {
        let display    = .displaySeconds - previous.displaySeconds
        let simulation = .simulationSeconds - previous.simulationSeconds
        try RenderViewTiming.validate(display, simulation)
        return {cast(f32, display), cast(f32, simulation)}
    }
}

// Renders one camera into a caller-owned target in [[Prism.Renderer.renderViews]].
//
// Reuse the handle for the same camera across frames to preserve its temporal history. The
// target size defines the viewport and the orbit camera's aspect ratio. An explicit host
// camera keeps its own projection. A sampled target can be
// composed on screen, read by another view or read by custom passes through
// [[Prism.IDevice.createTargetDescriptor]].
struct RenderView
{
    public
    {
        view:       RenderViewHandle                   // Persistent history created by the renderer.
        camera:     OrbitCamera                        // Camera for this draw.
        target:     TargetHandle                       // Destination on the renderer's device.
        settings:   RenderSettings                     // Rendering settings for this draw.
        background: Vector4                            // Display color under uncovered pixels.
        overlays:   [..] const IRenderOverlay = []     // Overlays borrowed for this draw.
        textures:    [..] const ViewTexture    = []     // Sampled targets bound to materials in this draw.
        waterBodies: [..] const WaterSurface   = []     // Water surfaces borrowed for this draw in declaration order.
        particles:   [..] const ParticleSprite = [] // Sprites borrowed for the draw, in render-world coordinates.
        gpuParticles: maybe *const GpuParticleSystem  // Borrowed from this renderer's device. Requires ordered alpha at one sample and sampled pane depth when glass is present.
        gpuParticleCoveragePixels: u32            // Sum of projected GPU sprite rectangles in internal pixels. Zero leaves coverage unlimited.
        particleTrails: [..] const ParticleTrailStrip = [] // Ribbon paths borrowed for this draw.
        particleVolumes: [..] const ParticleVolume = [] // Volumetric particles borrowed for this draw.
        waterTime:   f64                               // Animation time in seconds, shared by water and material shaders and finite at shader precision.
        wetnessFields: [..] const SurfaceWetnessField = []  // Extra wetness fields borrowed for this draw on the renderer's device.
        explicitCamera: maybe *const RenderCamera         // Host camera borrowed for this draw. Null uses `camera`.
        timing:      maybe *const RenderViewTiming         // Borrowed clocks for this draw. Null follows [[Prism.FramePacing]].
        simulationTick: SimulationTick                   // Host tick of the view inputs, when supplied.
    }

    internal frameRequest: u64     // Serial of the owning View's request, when used by a View.
}

// Identifies the host simulation tick that supplied a render request.
struct SimulationTick
{
    public
    {
        value: u64     // Tick supplied by the host. Zero can identify a tick.
        known: bool     // Whether the request carried a simulation tick.
    }
}

// Reports how far a view reached in a call to [[Prism.Renderer.renderViews]].
enum ViewSubmissionStatus
{
    Skipped       // The draw did not start, including when batch validation rejected the inputs.
    Failed        // The draw started but could not submit all passes. Its output is incomplete.
    Submitted     // All passes submitted. The output is ready once its tickets complete.
}

// Describes the submission of one view, including work issued before a device error.
struct ViewSubmission
{
    public
    {
        status:         ViewSubmissionStatus     // Whether the view submitted a complete output.
        tickets:        [3] SubmitTicket         // Latest ticket per [[Prism.QueueKind]], indexed by queue. Zero means no work on that queue.
        serial:         u64                     // Acceptance order within this renderer's view batches. Zero for a skipped draw.
        originRevision: u64                     // Coordinate-origin revision of the accepted world. Zero when unspecified or skipped.
        simulationTick: SimulationTick         // Host tick of the accepted inputs, when supplied.
    }
}

impl ViewSubmission
{
    // Polls the successful output without waiting. Pass the renderer's device.
    //
    // Fails on a device error when the backend provides [[Gpu.ISubmissionTicketPolling]].
    // Other backends report completion through [[Gpu.IDevice.isComplete]].
    mtd const pollReady(device: IDevice)->bool fail
    {
        if .status != .Submitted
        {
            return false
        }

        var ready = true
        for ticket in .tickets where ticket.isValid()
        {
            if device is Gpu.ISubmissionTicketPolling as timeline
            {
                ready = (try timeline.pollSubmissionTicket(ticket)) and ready
            }
            else
            {
                ready = device.isComplete(ticket) and ready
            }
        }

        return ready
    }

    // Waits for this view's issued work on the renderer's device before the caller reuses its
    // targets. Includes work issued by a failed draw. Fails if waiting on a ticket fails.
    mtd const waitForUses(device: IDevice) fail
    {
        for ticket in .tickets where ticket.isValid()
        {
            try device.wait(ticket)
        }
    }
}

// Binds the display color of a sampled target to a scene material for one view.
//
// The target uses the renderer's display encoding in an `Rgba8` attachment. Prism decodes its
// sRGB color when shading. The material keeps its texture coordinates, transform and color
// factor. For a screen that emits light, use the emissive slot and a nonzero emissive factor.
struct ViewTexture
{
    public
    {
        material: u32     // Index in the uploaded scene's materials.
        slot:     TextureSlot = .BaseColor     // The base color or emissive slot.
        target:   TargetHandle     // Sampled target on the renderer's device.
    }
}

// Places a sampled view output in one region of a display target.
struct ViewComposition
{
    public
    {
        source: TargetHandle     // The sampled view output.
        region: PassRegion       // Destination rectangle in pixels, from the top left. Both dimensions are positive.
    }
}

internal struct ComposeViewsPass
{
    display:    GraphResource
    desc:       TargetDesc
    background: Vector4
    pipeline:   PipelineHandle
    sampler:    u32     // Sampler table entry the view outputs are read with.
    views:      [..] const ViewComposition = []
    entries:    [..] const u32 = []     // Texture table entry of the source of each view.
}

internal impl IRenderPass for ComposeViewsPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.display), .background)
        if .views.count
        {
            commands.setPipeline(.pipeline)
            let xScale = 2 / cast(f32, .desc.width)
            let yScale = 2 / cast(f32, .desc.height)
            for view, index in .views
            {
                let region = view.region
                let bounds: Shading.F32x4 = [cast(f32, region.x) * xScale - 1, cast(f32, region.y) * yScale - 1,
                                             cast(f32, region.width) * xScale, cast(f32, region.height) * yScale]
                commands.setPushConstants(Shading.ComposePush{region: bounds, source: .entries[index], sampler: .sampler})
                commands.draw(6)
            }
        }

        commands.endPass()
    }
}
