#global public

using Core, Core.Math

// What a debug view of the probe volume shows over the frame.
enum ProbeDebugView
{
    None                // Nothing.
    Probes              // A sphere at each probe, shaded with the irradiance it stores.
    IrradianceAtlas     // The irradiance atlas of every cascade, over the frame.
    VisibilityAtlas     // The mean distance of the visibility atlas of every cascade, over the frame.
    ProbeState          // Spheres colored by the availability of their irradiance.
    InstanceBvh         // The world-space bounds of the software instance hierarchy.
}

// How a [[Prism.Renderer]] lights a scene with ray-traced global illumination.
//
// Diffuse indirect light comes from volumes of irradiance probes around the camera, after Dynamic
// Diffuse Global Illumination (Majercik et al., 2019 and 2021). Each cascade is a grid of
// `probeCounts` probes. With `probeSpacing` zero, the renderer concentrates the finest grid
// on surfaces in view, between one centimeter and one meter per cell. With three or more grids
// the last grid expands to reach distant surfaces. A positive value fixes the finest spacing
// in meters and each successive grid doubles it. The grids are centered
// on the scene on axes where it fits, or scrolled by whole probes along larger axes as the
// camera moves. A frame traces `raysPerProbe` rays from
// as many probes as `rayBudget` allows against the ray tracing scene: first the probes that just
// entered the volume, then those whose light changed, then the others in turn; a probe in open
// space or inside a wall traces only the few fixed rays that tell when it wakes up, and costs only
// those. Their hits are shaded with the direct light and the probes themselves, which gives every
// further bounce. The blend raises `hysteresis` to the number of frames since the previous
// update. For settled irradiance the exponent approaches the square root of that interval,
// so a single late batch contributes less noise. New probes and changes in lighting shorten
// the history. Points outside every cascade keep the environment's diffuse light.
//
// Probes that stay in a scrolling grid keep their maps. The renderer can also reserve
// atlas slots for probes just outside the active grids, so they keep their maps when
// they return. Automatic spacing uses that reserve on supported atlas sizes. For fixed
// spacing, enable it with `retainScrolledProbes`.
//
// A primitive the renderer streams ([[Prism.ImportOptions.deferMeshBuffers]]) is traced through a
// fixed proxy level of detail: the coarsest cooked level whose error, scaled by its largest
// placement in the scene, stays below `proxyError` times the initial scene spacing, chosen when its levels
// are known. Probes integrate over their spacing, so finer geometry changes nothing they resolve,
// and a level that does not follow the camera keeps their history steady. The proxy stays
// resident whatever the camera sees, and counts as a fixed cost of
// [[Prism.Renderer.setMeshMemoryBudget]]; traced reflections and emissive lights see it too.
//
// The volumes trace rigid geometry in Prism's BVH in compute shaders. Skinned and morphed surfaces
// receive the probes' light, and their current pose contributes through screen-space lighting when
// enabled. They need storage buffers and storage textures ([[Prism.DeviceFeatures.storageBuffers]]
// and [[Prism.DeviceFeatures.storageTextures]]).
// Hardware ray queries accelerate the trace when available; the software BVH is much slower, so
// lower [[Prism.GlobalIlluminationSettings.rayBudget]] on devices without them.
struct GlobalIlluminationSettings
{
    public
    {
        #[AppliesOnLoad, Gui.Properties.Description("Applies when a scene is next loaded.")]
        enabled: bool     // Whether probes give the diffuse indirect light, where the device traces rays.
        #[AppliesOnLoad, Gui.Properties.Description("Zero adapts to visible surfaces. A positive value sets the spacing in meters. Applies when a scene is next loaded.")]
        probeSpacing: f32                       // Finest spacing in meters, or zero to adapt to the view.
        probeCounts:  [3] u32 = [16, 8, 16]     // Probes of each cascade along X, Y and Z, from two to 64 each.
        cascades:     u32     = 3               // Cascades, from one to four.
        raysPerProbe: u32     = 128             // Rays a probe traces when it updates, from 64 to 256, a multiple of 32.
        rayBudget:    u32     = 131072          // Rays traced per frame, across the cascades: new probes first, then those whose light changed, then the others in turn; an inactive probe costs its 32 fixed rays.
        hysteresis:   f32     = 0.995           // Base fraction of history retained per frame, from zero to below one. Settled irradiance ages more slowly between updates.
        bias:         f32     = 0.3             // Normal offset for probe visibility, as a fraction of the finest spacing.
        #[AppliesOnLoad, Gui.Properties.Description("Applies when a scene is next loaded.")]
        proxyError:           f32 = 0.5          // Proxy error as a fraction of the initial spacing, before the grid adapts to the view.
        intensity:            f32 = 1            // Scale of the indirect light, one for physically consistent light.
        debugView:            ProbeDebugView     // What a debug view shows.
        useRadianceCache:     bool               // Enables the experimental world-space bounce cache.
        retainScrolledProbes: bool               // Reserves atlas slots for returning probes with fixed spacing, when layout and device limits allow.
        unboundedLightSamples: u32               // Maximum lamps drawn from large sets of unbounded local lights per non-fixed probe hit. Zero evaluates every candidate.
    }
}

