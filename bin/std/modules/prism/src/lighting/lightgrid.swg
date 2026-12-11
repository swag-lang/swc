#global public

using Core, Core.Math

// The camera a [[Prism.LightGrid]] is built for.
//
// The grid divides the view frustum of a perspective `projection` into clusters: tiles of the
// `width` by `height` pixel viewport, by slices of view depth spaced logarithmically from
// `nearPlane` to `farPlane`.
struct LightView
{
    public
    {
        view:       Matrix4x4                       // World to camera space, for row vectors; the camera looks along -Z.
        projection: Matrix4x4                       // Perspective projection of the camera.
        nearPlane:  f32 = 0.1                       // Distance of the near clip plane, positive.
        farPlane:   f32 = 100                       // Distance of the far clip plane, beyond `nearPlane`.
        width:      u32 = 1                         // Viewport width in pixels.
        height:     u32 = 1                         // Viewport height in pixels.
        exposure:   f32 = 1                         // Exposure scale of the frame, which sets how far a light counts.
    }
}

// Constants of the `Lights` uniform block of [[Prism.LightGrid.glslSource]], in std140 layout.
struct LightUniforms
{
    public
    {
        viewDepth:     Vector4          // Dotted with a world point and one, gives its distance along the view axis.
        clusterScale:  Vector4          // Tiles per pixel in X and Y, then the scale and bias of the slice of a log depth.
        clusterCounts: [4] u32          // Tiles across, tiles down, slices, directional lights.
        sections:      [4] u32          // First texel of the shadow views, the clusters and the light indices, then the light count.
        directional:   [16] u32         // Per directional light: light index, first shadow view, cascade count, unused.
        cascadeSplits: [16] f32         // Per directional light, four by four: the far view depth of each cascade.
        shadowAtlas:   Vector4          // One over the atlas size, the atlas size, the PCF radius in texels, unused.
    }
}

// One light as the shaders read it: four texels of four words.
internal struct GpuLight
{
    words: [16] u32
}

// One shadow view as the shaders read it: six texels of four words.
//
// The first four texels are the columns of the transform from world space to the atlas, texture
// coordinates in X and Y and depth in Z, all from zero to one. The fifth holds the rectangle of the
// view in the atlas, in texture coordinates, which filtering stays inside. The sixth holds the
// size of a texel in world units (at distance one for a perspective view), whether the view is a
// perspective, and how many texels the normal offset moves a receiver.
internal struct GpuShadowView
{
    words: [24] u32
}

// The bound of one point or spot light in view space, with the slices it touches.
internal struct LightBound
{
    center:     Vector3     // View-space X and Y, then the depth in front of the camera.
    radius:     f32
    firstSlice: u32
    lastSlice:  u32
    visible:    bool        // Whether some slice of the view may see it.
}

// What one slice job produces: the lights of each of its clusters, cluster after cluster.
internal struct LightSlice
{
    lights:  Array!{u32}         // Bound indices of the lights crossing the slice.
    pairs:   Array!{u64}         // Cluster in the slice, high bits, and light, low bits, of every hit.
    counts:  Array!{u32}         // Hits per cluster of the slice, then their prefix sums.
    indices: Array!{u32}         // GPU light indices, cluster by cluster.
}

// Assigns the punctual lights of a [[Prism.RenderWorld]] to the clusters of a view, so that a
// shader evaluates at each pixel only the lights that reach it.
//
// The view frustum is cut into [[Prism.LightGrid.TilesX]] by [[Prism.LightGrid.TilesY]] screen
// tiles and [[Prism.LightGrid.Slices]] depth slices, spaced logarithmically so that clusters keep
// a similar shape from near to far. [[Prism.LightGrid.build]] bounds every point and spot light
// by a sphere of the distance it reaches, finds the slices it crosses, then, slice by slice,
// tests it against the box of each cluster in its screen rectangle. Each cluster ends with a range
// of a flat list of light indices. Directional lights reach every cluster and are listed apart,
// up to [[Prism.LightGrid.MaxDirectionalLights]].
//
// The build runs as jobs of a [[Core.Threading.TaskGraph]] once there are enough lights to pay
// for them: bounding in chunks of lights, then one job per slice, each writing only its own
// lists, then a join into the upload order. The result does not depend on the scheduling.
//
// [[Prism.LightGrid.upload]] copies the lights, the shadow views, the cluster table and the index
// list into one `Texels` buffer of the device; shaders read it through
// [[Prism.LightGrid.glslSource]]. On OpenGL 3.3 the buffer is a buffer texture; a backend with
// storage buffers and compute shaders builds the same lists on the GPU, and the CPU build stays
// as its fallback and its reference.
//
// The grid owns a buffer and a texture of the device it uploads to; release them with
// [[Prism.LightGrid.release]] before the device goes.
#[Swag.NoCopy]
struct LightGrid
{
    // Inputs of the current build.
    view:        LightView
    tanX:        f32                     // Half width of the view at depth one.
    tanY:        f32                     // Half height of the view at depth one.
    cutoff:      f32                     // Illuminance below which a light is ignored, before exposure.

