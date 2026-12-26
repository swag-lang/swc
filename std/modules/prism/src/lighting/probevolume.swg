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

    if bounds.isEmpty()
    {
        return 1
    }

    let size    = bounds.size()
    let lengths: [3] f32 = [size.x, size.y, size.z]
    var spacing = 0_f32
    for axis in 3
    {
        let count = Math.clamp(settings.probeCounts[axis], 2, 64)
        if count <= 4
        {
            return 1
        }

        spacing = Math.max(spacing, lengths[axis] / cast(f32, count - 4))
    }

    return Math.clamp(spacing, 0.01, 1)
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
// A probe is named by its index: the probes of cascade zero first, each cascade X fastest, then Y,
// then Z, in storage order. Storage order wraps around the world grid: the probe at world grid
// coordinate `g` of a cascade is stored at `g` modulo the atlas counts. An automatic layout
// reserves extra slots so probes can keep their irradiance when they leave the active grid
// during a pan. The scheduler traces only the active grid.
//
// Each probe stores two octahedral maps with a one-texel border: its irradiance, 8 by 8 texels,
// and the mean and mean square of the distance to the nearest surface, 16 by 16 texels. Probe `i`
// has the tile at column `i % (countX * countY)` and row `i / (countX * countY)` of each atlas:
// one row of tiles per plane of constant Z, cascade after cascade.
internal struct ProbeVolume
{
    counts:               [3] u32     // Active probes of each cascade along X, Y and Z.
    storageCounts:        [3] u32     // Atlas slots, including room for probes that leave the active grid.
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

    // How far beyond its noise the last update of a probe lies, in multiples of it, from which
    // the schedule updates the probe before the others in turn: ProbeChangePriority of
    // `shaders/probeschedule.swg`.
    const ChangePriority = Shading.ChangePriority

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
        .adaptFocus(focus)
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