// The grid snaps to whole cells. Allow a full interpolation cell at both ends
// and one more cell for snapping, besides the gap between probe and cell counts.
// The scene fit sets the outer reach and proxy detail, independent of the view.
internal func sceneProbeSpacing(settings: GlobalIlluminationSettings, bounds: Bounds)->f32
{
    if settings.probeSpacing > 0
    {
        return Math.max(settings.probeSpacing, 0.01)
    }

    return Math.clamp(probeFitSpacing(settings.probeCounts, bounds, 4), 0.01, 1)
}

private func probeFitSpacing(counts: [3] u32, bounds: Bounds, reserved: u32)->f32
{
    if bounds.isEmpty()
    {
        return Swag.F32.Max
    }

    let size    = bounds.size()
    let lengths: [3] f32 = [size.x, size.y, size.z]
    var spacing = 0_f32
    for axis in 3
    {
        let count = Math.clamp(counts[axis], 2, 64)
        if count <= reserved
        {
            return Swag.F32.Max
        }

        spacing = Math.max(spacing, lengths[axis] / cast(f32, count - reserved))
    }

    return spacing
}

// Largest probe lists that fit one dispatch of each stage.
internal struct ProbeDispatchLimits
{
    full:    u32 = Swag.U32.Max     // Rows of the full trace and groups of the atlas blends.
    partial: u32 = Swag.U32.Max     // Rows of the fixed-ray trace.
    listed:  u32 = Swag.U32.Max     // Probes relocated in groups of 32.
}

// The layout of the probe volume of a frame: cascades of probes around a point, the rays each
// frame traces, and how their maps are laid out in the atlases.
//
// `Shading.ProbeConstants` tells where each probe is, in the world and in the atlases. An automatic
// layout reserves extra slots so probes can keep their irradiance when they leave the active grid
// during a pan. The scheduler traces only the active grid.
//
// Each probe stores two octahedral maps with a one-texel border: its irradiance, 8 by 8 texels,
// and the mean and mean square of the distance to the nearest surface, 16 by 16 texels.
internal struct ProbeVolume
{
    counts:               [3] u32     // Active probes of each cascade along X, Y and Z.
    storageCounts:        [3] u32     // Atlas slots, including room for probes that leave the active grid.
    atlasColumns:         u32         // Tiles across each atlas; zero for one row of tiles by plane of constant Z.
    cascadeCount:         u32
    raysPerProbe:         u32
    rayBudget:            u32     // Rays a frame traces at most.
    dispatchLimits:       ProbeDispatchLimits
    spacing:              [4] f32     // Distance between neighbor probes of each cascade.
    baseSpacing:          f32         // Initial spacing of the scene before adapting to the view.
    focus:                ProbeFocus
    projection:           Matrix4x4
    geometry:             u64
    placements:           u64
    automatic:            bool
    retainScrolledProbes: bool
    level:                u32     // Number of halvings from the initial spacing of the focused grid.
    pendingLevel:         u32
    outerLevel:           u32     // Doublings of the last grid to cover distant visible surfaces.
    pendingOuter:         u32
    outerAnchor:          Vector3     // Last focus that needed the current outer spacing.
    outerDepth:           f32         // A dolly can leave the focus fixed on the same surface.
    outerRescaled:        bool        // Old cell coordinates no longer represent the same world positions.
    wideGrid:             bool        // Widen the middle grid to reach the sides of an open scene.
    compactCoverage:      bool    // Whether the refined lone grid keeps scene-wide reach.
    stableFrames:         u32
    stableOuterFrames:    u32
    origins:              [4] [3] s32     // World grid coordinate of the first probe of each cascade.
    frame:                u32             // Frames since the layout was set.
    placed:               bool            // Whether the cascade origins are already set.
}