    // Lights in GPU order: every live light of the world, in slot order.
    gpuLights:   Array!{GpuLight}
    slotIndices: Array!{u32}             // GPU index of each world slot, or `Swag.U32.Max`.
    localLights: Array!{u32}             // GPU index of each point and spot light, in bound order.
    locals:      Array!{RenderLight}     // Each point and spot light, in bound order.
    bounds:      Array!{LightBound}      // One per local light.
    directional: Array!{u32}             // GPU indices of the directional lights.
    slices:      Array!{LightSlice}
    clusters:    Array!{u32}             // Per cluster: first index and count.
    indices:     Array!{u32}             // Light indices of every cluster, in cluster order.
    shadowViews: Array!{GpuShadowView}
    uniforms:    LightUniforms
    jobs:        Threading.TaskGraph
    parallelAt:  u64 = ParallelLights    // Local lights from which the build runs as jobs.

    // Device copy.
    buffer:      BufferHandle
    capacity:    u64                     // Bytes of `buffer`.
    staging:     Array!{u32}             // Words uploaded to `buffer`.
    emptyAtlas:  TextureHandle           // One texel at the far depth, bound when no atlas is given.
    compare:     SamplerHandle           // Comparison sampler of the shadow atlas.
    shadowAtlas: TextureHandle           // Atlas the shadow views point into, or none.
}

impl LightGrid
{
    // Screen tiles across and down, and depth slices, of the cluster grid.
    const TilesX = 16_u32
    const TilesY = 9_u32
    const Slices = 24_u32

    // Directional lights a shader evaluates; further ones are ignored, dimmest first.
    const MaxDirectionalLights = 4_u32

    // Illuminance, after exposure, below which a light without range counts as gone. At 1/4096
    // of display white, the cut is far below an 8-bit step of the output.
    const ExposedCutoff = 1.0 / 4096.0

    // Local lights one bounding job handles, and the number of local lights from which the build
    // runs as parallel jobs. Measured on four cores with the city of the `lightgrid` stress test:
    // 512 lights take 155 us serial and 206 us as jobs, 2048 take 495 and 505 us, 10000 take
    // 2.6 and 1.7 ms. Below the threshold, starting jobs costs more than the work.
    const BoundChunk     = 2048_u64
    const ParallelLights = 2048_u64

    // Name of the uniform block [[Prism.LightGrid.glslSource]] declares, filled with [[Prism.LightUniforms]].
    const UniformBlockName = "Lights"

    // Names of the samplers [[Prism.LightGrid.glslSource]] declares, in the unit order of [[Prism.LightGrid.bind]]:
    // the light buffer, then the shadow atlas.
    const SamplerNames: [2] string = ["lightData", "lightShadowAtlas"]

    private const LightsSource = #include("shaders/lights.glsl")