    private mtd adaptFocus(focus: ProbeFocus)
    {
        if focus.width <= 0 or .counts[0] <= 4
        {
            .stableFrames      = 0
            .stableOuterFrames = 0
            return
        }

        let vertical = focus.height / cast(f32, Math.max(.counts[1], 3) - 2)
        let wanted   = Math.max(Math.max(0.01, vertical), focus.width * 0.6 / cast(f32, .counts[0] - 4))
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
            .level      = level
            .spacing[0] = Math.max(0.01, .baseSpacing / cast(f32, 1 << level))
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

    // Pins each axis that can cover `bounds` with a full interpolation cell on both ends.
    // Other axes follow the nearest point of the scene to `eye` in whole cells with hysteresis.
    #[Swag.Discardable]
    mtd follow(eye: Vector3, bounds: Bounds = {})->u32
    {
        var result               = 0_u32
        let bounded              = not bounds.isEmpty()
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
                    let first = Math.ceilS32(high[axis] / spacing) - cast(s32, .counts[axis]) + 2
                    let last  = Math.floorS32(low[axis] / spacing) - 1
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

    // Returns the cascade of probe `index`.
    mtd const cascadeOf(index: u32)->u32 => index / .probesPerCascade()

    // Returns the storage coordinate of probe `index` in its cascade.
    mtd const storageOf(index: u32)->[3] u32
    {
        let local = index % .probesPerCascade()
        return [local % .counts[0], (local / .counts[0]) % .counts[1], local / (.counts[0] * .counts[1])]
    }

    // Returns the index of the probe of `cascade` at storage coordinate `storage`.
    mtd const indexOf(cascade: u32, storage: [3] u32)->u32
    {
        return cascade * .probesPerCascade() + storage[0] + .counts[0] * (storage[1] + .counts[1] * storage[2])
    }

    // Returns the world grid coordinate of probe `index`: its position over the spacing of its cascade.
    mtd const gridOf(index: u32)->[3] s32
    {
        let cascade = .cascadeOf(index)
        let storage = .storageOf(index)
        var result: [3] s32
        for axis in 3
        {
            let count  = cast(s32, .counts[axis])
            let origin = .origins[cascade][axis]
            result[axis] = origin + wrap(cast(s32, storage[axis]) - origin, count)
        }

        return result
    }

    // Returns the index of the probe of `cascade` at world grid coordinate `grid`, or
    // `Swag.U32.Max` when the cascade does not hold that probe now.
    mtd const indexAt(cascade: u32, grid: [3] s32)->u32
    {
        var storage: [3] u32
        for axis in 3
        {
            let offset = grid[axis] - .origins[cascade][axis]
            if offset < 0 or offset >= cast(s32, .counts[axis])
            {
                return Swag.U32.Max
            }

            storage[axis] = cast(u32, wrap(grid[axis], cast(s32, .counts[axis])))
        }

        return .indexOf(cascade, storage)
    }

    // Returns the world position of probe `index`, before relocation.
    mtd const position(index: u32)->Vector3
    {
        let grid    = .gridOf(index)
        let spacing = .spacing[.cascadeOf(index)]
        return {cast(f32, grid[0]) * spacing, cast(f32, grid[1]) * spacing, cast(f32, grid[2]) * spacing}
    }

    // Returns the tiles across and down each atlas.
    mtd const atlasTiles()->{ columns: u32, rows: u32 }
    {
        return {.storageCounts[0] * .storageCounts[1], .storageCounts[2] * .cascadeCount}
    }

    // Returns the atlas allocation. Below the bordered irradiance maps, one unfiltered
    // map holds direct history. Two bordered maps separate local light and directional sky.
    mtd const atlasSize(texels: u32)->{ width: u32, height: u32 }
    {
        let tiles       = .atlasTiles()
        let historyRows = texels == IrradianceTexels ? 3 * IrradianceTexels + 4 : 0
        return {tiles.columns * (texels + 2), tiles.rows * (texels + 2 + historyRows)}
    }

    // Returns the first texel of the interior of the tile of probe `index`, in an atlas of tiles
    // of `texels` texels plus their border.
    mtd const tileOrigin(index: u32, texels: u32)->{ x: u32, y: u32 }
    {
        let columns = .storageCounts[0] * .storageCounts[1]
        return {(index % columns) * (texels + 2) + 1, (index / columns) * (texels + 2) + 1}
    }

    // Returns the ray results a frame stores at most: the budget, unless every probe tracing
    // every ray takes fewer.
    mtd const rayCapacity()->u32 => Math.min(.rayBudget, .probeCount() * .raysPerProbe)

    // Returns the probes a frame updates, in the order of the schedule pass of
    // `shaders/probeschedule.swg`, from what it reads of every probe and from `cursors`, the
    // first probe of each sweep; the GPU pass lists the same probes, in another order within each
    // list.
    //
    // Three sweeps walk the probes in turn, each from its own cursor: the fresh probes, which
    // entered the volume or never got blended there; the probes whose last update lay at least
    // [[Prism.ProbeVolume.ChangePriority]] times beyond its noise; every other probe. An inactive
    // probe costs the [[Prism.ProbeVolume.FixedRays]] of its trace, any other the rays per probe.
    // The first probe excluded by the remaining budget or a dispatch limit ends the schedule
    // and becomes the cursor of its sweep.
    mtd const scheduled(probes: [..] const ProbeStatus, cursors: [3] u32)->ProbeBatch
    {
        var result: #returntype
        result.cursors = cursors
        var left = .rayBudget
        for sweep in 3
        {
            let cursor = cursors[sweep] % cast(u32, probes.count)
            for rank in cast(u32, probes.count)
            {
                let probe = (cursor + rank) % cast(u32, probes.count)
                let place = probes[probe].sweep()
                if place.sweep != sweep
                {
                    continue
                }

                let cost = place.fixedOnly ? FixedRays : .raysPerProbe
                let room = place.fixedOnly ? result.partial.count < .dispatchLimits.partial : result.full.count < .dispatchLimits.full
                if cost > left or
                   not room or
                   result.full.count + result.partial.count >= .dispatchLimits.listed
                {
                    result.cursors[sweep] = probe
                    return result
                }

                left -= cost
                if place.fixedOnly
                {
                    result.partial.add(probe)
                }
                else
                {
                    result.full.add(probe)
                }
            }
        }

        return result
    }

    // Returns how many probes of the grid lay in the one of `cascades`, the layout of an earlier frame.
    mtd const keptProbes(cascades: [32] u32)->u32
    {
        var result = 0_u32
        for cascade in .cascadeCount
        {
            let base = cascade * 8
            if cascades[base + 4] != cast #bit (u32, .spacing[cascade])
            {
                continue
            }

            var kept = 1_u32
            for axis in 3
            {
                let shift = Math.abs(cast(s64, .origins[cascade][axis]) - cast(s64, cast #bit (s32, cascades[base + axis])))
                kept *= cast(u32, Math.max(cast(s64, .counts[axis]) - shift, 0))
            }

            result += kept
        }

        return result
    }

    // Fills the layout part of `result`: counts, the rays of the frame `frame` and the rotation
    // of its random rays, the atlas scales, and the parameters of `settings`.
    mtd const fillConstants(result: *GpuProbeVolume, settings: GlobalIlluminationSettings, frame: u32)
    {
        let irradiance = .atlasSize(IrradianceTexels)
        let visibility = .atlasSize(VisibilityTexels)
        result.counts = [.counts[0], .counts[1], .counts[2], .cascadeCount]
        let slots = .storageCounts[0] * .storageCounts[1] * .storageCounts[2]
        result.storage    = [.storageCounts[0], .storageCounts[1], .storageCounts[2], slots]
        result.rays       = [.raysPerProbe, FixedRays, .rayBudget, frame]
        result.atlasScale = [1.0 / irradiance.width, 1.0 / irradiance.height, 1.0 / visibility.width, 1.0 / visibility.height]
        result.params     = [Math.clamp(settings.hysteresis, 0, 0.9999), settings.bias, settings.intensity, 0]

        let rotation = rayRotation(frame).toMatrix4x4()
        for row in 3
        {
            for column in 3
            {
                // The matrix maps row vectors; the shader dots each of its rows with a column vector.
                result.rotation[row * 4 + column] = rotation.m[column, row]
            }
        }

        for cascade in MaxCascades
        {
            let base = cascade * 8
            for axis in 3
            {
                result.cascades[base + axis] = cast #bit (u32, .origins[cascade][axis])
            }

            result.cascades[base + 4] = cast #bit (u32, .spacing[cascade])
            result.cascades[base + 5] = cast #bit (u32, 1 / Math.max(.spacing[cascade], 1e-6))
            var scale = cascade == 0 ? .level : (cascade + 1 == .cascadeCount ? .outerLevel : 0)
            if cascade == 1 and .wideGrid
            {
                scale = 2
            }
            else if cascade == 1 and .cascadeCount >= 3 and .spacing[1] == .baseSpacing
            {
                scale = 1
            }

            result.cascades[base + 6] = scale << 24
            result.cascades[base + 7] = cast #bit (u32, .baseSpacing)
        }
    }

    // Returns the direction of ray `ray` of an update of `raysPerProbe` rays, turned by `rotation`
    // unless the ray is one of the [[Prism.ProbeVolume.FixedRays]].
    func rayDirection(ray, raysPerProbe: u32, rotation: Quaternion)->Vector3
    {
        if ray < FixedRays
        {
            return sphericalFibonacci(ray, FixedRays)
        }

        return rotation.rotate(sphericalFibonacci(ray - FixedRays, raysPerProbe - FixedRays))
    }

    // Returns the rotation of the rays of update `frame`: a rotation drawn uniformly from a
    // sequence that depends only on `frame`, so that successive updates sample other directions.
    func rayRotation(frame: u32)->Quaternion
    {
        // Three numbers of a hash of the frame, then Shoemake's uniform random rotation.
        let seed = frame * #wrap 3
        let u1   = hashUnit(seed)
        let u2   = hashUnit(seed + #wrap 1) * Math.ConstF32.TwoPi
        let u3   = hashUnit(seed + #wrap 2) * Math.ConstF32.TwoPi
        let a    = Math.sqrt(1 - u1)
        let b    = Math.sqrt(u1)
        return {a * Math.sin(u2), a * Math.cos(u2), b * Math.sin(u3), b * Math.cos(u3)}
    }
}

// The constants the probe shaders read, as texels of four 32-bit words: the layout stated at the
// top of `shaders/probes.swg`.
internal struct GpuProbeVolume
{
    counts:     [4] u32      // Probes along X, Y, Z, then cascades.
    rays:       [4] u32      // Rays per probe, fixed rays, ray budget, frame.
    atlases:    [4] u32      // Irradiance atlas, distance atlas, sampler, probe data: descriptors.
    atlasScale: [4] f32      // One over the size of the irradiance atlas, then of the distance atlas.
    params:     [4] f32      // Hysteresis per frame, bias over spacing, intensity, bits of the frame of the last lighting edit.
    rotation:   [12] f32     // Rows of the rotation of the rays, three words and one unused each.
    cascades:   [32] u32     // Per cascade: grid coordinate of its first probe, then spacing and its inverse.
    schedule:   [4] u32      // Schedule descriptor, last occluder edit, skip probe emitter sampling (direct mesh pass or no emitters), sheet cache active.
    storage:    [4] u32      // Atlas slots along X, Y, Z, then slots per cascade.
}

#assert(#sizeof(GpuProbeVolume) == 18 * 16)

// The state of one probe, as the relocation pass decides it.
internal enum ProbeState
{
    Fresh        // Never updated at its grid coordinate: it gives no light.
    Active       // Traced and read.
    Inactive     // Traces fixed rays only, for classification.
    Pending      // Needs a full ray set at its current origin before shading may read it.
}

// What the schedule reads of a probe: see [[Prism.ProbeVolume.scheduled]].
internal struct ProbeStatus
{
    current: bool     // Traced at its current grid coordinate.
    state:   ProbeState
    updates: u32     // Updates since it became active at its current grid coordinate; zero unless active.
    excess:  f32     // How far its last irradiance update lay beyond its noise, in multiples of it.
}

internal impl ProbeStatus
{
    // Returns the sweep of the schedule that lists the probe, and whether it traces its fixed
    // rays only.
    mtd const sweep()->{ sweep: u32, fixedOnly: bool }
    {
        if not .current
        {
            return {0, false}
        }

        if .state == .Inactive
        {
            return {2, true}
        }

        if .updates == 0
        {
            return {0, false}
        }

        return {.excess >= ProbeVolume.ChangePriority ? 1 : 2, false}
    }
}

// The probes one frame updates: see [[Prism.ProbeVolume.scheduled]].
internal struct ProbeBatch
{
    full:    Array!{u32}     // Probes that trace every ray.
    partial: Array!{u32}     // Inactive probes that trace their fixed rays only.
    cursors: [3] u32         // First probe of each sweep for the next frame.
}

// What the fixed rays of a probe found, as relocation and classification read it.
internal struct ProbeSurroundings
{
    backfaces:        u32                    // Rays that hit the back of a one-sided surface.
    rays:             u32                    // Rays traced.
    nearestFront:     f32 = Swag.F32.Max     // Distance to the nearest front face.
    nearestFrontRay:  Vector3                // Direction of that hit.
    nearestBack:      f32 = Swag.F32.Max     // Distance to the nearest back face.
    nearestBackRay:   Vector3                // Direction of that hit.
    farthestFront:    f32                    // Distance to the farthest front face, for leaving a corner.
    farthestFrontRay: Vector3
    nearCell:         bool     // Whether a hit falls in the cell of the probe: within the spacing along every axis.
}

internal impl ProbeSurroundings
{
    // Fraction of backface hits beyond which a probe is inside geometry.
    const BackfaceFraction = Shading.BackfaceFraction

    // Distance to a front face below which a probe moves away from it, as a fraction of the spacing.
    const MinFrontDistance = Shading.MinFrontDistance

    // Returns the relocation offset that follows `offset` for a probe spaced `spacing` from its
    // neighbors, after the rule of Majercik et al. 2021: a probe inside geometry crosses its
    // nearest back face; one too near a front face moves away from it, toward the farthest one;
    // the offset never leaves the probe's half cell.
    mtd const relocated(offset: Vector3, spacing: f32)->Vector3
    {
        var result = offset
        if .rays and
           cast(f32, .backfaces) > BackfaceFraction * cast(f32, .rays) and
           .nearestBack < Swag.F32.Max
        {
            result += .nearestBackRay * (.nearestBack + 0.1 * spacing)
        }
        else if .nearestFront < MinFrontDistance * spacing and .farthestFront > .nearestFront
        {
            // Move toward the farthest front face, away from the nearest, by what keeps the
            // nearest at the minimum distance.
            let step = Math.min(MinFrontDistance * spacing - .nearestFront, MinFrontDistance * spacing)
            result += (.farthestFrontRay - .nearestFrontRay).normalizedOrZero() * step
        }

        // Half a cell, so a probe never passes its neighbors.
        let limit = 0.45 * spacing
        return {Math.clamp(result.x, -limit, limit), Math.clamp(result.y, -limit, limit), Math.clamp(result.z, -limit, limit)}
    }

    // Returns the state of a probe with these surroundings: inactive when stuck inside geometry
    // or when no surface lies in its cell, active otherwise.
    mtd const classified()->ProbeState
    {
        if .rays and cast(f32, .backfaces) > BackfaceFraction * cast(f32, .rays)
        {
            return .Inactive
        }

        return .nearCell ? .Active : .Inactive
    }
}

// Returns `value` modulo `count`, from zero to `count - 1` whatever the sign of `value`.
internal func wrap(value, count: s32)->s32
{
    let result = value % count
    return result < 0 ? result + count : result
}

// Returns point `index` of `count` points spread evenly over the unit sphere, along a spherical
// Fibonacci spiral.
internal func sphericalFibonacci(index, count: u32)->Vector3
{
    const GoldenFraction = 0.6180339887498949
    let phi      = Math.ConstF32.TwoPi * Math.fract((cast(f32, index) + 0.5) * cast(f32, GoldenFraction))
    let cosTheta = 1 - (2 * cast(f32, index) + 1) / cast(f32, count)
    let sinTheta = Math.sqrt(Math.clamp(1 - cosTheta * cosTheta, 0, 1))
    return {Math.cos(phi) * sinTheta, Math.sin(phi) * sinTheta, cosTheta}
}

// Returns the octahedral coordinates of the unit direction `direction`, each from -1 to 1.
//
// The upper hemisphere fills the inner diamond, the lower one folds over its edges into the
// corners, as the probe maps of Cigolle et al. 2014 lay out the sphere.
internal func octahedralEncode(direction: Vector3)->Vector2
{
    let sum = Math.abs(direction.x) + Math.abs(direction.y) + Math.abs(direction.z)
    var p   = Vector2{direction.x / sum, direction.y / sum}
    if direction.z < 0
    {
        p = {(1 - Math.abs(p.y)) * signOf(p.x), (1 - Math.abs(p.x)) * signOf(p.y)}
    }

    return p
}

// Returns the unit direction of octahedral coordinates `p`, each from -1 to 1.
internal func octahedralDecode(p: Vector2)->Vector3
{
    var result = Vector3{p.x, p.y, 1 - Math.abs(p.x) - Math.abs(p.y)}
    if result.z < 0
    {
        let x = result.x
        result.x = (1 - Math.abs(result.y)) * signOf(x)
        result.y = (1 - Math.abs(x)) * signOf(result.y)
    }

    return result.normalized()
}

// Returns the octahedral coordinates of the center of texel `x`, `y` of a map of `texels` texels
// across, without its border.
internal func octahedralTexelCenter(x, y, texels: u32)->Vector2
{
    return {(cast(f32, x) + 0.5) / texels * 2 - 1, (cast(f32, y) + 0.5) / texels * 2 - 1}
}

// Returns the interior texel that the border texel `x`, `y` of a map of `texels` texels across
// repeats, both counted from the first interior texel, so the border is the range -1 and `texels`.
//
// Bilinear filtering across the edge of an octahedral map then reads the texels the sphere puts
// there: an edge of the square folds onto itself, mirrored, and a corner onto the opposite one.
internal func octahedralBorderSource(x, y: s32, texels: u32)->{ x: s32, y: s32 }
{
    let last = cast(s32, texels) - 1
    let outX = x < 0 or x > last
    let outY = y < 0 or y > last
    if outX and outY
    {
        return {x < 0 ? last : 0, y < 0 ? last : 0}
    }

    if outX
    {
        return {x < 0 ? 0 : last, last - y}
    }

    if outY
    {
        return {last - x, y < 0 ? 0 : last}
    }

    return {x, y}
}

// Returns one or minus one, the sign of `value`, one for zero.
private func signOf(value: f32)->f32 => value >= 0 ? 1 : -1

// Returns a number from zero to below one, hashed from `value`.
private func hashUnit(value: u32)->f32
{
    // The integer hash of Chris Wellons' `lowbias32`.
    var x = value
    x ^= x >> 16
    x *= #wrap 0x7FEB352D
    x ^= x >> 15
    x *= #wrap 0x846CA68B
    x ^= x >> 16
    return cast(f32, x >> 8) / cast(f32, 1 << 24)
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