internal impl ProbeVolume
{
    // Cascades a volume holds at most.
    const MaxCascades = 4_u32

    // Texels across the irradiance map of one probe, without its border.
    const IrradianceTexels = 8_u32

    // Texels across the distance map of one probe, without its border.
    const VisibilityTexels = 16_u32

    // Rays of each update that keep the same directions, frame after frame: relocation and
    // classification read them, so their decisions do not flicker with the random rotation of the
    // other rays, which alone feed the maps.
    const FixedRays = 32_u32

    // Rays a probe traces at most, the size of the workgroup memory the updates gather them in.
    const MaxRays = 256_u32

    // Returns whether the volume was set to another layout than `settings` asks for; a volume
    // never set always is.
    mtd const needsLayout(settings: GlobalIlluminationSettings)->bool
    {
        let wanted = sanitized(settings)
        return .cascadeCount != wanted.cascades or
               .raysPerProbe != wanted.raysPerProbe or
               .counts[0] != wanted.probeCounts[0] or
               .counts[1] != wanted.probeCounts[1] or
               .counts[2] != wanted.probeCounts[2] or
               .baseSpacing != wanted.probeSpacing or
               .retainScrolledProbes != wanted.retainScrolledProbes or
               .rayBudget != wanted.rayBudget
    }

    // Sets the layout of `settings`, clamped to its limits, and forgets the placement of every
    // cascade, so the next [[Prism.ProbeVolume.follow]] places them from scratch.
    mtd setLayout(settings: GlobalIlluminationSettings, automatic: bool = false)
    {
        let wanted = sanitized(settings)
        .counts        = wanted.probeCounts
        .storageCounts = .counts
        .atlasColumns  = 0

        // Bound the extra atlas allocation to the stock grid size. Keep a window of
        // horizontal travel on either side of the active cells and two vertical layers.
        .retainScrolledProbes = wanted.retainScrolledProbes
        if .retainScrolledProbes and .counts[0] <= 16 and .counts[1] <= 8 and .counts[2] <= 16
        {
            .storageCounts[0] *= 2
            .storageCounts[1] += 2
            .storageCounts[2] *= 2
        }

        .cascadeCount      = wanted.cascades
        .raysPerProbe      = wanted.raysPerProbe
        .rayBudget         = wanted.rayBudget
        .frame             = 0
        .placed            = false
        .focus             = {}
        .automatic         = automatic
        .baseSpacing       = wanted.probeSpacing
        .level             = 0
        .pendingLevel      = 0
        .outerLevel        = 0
        .pendingOuter      = 0
        .outerAnchor       = {}
        .outerDepth        = 0
        .outerRescaled     = false
        .wideGrid          = false
        .compactCoverage   = false
        .stableFrames      = 0
        .stableOuterFrames = 0
        for cascade in MaxCascades
        {
            .spacing[cascade] = wanted.probeSpacing * cast(f32, 1 << cascade)
            .origins[cascade] = [0, 0, 0]
        }
    }