    // Returns the GLSL functions that light a surface with the lights of the grid.
    //
    // The source declares the uniform block [[Prism.LightGrid.UniformBlockName]] and the samplers
    // [[Prism.LightGrid.SamplerNames]]. It does not depend on the pass that includes it: a forward
    // pass, a transparent pass, or a compute pass resolving a visibility buffer gives each
    // function the world position, the pixel and the surface. It follows the punctual lights of
    // the Khronos glTF Sample Viewer:
    // - `lightCluster(pixel, worldPosition)` is the cluster of a point seen at `pixel`;
    // - `lightRecord(index)` reads one light, and `lightIntensity(light, pointToLight)` its
    //   illuminance with the KHR_lights_punctual range and cone falloff;
    // - `lightShadow(light, worldPosition, normal, viewDepth)` is the fraction of the light that
    //   reaches the point, from the shadow atlas, one without a shadow;
    // - `lightsMetallicRoughness(worldPosition, pixel, n, v, baseColor, metallic, roughness,
    //   f0Dielectric, specularWeight)` sums the radiance every light of the cluster and every
    //   directional light reflects toward `v` from the glTF metallic-roughness material.
    //
    // Insert it after the `#version` line of a GLSL 3.30 or later stage. It reads the light data
    // through `lightTexel(index)`: a `usamplerBuffer` by default, a storage buffer when the stage
    // defines `PRISM_STORAGE_BUFFERS`. Define `PRISM_LAYOUT(set, binding)` to give the blocks
    // explicit bindings.
    func glslSource()->string => cast(string, LightsSource)

    mtd opDrop()
    {
        Swag.assert(not .buffer.isValid(), "release the light grid's buffer before dropping it")
    }

    // Builds the cluster lists of the lights of `world` seen from `view`.
    //
    // Replaces the shadow views of the previous build.
    mtd build(world: *const RenderWorld, view: LightView)
    {
        .view        = view
        .tanX        = 1 / Math.max(Math.abs(view.projection.m[0, 0]), 1e-6)
        .tanY        = 1 / Math.max(Math.abs(view.projection.m[1, 1]), 1e-6)
        .cutoff      = ExposedCutoff / Math.max(view.exposure, 1e-30)
        .shadowAtlas = {}
        .gatherLights(world)

        let clusterCount = TilesX * TilesY * Slices
        .clusters.resize(cast(u64, clusterCount) * 2)
        if .slices.count != Slices
        {
            .slices.resize(Slices)
            for ref slice in .slices
            {
                slice.counts.resize(cast(u64, TilesX * TilesY))
            }
        }

        if .bounds.count < .parallelAt
        {
            .boundLights(0, .bounds.count)
            .binSlices()
            for slice in Slices
            {
                .fillSlice(slice)
            }
        }
        else
        {
            .buildParallel()
        }

        .joinSlices()
        .fillUniforms()
    }

    // Returns the number of lights of the last build, directional lights included.
    mtd const lightCount()->u64 => .gpuLights.count

    // Returns the GPU indices of the lights of cluster (`x`, `y`, `slice`) in the last build.
    mtd const clusterLights(x, y, slice: u32)->[..] const u32
    {
        let cluster = x + y * TilesX + slice * TilesX * TilesY
        let first   = .clusters[cluster * 2]
        return .indices.toSlice()[first until first + .clusters[cluster * 2 + 1]]
    }

    // Returns the GPU index of the light in slot `slot` of the world, or `Swag.U32.Max`.
    mtd const lightIndex(slot: u32)->u32 => slot < .slotIndices.count ? .slotIndices[slot] : Swag.U32.Max

    // Returns the cluster slice of a point `depth` in front of the camera, as the shaders find it.
    mtd const sliceOf(depth: f32)->u32
    {
        let range = Math.log(.view.farPlane / .view.nearPlane)
        let slice = Math.floor(Math.log(Math.max(depth, .view.nearPlane) / .view.nearPlane) * Slices / range)
        return cast(u32, Math.clamp(slice, 0, cast(f32, Slices - 1)))
    }

