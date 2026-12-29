#global public

using Core

internal struct WorldViewInputs
{
    camera:    RenderCamera
    timing:    RenderViewTiming
    overlays:  Array!{IRenderOverlay}
    textures:  Array!{ViewTexture}
    water:     Array!{WaterSurface}
    particles: Array!{ParticleSprite}
    trails:    Array!{ParticleTrailStrip}
    points:    Array!{ParticleTrailPoint}
    volumes:   Array!{ParticleVolume}
    wetness:   Array!{SurfaceWetnessField}
}

// The view inputs published for a world by [[Prism.WorldHandoff.publishFrame]].
//
// A snapshot owns copies of the input lists, trail points, explicit cameras
// and clocks. It borrows the overlay objects, GPU particle systems, and device
// resources named by its views.
#[Swag.Opaque, Swag.NoCopy]
struct WorldFrameSnapshot
{
    records:   Array!{RenderView}
    inputs:    Array!{WorldViewInputs}
    tick:      u64
    revision:  u64
    populated: bool
}

impl WorldFrameSnapshot
{
    // Reports whether the last applied packet carried view inputs.
    mtd const hasFrame()->bool => .populated

    // Returns the simulation tick supplied with the publication.
    //
    // Check [[Prism.WorldFrameSnapshot.hasFrame]] before using it. Tick zero can identify a frame.
    mtd const simulationTick()->u64 => .tick

    // Returns the coordinate origin revision supplied with the publication.
    //
    // Zero means the host supplied no revision or the snapshot holds no frame.
    mtd const originRevision()->u64 => .revision

    // Borrows the views for the mirror supplied to [[Prism.WorldHandoff.receiveFrame]].
    //
    // The slice and the CPU inputs it names last until this snapshot receives another packet.
    // Each view carries this snapshot's simulation tick.
    mtd const views()->[..] const RenderView => .records.toSlice()
}

internal impl WorldFrameSnapshot
{
    // Captures pointers only after the backing records have their final addresses.
    mtd capture(tick, originRevision: u64, views: [..] const RenderView)
    {
        .records = views
        .inputs.resize(views.count)
        for ref view, index in .records
        {
            let input = ref .inputs[index]
            view.simulationTick = {value: tick, known: true}
            if view.explicitCamera
            {
                input.camera = deref view.explicitCamera
                view.explicitCamera = ref input.camera
            }

            if view.timing
            {
                input.timing = deref view.timing
                view.timing = ref input.timing
            }

            input.overlays  = view.overlays
            input.textures  = view.textures
            input.water     = view.waterBodies
            input.particles = view.particles
            input.trails    = view.particleTrails
            input.volumes   = view.particleVolumes
            input.wetness   = view.wetnessFields
            input.points.clear()
            for ref trail in input.trails
            {
                input.points.add(trail.points)
            }

            var first = 0_u64
            for ref trail in input.trails
            {
                let end = first + trail.points.count
                trail.points = input.points.toSlice()[first until end]
                first = end
            }

            view.overlays        = input.overlays.toSlice()
            view.textures        = input.textures.toSlice()
            view.waterBodies     = input.water.toSlice()
            view.particles       = input.particles.toSlice()
            view.particleTrails  = input.trails.toSlice()
            view.particleVolumes = input.volumes.toSlice()
            view.wetnessFields   = input.wetness.toSlice()
        }

        .tick      = tick
        .revision  = originRevision
        .populated = true
    }

    mtd reset()
    {
        .records.clear()
        .tick      = 0
        .revision  = 0
        .populated = false
    }
}