    // Reuse a stationary measurement, but keep counting stable frames until
    // the requested scale settles. Streaming and instance motion invalidate it.
    mtd adaptView(scene: *const RayScene, projection: Matrix4x4, bounds: Bounds = {})
    {
        if .focus.width > 0 and
           .geometry == scene.revision and
           .placements == scene.instanceRevision and
           Memory.compare(ref .projection, ref projection, #sizeof(Matrix4x4)) == 0
        {
            // A copy: `adapt` stores its focus into `.focus`, which a borrow of it would alias.
            let focus = .focus
            .adapt(focus, not scene.lightWeights.isEmpty(), bounds)
            return
        }

        .geometry   = scene.revision
        .placements = scene.instanceRevision
        .projection = projection
        .adapt(ProbeFocus.measure(scene, projection), not scene.lightWeights.isEmpty(), bounds)
    }

    // Fit the center of the image with room for interpolation. Use discrete
    // scales and insist on a sustained change outside the current scale's
    // dead band. Keep a camera grid at the scene pitch when there are at
    // least three cascades. Expand the last grid for views wider than its footprint.
    mtd adapt(focus: ProbeFocus, hasEmitters: bool = false, bounds: Bounds = {})
    {
        .focus = focus
        .adaptFocus(focus, bounds, hasEmitters)
        if .cascadeCount >= 3
        {
            // A focused grid can end below a ceiling fixture. Keep a scene-scale
            // grid over small emitters. When the focus pitch drops to a quarter
            // of the scene pitch, avoid an eightfold jump to the camera grid.
            .spacing[1] = .baseSpacing == 1 or hasEmitters or .level >= 2 ? .baseSpacing : 2 * .baseSpacing

            // At the one-meter cap the camera and focus grids can have identical
            // footprints. Bridge the gap to the four-meter grid in wide scenes.
            .wideGrid = false
            if not hasEmitters and
               .baseSpacing == 1 and
               not bounds.isEmpty() and
               .counts[0] > 4 and
               .counts[2] > 4
            {
                let size = bounds.size()

                // In a compact room both meter grids can land on the same
                // surfaces and lose the same probes. Separate them until the
                // view tightens. Keep the finer grid over flat terrain and in corridors.
                let wideX     = size.x > cast(f32, .counts[0] - 4) * .baseSpacing
                let wideZ     = size.z > cast(f32, .counts[2] - 4) * .baseSpacing
                let duplicate = not wideX and not wideZ and .level == 0
                .wideGrid = size.y > .baseSpacing and ((wideX and wideZ) or duplicate)
                if .wideGrid
                {
                    .spacing[1] = 1.5 * .baseSpacing
                }
            }
        }
    }

    private mtd adaptFocus(focus: ProbeFocus, bounds: Bounds, hasEmitters: bool)
    {
        if focus.width <= 0 or .counts[0] <= 4
        {
            .stableFrames      = 0
            .stableOuterFrames = 0
            return
        }

        let vertical = focus.height / cast(f32, Math.max(.counts[1], 3) - 2)
        let wanted   = Math.max(Math.max(0.01, vertical), focus.width * 0.6 / cast(f32, .counts[0] - 4))
        // A single grid in a compact scene cannot hand the walls outside a
        // narrowed view to a coarser cascade. Keep the existing focused
        // sampling around small mesh emitters.
        if not hasEmitters and .fitsSingleGrid(bounds)
        {
            let tighter = Math.max(probeFitSpacing(.counts, bounds, 3), 0.01)
            let level   = wanted <= tighter * (.level == 0 ? 1 : 1.6) ? 1_u32 : 0
            if .settled(level, ref .pendingLevel, ref .stableFrames)
            {
                .level           = level
                .compactCoverage = level != 0
                .spacing[0]      = .compactCoverage ? tighter : .baseSpacing
            }

            return
        }

        var level    = .level
        var pitch    = .spacing[0]

        // Refine only when the smaller grid can still cover the measured
        // receiver span. Otherwise a slight change in framing shrinks the
        // grid and throws away converged light on the same visible surface.
        while pitch > 0.01 and wanted <= Math.max(pitch * 0.5, 0.01)
        {
            level += 1
            pitch *= 0.5
        }

        while level and wanted > pitch * 1.6
        {
            level -= 1
            pitch *= 2
        }

        // A fluctuating far hit must not postpone refinement of the near grid.
        if .settled(level, ref .pendingLevel, ref .stableFrames)
        {
            .level           = level
            .compactCoverage = false
            .spacing[0]      = Math.max(0.01, .baseSpacing / cast(f32, 1 << level))
        }

        if .cascadeCount >= 3 and .counts[2] > 4
        {
            // A narrow street can put the median on a nearby wall. Reserve the
            // measured reach beyond it even when the near grid tightens.
            let last     = .cascadeCount - 1
            let cells    = cast(f32, Math.min(.counts[0], .counts[2]) - 4)
            let depth    = focus.depth + focus.farOffset.length()
            let span     = Math.max(focus.width, depth) / cells
            let required = Math.max(span, vertical)
            var outer    = .outerLevel
            var coarse   = .spacing[last]
            while outer < 16 and required > coarse
            {
                outer  += 1
                coarse *= 2
            }

            while outer and required < coarse * 0.4
            {
                outer  -= 1
                coarse *= 0.5
            }

            // Hold one step of reach through turns while the last wide view
            // remains within half a grid. Never hold a distant landscape's
            // spacing through a multi-step move into a small room.
            if outer + 1 == .outerLevel
            {
                let radius = .spacing[last] * cells * 0.5
                if Math.abs(focus.depth - .outerDepth) < radius and
                   (focus.center - .outerAnchor).lengthSquared() < radius * radius
                {
                    .stableOuterFrames = 0
                    return
                }
            }

            if .settled(outer, ref .pendingOuter, ref .stableOuterFrames)
            {
                .outerRescaled = .outerRescaled or outer != .outerLevel
                .outerAnchor   = focus.center
                .outerDepth    = focus.depth
                .outerLevel    = outer
                .spacing[last] = .baseSpacing * cast(f32, 1 << (last + outer))
            }
        }
    }

    private mtd const fitsSingleGrid(bounds: Bounds)->bool
    {
        return .automatic and .cascadeCount == 1 and
               probeFitSpacing(.counts, bounds, 4) <= .baseSpacing
    }

    private mtd settled(level: u32, pending, frames: *u32)->bool
    {
        if level != deref pending
        {
            deref pending = level
            deref frames  = 0
        }

        if .placed and deref frames < 5
        {
            deref frames += 1
            return false
        }

        return true
    }

    // Pins each axis that can cover `bounds`. A refined lone grid may use all of its full cells.
    // Other axes follow the nearest point of the scene to `eye` in whole cells with hysteresis.
    #[Swag.Discardable]
    mtd follow(eye: Vector3, bounds: Bounds = {})->u32
    {
        var result               = 0_u32
        let bounded              = not bounds.isEmpty()
        let boundsMargin         = .compactCoverage ? 0 : 1_s32
        let low:         [3] f32 = [bounds.min.x, bounds.min.y, bounds.min.z]
        let high:        [3] f32 = [bounds.max.x, bounds.max.y, bounds.max.z]
        let receiver:    [3] f32 = [.focus.center.x, .focus.center.y, .focus.center.z]
        let far                  = .focus.center + .focus.farOffset
        let farReceiver: [3] f32 = [far.x, far.y, far.z]
        for cascade in .cascadeCount
        {
            let spacing = .spacing[cascade]
            let outer   = .cascadeCount >= 3 and cascade + 1 == .cascadeCount and (.automatic or .focus.width > 0)
            var target  = .focus.width > 0 and cascade == 0 ? .focus.center : eye
            if outer and .focus.width > 0
            {
                target = (eye + far) * 0.5
            }

            let point: [3] f32 = [target.x, target.y, target.z]
            for axis in 3
            {
                var focus = bounded ? Math.clamp(point[axis], low[axis], high[axis]) : point[axis]
                if cascade == 1 and .wideGrid and .focus.width > 0
                {
                    // Shift toward distant receivers if they would fall outside
                    // the grid centered at the median. Keep cells around the eye.
                    let reach = cast(f32, Math.max(.counts[axis] / 2, 2) - 2) * spacing
                    let receiverCenter = Math.clamp(receiver[axis], farReceiver[axis] - reach, farReceiver[axis] + reach)
                    focus = Math.clamp(receiverCenter, focus - reach, focus + reach)
                }

                // Ray intersections can place a receiver a few ulps below a cell edge.
                // Let that small error cross the edge so it cannot shift the whole grid.
                let center = focus / spacing + 0.00001

                // Two probes have a single interpolation cell. Place it around the focus.
                let half     = .counts[axis] == 2 ? 0 : cast(s32, .counts[axis] / 2)
                let previous = .origins[cascade][axis]
                var origin   = Math.floorS32(center) - half
                if .placed
                {
                    origin = Math.clamp(previous, Math.floorS32(center - 0.25) - half, Math.floorS32(center + 0.25) - half)
                }

                // Slide only when the eye or the distant receivers approach
                // the edge. A turn must not drag the grid with the view.
                if outer and axis != 1 and .counts[axis] > 4
                {
                    let camera = axis == 0 ? eye.x : eye.z
                    let end    = .focus.width > 0 ? farReceiver[axis] : camera
                    let cells  = cast(s32, .counts[axis]) - 1
                    let upper  = Math.ceilS32(Math.max(camera, end) / spacing - 0.00001)
                    let lower  = Math.floorS32(Math.min(camera, end) / spacing + 0.00001)

                    // Reserve the same two cells per side as the spacing fit.
                    let margin = Math.clamp((cells - (upper - lower)) / 2, 0, 2)
                    let first  = upper - cells + margin
                    let last   = lower - margin
                    if first <= last
                    {
                        // Keep space behind the camera for the next turn.
                        let initial = Math.floorS32(camera / spacing + 0.00001) - half
                        origin = Math.clamp(.placed and not .outerRescaled ? previous : initial, first, last)
                    }
                }

                if bounded
                {
                    let first = Math.ceilS32(high[axis] / spacing) - cast(s32, .counts[axis]) + 1 + boundsMargin
                    let last  = Math.floorS32(low[axis] / spacing) - boundsMargin
                    if first <= last
                    {
                        origin = first + (last - first) / 2
                    }
                }

                result = Math.max(result, cast(u32, Math.abs(origin - previous)))
                .origins[cascade][axis] = origin
            }
        }

        .placed        = true
        .outerRescaled = false
        return result
    }

    // Returns the probes of one cascade.
    mtd const probesPerCascade()->u32 => .counts[0] * .counts[1] * .counts[2]

    // Returns the probes of every cascade.
    mtd const probeCount()->u32 => .probesPerCascade() * .cascadeCount

    // Returns the atlas slots across all cascades, including probes outside the active grids.
    mtd const storageCount()->u32 => .storageCounts[0] * .storageCounts[1] * .storageCounts[2] * .cascadeCount

    // Returns the tiles across and down each atlas.
    mtd const atlasTiles()->struct { columns: u32, rows: u32 }
    {
        let columns = .atlasColumns ? .atlasColumns : Math.max(.storageCounts[0] * .storageCounts[1], 1)
        return {columns, (.storageCount() + columns - 1) / columns}
    }

    // Lays out the tiles so that no atlas exceeds `limit` texels a side, and returns whether one layout fits.
    mtd fitAtlases(limit: u32)->bool
    {
        .atlasColumns = 0
        for _ in 2
        {
            let irradiance = .atlasSize(IrradianceTexels)
            let visibility = .atlasSize(VisibilityTexels)
            if Math.max(irradiance.width, irradiance.height) <= limit and Math.max(visibility.width, visibility.height) <= limit
            {
                return true
            }

            // The distance maps have the widest tiles, and the rows of the irradiance hold the most texels: fill the width.
            .atlasColumns = Math.max(limit / (VisibilityTexels + 2), 1)
        }

        .atlasColumns = 0
        return false
    }

    // Returns the atlas allocation. Below the bordered irradiance maps, one unfiltered
    // map holds direct history. Two bordered maps separate local light and directional sky.
    mtd const atlasSize(texels: u32)->struct { width: u32, height: u32 }
    {
        let tiles       = .atlasTiles()
        let historyRows = texels == IrradianceTexels ? 3 * IrradianceTexels + 4 : 0
        return {tiles.columns * (texels + 2), tiles.rows * (texels + 2 + historyRows)}
    }

    // Returns the ray results a frame stores at most: the budget, unless every probe tracing
    // every ray takes fewer.
    mtd const rayCapacity()->u32 => Math.min(.rayBudget, .probeCount() * .raysPerProbe)

    // Returns how many probes of the grid lay in the one of `cascades`, the layout of an earlier frame.
    mtd const keptProbes(cascades: [4] Shading.ProbeCascade)->u32
    {
        var result = 0_u32
        for cascade in .cascadeCount
        {
            let before = cascades[cascade]
            if before.spacing != .spacing[cascade]
            {
                continue
            }

            var kept = 1_u32
            for axis in 3
            {
                let shift = Math.abs(cast(s64, .origins[cascade][axis]) - cast(s64, before.origin[axis]))
                kept *= cast(u32, Math.max(cast(s64, .counts[axis]) - shift, 0))
            }

            result += kept
        }

        return result
    }

    // Fills the layout part of `result`: counts, the rays of the frame `frame` and the rotation
    // of its random rays, the atlas scales, and the parameters of `settings`.
    mtd const fillConstants(result: *Shading.ProbeConstants, settings: GlobalIlluminationSettings, frame: u32)
    {
        let irradiance = .atlasSize(IrradianceTexels)
        let visibility = .atlasSize(VisibilityTexels)
        result.counts = [.counts[0], .counts[1], .counts[2], .cascadeCount]
        let slots = .storageCounts[0] * .storageCounts[1] * .storageCounts[2]
        result.storage    = [.storageCounts[0], .storageCounts[1], .storageCounts[2], slots]
        let tiles = .atlasTiles()
        result.tiles      = [tiles.columns, tiles.rows, cast #bit (u32, 1.0_f32 / tiles.columns), 0]
        result.rays       = [.raysPerProbe, FixedRays, .rayBudget, frame]
        result.atlasScale = [1.0 / irradiance.width, 1.0 / irradiance.height, 1.0 / visibility.width, 1.0 / visibility.height]
        result.params     = [Math.clamp(settings.hysteresis, 0, 0.9999), settings.bias, settings.intensity, 0]

        let rotation = rayRotation(frame).toMatrix4x4()
        for row in 3
        {
            // The matrix maps row vectors; the shader dots each of its rows with a column vector.
            result.rotation[row] = [rotation.m[0, row], rotation.m[1, row], rotation.m[2, row], 0]
        }

        for cascade in MaxCascades
        {
            var scale = cascade == 0 ? .level : (cascade + 1 == .cascadeCount ? .outerLevel : 0)
            if cascade == 1 and .wideGrid
            {
                scale = 2
            }
            else if cascade == 1 and .cascadeCount >= 3 and .spacing[1] == .baseSpacing
            {
                scale = 1
            }

            let first = .origins[cascade]
            let into  = ref result.cascades[cascade]
            into.origin         = [first[0], first[1], first[2], into.origin.w]
            into.spacing        = .spacing[cascade]
            into.inverseSpacing = 1 / Math.max(.spacing[cascade], 1e-6)
            into.scaleKey       = scale << 24
            into.baseSpacing    = .baseSpacing
        }
    }

    // Returns the rotation of the rays of update `frame`: a rotation drawn uniformly from a
    // sequence that depends only on `frame`, so that successive updates sample other directions.
    func rayRotation(frame: u32)->Quaternion
    {
        // Three numbers of a hash of the frame, then Shoemake's uniform random rotation.
        let seed = frame * #wrap 3
        let u1   = Shading.unitOf(Shading.mixBits(seed))
        let u2   = Shading.unitOf(Shading.mixBits(seed + #wrap 1)) * Math.ConstF32.TwoPi
        let u3   = Shading.unitOf(Shading.mixBits(seed + #wrap 2)) * Math.ConstF32.TwoPi
        let a    = Math.sqrt(1 - u1)
        let b    = Math.sqrt(u1)
        return {a * Math.sin(u2), a * Math.cos(u2), b * Math.sin(u3), b * Math.cos(u3)}
    }
}

// Returns `settings` with every value within its limits.
private func sanitized(settings: GlobalIlluminationSettings)->GlobalIlluminationSettings
{
    var result = settings
    result.cascades     = Math.clamp(settings.cascades, 1, ProbeVolume.MaxCascades)
    result.raysPerProbe = Math.clamp((settings.raysPerProbe / 32) * 32, 64, ProbeVolume.MaxRays)
    result.rayBudget    = Math.max(settings.rayBudget, result.raysPerProbe)
    result.probeSpacing = sceneProbeSpacing(settings, {})
    for axis in 3
    {
        result.probeCounts[axis] = Math.clamp(settings.probeCounts[axis], 2, 64)
    }

    return result
}