    // Copies the result of the last build to `device`, growing the buffer when it is too small.
    mtd upload(device: IDevice) fail
    {
        if not .emptyAtlas.isValid()
        {
            let far: [1] f32 = [1]
            .emptyAtlas = try device.createTexture({width: 1, height: 1, format: .Depth32Float, mipmaps: false},
                                                  Swag.makeSlice(cast([*] const u8, far.buffer), 4))
            .compare    = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge, mipFilter: .None, compare: .LessEqual})
        }

        // Sections, each a whole number of texels: lights, shadow views, clusters, indices.
        .fillSections()
        .staging.clear()
        for light in .gpuLights
        {
            .staging.add(light.words)
        }

        for view in .shadowViews
        {
            .staging.add(view.words)
        }

        .staging.add(.clusters.toSlice())
        .staging.add(.indices.toSlice())
        while .staging.count % 4 != 0 or .staging.isEmpty()
        {
            .staging.add(0)
        }

        let bytes = .staging.count * 4
        if bytes > .capacity
        {
            device.destroyBuffer(.buffer)
            .buffer   = {}
            .capacity = (bytes + bytes / 2 + 15) & ~15_u64
            let used  = .staging.count
            .staging.resize(.capacity / 4)
            .buffer = try device.createBuffer(.Texels, Swag.makeSlice(cast([*] const u8, .staging.buffer), .capacity))
            .staging.resize(used)
            return
        }

        try device.writeBuffer(.buffer, 0, Swag.makeSlice(cast([*] const u8, .staging.buffer), bytes))
    }

    // Binds the uploaded grid to following draws: the light buffer and the shadow atlas to texture
    // units `firstUnit` and `firstUnit + 1`, and the uniforms to block `binding`.
    //
    // The pipeline lists [[Prism.LightGrid.SamplerNames]] at those units and
    // [[Prism.LightGrid.UniformBlockName]] at that binding.
    mtd const bind(commands: *CommandList, firstUnit, binding: u32)
    {
        commands.setBuffer(firstUnit, .buffer)
        commands.setTexture(firstUnit + 1, .shadowAtlas.isValid() ? .shadowAtlas : .emptyAtlas, .compare)
        commands.setUniforms(binding, .uniforms)
    }

    // Releases the copy the grid uploaded to `device`.
    mtd release(device: IDevice)
    {
        device.destroyBuffer(.buffer)
        device.destroyTexture(.emptyAtlas)
        device.destroySampler(.compare)
        .buffer     = {}
        .emptyAtlas = {}
        .compare    = {}
        .capacity   = 0
    }
}

internal impl LightGrid
{
    // Returns the bits of `value`, as the shaders read them back with `uintBitsToFloat`.
    #[Swag.Inline]
    func bits(value: f32)->u32 => cast #bit (u32, value)

    // Lists the live lights of `world` in slot order, as GPU records, and the local ones to bound.
    mtd gatherLights(world: *const RenderWorld)
    {
        .gpuLights.clear()
        .localLights.clear()
        .locals.clear()
        .directional.clear()
        .shadowViews.clear()
        .slotIndices.resize(world.lights.records.count)
        for light, slot in world.lights.records
        {
            if not light.live
            {
                .slotIndices[slot] = Swag.U32.Max
                continue
            }

            let index = cast(u32, .gpuLights.count)
            .slotIndices[slot] = index
            var gpu: GpuLight
            gpu.words = [bits(light.position.x), bits(light.position.y), bits(light.position.z), bits(light.range),
                         bits(light.direction.x), bits(light.direction.y), bits(light.direction.z), cast(u32, light.kind),
                         bits(light.radiance.x), bits(light.radiance.y), bits(light.radiance.z), Swag.U32.Max,
                         bits(light.spotScale), bits(light.spotOffset), 0, 0]
            .gpuLights.add(gpu)
            if light.kind == .Directional
            {
                .directional.add(index)
            }
            else
            {
                .localLights.add(index)
                .locals.add(light)
            }
        }

        // The brightest directional lights are kept.
        if .directional.count > MaxDirectionalLights
        {
            let records = ref .gpuLights
            func brightness(records: *Array!{GpuLight}, index: u32)->f32
            {
                let words = records[index].words
                return cast #bit (f32, words[8]) + cast #bit (f32, words[9]) + cast #bit (f32, words[10])
            }

            .directional.sort(func|records|(a, b: u32)->s32 => brightness(records, a) > brightness(records, b) ? -1 : 1)
            .directional.resize(MaxDirectionalLights)
        }

        .bounds.resize(.localLights.count)
    }

    // Bounds the local lights `first` until `end` in view space, with their slices.
    mtd boundLights(first, end: u64)
    {
        for index in first until end
        {
            .bounds[index] = .boundOf(.locals[index])
        }
    }

    // Returns the view-space sphere around what `light` reaches, and the slices it crosses.
    mtd const boundOf(light: RenderLight)->LightBound
    {
        var result: #returntype
        let reach = light.reach(.cutoff)
        var center = light.position
        result.radius = reach
        if light.kind == .Spot
        {
            // The smallest sphere around a cone of slant `reach` and half angle `angle`: around
            // its base disc for a wide cone, through its apex and base rim for a narrow one.
            let cosAngle = Math.clamp(-light.spotOffset / light.spotScale, -1, 1)
            if cosAngle > 0
            {
                let sinAngle = Math.sqrt(1 - cosAngle * cosAngle)
                if cosAngle < Math.ConstF32.Sqrt2 / 2
                {
                    center        = light.position + light.direction * (reach * cosAngle)
                    result.radius = reach * sinAngle
                }
                else
                {
                    let half = reach / (2 * cosAngle)
                    center        = light.position + light.direction * half
                    result.radius = half
                }
            }
        }

        let inView = .view.view.transformPoint(center)
        result.center = {inView.x, inView.y, -inView.z}
        let nearest = result.center.z - result.radius
        let farthest = result.center.z + result.radius
        result.visible = farthest > .view.nearPlane and nearest < .view.farPlane and result.radius > 0
        if result.visible
        {
            result.firstSlice = .sliceOf(nearest)
            result.lastSlice  = .sliceOf(farthest)
        }

        return result
    }

    // Lists in each slice the local lights that cross it.
    mtd binSlices()
    {
        for ref slice in .slices
        {
            slice.lights.clear()
        }

        for bound, index in .bounds where bound.visible
        {
            for slice in bound.firstSlice to bound.lastSlice
            {
                .slices[slice].lights.add(cast(u32, index))
            }
        }
    }

    // Returns the view depth where slice `slice` starts.
    mtd const sliceDepth(slice: u32)->f32
    {
        return .view.nearPlane * Math.pow(.view.farPlane / .view.nearPlane, cast(f32, slice) / Slices)
    }

    // Returns the tile, of `count` across the screen, of the normalized device coordinate `ndc`.
    #[Swag.Inline]
    func tile(ndc: f32, count: u32)->u32 => cast(u32, Math.clamp(Math.floor((ndc + 1) * 0.5 * count), 0, cast(f32, count - 1)))

    // Finds the clusters of slice `slice` that each of its lights reaches.
    //
    // Writes only the lists of that slice, so slices can be filled by parallel jobs.
    mtd fillSlice(sliceIndex: u32)
    {
        let slice = ref .slices[sliceIndex]
        slice.pairs.clear()
        slice.indices.clear()
        for ref count in slice.counts
        {
            deref count = 0
        }

        let near = .sliceDepth(sliceIndex)
        let far  = .sliceDepth(sliceIndex + 1)
        for boundIndex in slice.lights
        {
            let bound = .bounds[boundIndex]
            let c     = bound.center
            let r     = bound.radius

            // Screen rectangle of the sphere within the slab of the slice: X over depth is
            // monotonic in depth for a fixed X, so the extremes are at the slab's two depths.
            let a = Math.max(near, c.z - r)
            let b = Math.min(far, c.z + r)
            var x0 = 0_u32
            var y0 = 0_u32
            var x1 = TilesX - 1
            var y1 = TilesY - 1
            if a > 1e-4
            {
                let minX = Math.min((c.x - r) / (a * .tanX), (c.x - r) / (b * .tanX))
                let maxX = Math.max((c.x + r) / (a * .tanX), (c.x + r) / (b * .tanX))
                let minY = Math.min((c.y - r) / (a * .tanY), (c.y - r) / (b * .tanY))
                let maxY = Math.max((c.y + r) / (a * .tanY), (c.y + r) / (b * .tanY))
                if maxX < -1 or minX > 1 or maxY < -1 or minY > 1
                {
                    continue
                }

                x0 = tile(minX, TilesX)
                x1 = tile(maxX, TilesX)
                y0 = tile(minY, TilesY)
                y1 = tile(maxY, TilesY)
            }

            // Each cluster of the rectangle is a box in view space; keep those the sphere touches.
            for y in y0 to y1
            {
                let bottom = cast(f32, y) / TilesY * 2 - 1
                let top    = cast(f32, y + 1) / TilesY * 2 - 1
                let minY   = Math.min(bottom * .tanY * near, bottom * .tanY * far)
                let maxY   = Math.max(top * .tanY * near, top * .tanY * far)
                let dy     = Math.max(Math.max(minY - c.y, c.y - maxY), 0)
                for x in x0 to x1
                {
                    let left  = cast(f32, x) / TilesX * 2 - 1
                    let right = cast(f32, x + 1) / TilesX * 2 - 1
                    let minX  = Math.min(left * .tanX * near, left * .tanX * far)
                    let maxX  = Math.max(right * .tanX * near, right * .tanX * far)
                    let dx    = Math.max(Math.max(minX - c.x, c.x - maxX), 0)
                    let dz    = Math.max(Math.max(near - c.z, c.z - far), 0)
                    if dx * dx + dy * dy + dz * dz > r * r
                    {
                        continue
                    }

                    let cluster = x + y * TilesX
                    slice.counts[cluster] += 1
                    slice.pairs.add((cast(u64, cluster) << 32) | .localLights[boundIndex])
                }
            }
        }

        // Counting sort of the hits by cluster, keeping the light order within a cluster.
        var total = 0_u32
        for ref count in slice.counts
        {
            let hits = deref count
            deref count = total
            total += hits
        }

        slice.indices.resize(total)
        for pair in slice.pairs
        {
            let cluster = cast(u32, pair >> 32)
            slice.indices[slice.counts[cluster]] = cast(u32, pair & 0xFFFFFFFF)
            slice.counts[cluster] += 1
        }
    }

    // Runs the bounding and the slices as jobs of the task graph.
    mtd buildParallel()
    {
        let grid = me
        .jobs.reset()
        let bound = .jobs.add(func|grid|(job)
        {
            let count  = grid.bounds.count
            let chunks = (count + BoundChunk - 1) / BoundChunk
            for chunk in chunks
            {
                discard job.spawn(func|grid, chunk, count|(_) { grid.boundLights(chunk * BoundChunk, Math.min(count, (chunk + 1) * BoundChunk)) })
            }
        })

        let fill = .jobs.add(func|grid|(job)
        {
            grid.binSlices()
            for slice in Slices
            {
                discard job.spawn(func|grid, slice|(_) { grid.fillSlice(slice) })
            }
        })

        .jobs.precede(bound, fill)
        assume .jobs.run()
    }

    // Joins the slices into the cluster table and the index list, cluster by cluster.
    mtd joinSlices()
    {
        .indices.clear()
        let tiles = TilesX * TilesY
        for slice, sliceIndex in .slices
        {
            let base = cast(u32, .indices.count)
            for tileIndex in tiles
            {
                // After the sort, each count is the end of its cluster in the slice.
                let end     = slice.counts[tileIndex]
                let first   = tileIndex ? slice.counts[tileIndex - 1] : 0
                let cluster = tileIndex + cast(u32, sliceIndex) * tiles
                .clusters[cluster * 2]     = base + first
                .clusters[cluster * 2 + 1] = end - first
            }

            .indices.add(slice.indices.toSlice())
        }
    }

    // Places the sections of the light data in upload order; shadow views planned after the
    // build move the clusters and the indices.
    mtd fillSections()
    {
        let shadowFirst  = cast(u32, .gpuLights.count * 4)
        let clusterFirst = shadowFirst + cast(u32, .shadowViews.count * 6)
        let indexFirst   = clusterFirst + (cast(u32, .clusters.count) + 3) / 4
        .uniforms.sections = [shadowFirst, clusterFirst, indexFirst, cast(u32, .gpuLights.count)]
    }

    // Fills the uniforms of the grid.
    mtd fillUniforms()
    {
        let m     = .view.view.m
        let range = Math.log(.view.farPlane / .view.nearPlane)
        with ref .uniforms
        {
            .viewDepth     = {-m[0, 2], -m[1, 2], -m[2, 2], -m[3, 2]}
            .clusterScale  = {cast(f32, TilesX) / me.view.width,
                              cast(f32, TilesY) / me.view.height,
                              Slices / range,
                              -cast(f32, Slices) * Math.log(me.view.nearPlane) / range}
            .clusterCounts = [TilesX, TilesY, Slices, cast(u32, me.directional.count)]
        }

        .fillSections()
        for light, index in .directional
        {
            .uniforms.directional[index * 4] = light
            .gpuLights[light].words[15]      = cast(u32, index)
        }
    }
}
