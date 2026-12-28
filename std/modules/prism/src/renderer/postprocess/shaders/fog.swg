#global internal
#global namespace Shading

// The volumetric fog, in a volume of cells that follows the frustum of the camera ([[Prism.ScreenSpaceLighting]]).
//
// A column of cells covers the same share of the screen at every depth, and its slices get thicker with the depth, so that the cells keep
// their proportions. `measureColumns` finds how deep each column is seen, `dilateColumns` gives it the depth of its neighbors, `lightCells`
// lights the cells, and `integrateColumns` adds them up from the camera on.
//
// A cell holds the light that it scatters toward the camera by meter, over [[FogScale]], then its extinction. An integrated one holds the
// light and the transmittance from the camera to its far end. A cell that no pixel sees is not lit: it has a negative extinction, which
// the next frame leaves out of its history.

// Divides the light of the cells, whose numbers of 16 bits have to hold the brightest ones.
const FogScale = 256.0_f32
const FogMost  = 65504.0_f32

// How the depth goes from slice to slice.
struct FogSlices
{
    near: f32
    rate: f32     // Logarithm of what a slice multiplies the depth by.
}

impl FogSlices
{
    // Returns the `count` slices of a view that end at the depth `far`. They start at the near plane, or further when it is so near that the
    // slices would crowd in front of the camera.
    func of(view: *const ScreenView, count: u32, far: f32)->FogSlices => .between(Swag.max(view.linearDepth(0), far * 0.01), count, far)

    func between(near: f32, count: u32, far: f32)->FogSlices => {near, Swag.log(far / near) / cast(f32, count)}

    // Returns the depth where a slice starts, or a place between two slices.
    mtd const depthOf(slice: f32)->f32 => .near * Swag.exp(slice * .rate)

    // Returns the slice, and the place in it, of a depth.
    mtd const at(depth: f32)->f32 => Swag.log(Swag.max(depth, .near) / .near) / .rate
}

// Returns the share of the light that goes on at an angle of this cosine from its direction, for a medium of a given anisotropy.
func fogPhase(cosine, anisotropy: f32)->f32
{
    let square      = anisotropy * anisotropy
    let denominator = Swag.max(1 + square - 2 * anisotropy * cosine, 1e-3)
    return (1 - square) / (4 * Pi * denominator * Swag.sqrt(denominator))
}

// A ray from the camera through a point of the screen.
struct FogRay
{
    origin:  F32x3
    toward:  F32x3     // One unit of depth along it.
    stretch: f32       // Length of `toward`.
}

impl FogRay
{
    // Returns the ray through `uv`, of the camera without its jitter.
    func through(view: *const ScreenView, uv: F32x2)->FogRay
    {
        let at     = view.opticalClip(uv) / view.projection.xy
        let turned = view.inverseView[0].xyz * at.x + view.inverseView[1].xyz * at.y
        let eye    = view.inverseView[3].xyz
        let back   = view.inverseView[2].xyz
        if view.isOrthographic()
        {
            return {eye + turned, -back, 1}
        }

        return {eye, turned - back, Swag.sqrt(Swag.vecDot(at, at) + 1)}
    }
}

// Returns how deep a column and its neighbors are seen. The filter of a pixel near the edge of a column reads the next one.
private func fogReach(depths: Sampled, column: S32x2)->f32
{
    let last  = depths.extent() - 1
    var reach = 0.0_f32
    for y in Swag.max(column.y - 1, 0) until Swag.min(column.y + 1, last.y) + 1
    {
        for x in Swag.max(column.x - 1, 0) until Swag.min(column.x + 1, last.x) + 1
        {
            reach = Swag.max(reach, depths.fetch([x, y]).x)
        }
    }

    return reach
}

struct FogColumnPush
{
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    destination: Texels!{.R32F}
    unused:      u32
    columns:     U32x2
    size:        U32x2
    far:         f32
}

private groupshared var ColumnDepths: [64] f32

// Finds the farthest depth of the pixels of a column, one for each group.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func measureColumns(push: FogColumnPush)
{
    // Its pixels are those whose centers are in its share of the screen.
    let column = Swag.Gpu.workgroupId().xy
    let first  = column * push.size / push.columns + Swag.Gpu.localInvocationId().xy
    let last   = Swag.min(((column + 1) * push.size + push.columns - 1) / push.columns, push.size)
    var stored = 0.0_f32
    var y      = first.y
    while y < last.y
    {
        var x = first.x
        while x < last.x
        {
            stored = Swag.max(stored, push.depth.fetch(cast(S32x2, cast(U32x2, [x, y]))).x)
            x      += 8
        }

        y += 8
    }

    let index = Swag.Gpu.localInvocationIndex()
    ColumnDepths[index] = stored
    Swag.Gpu.workgroupBarrier()
    if index != 0 or Swag.vecAny(column >= push.columns)
    {
        return
    }

    for other in 1_u32 until 64
    {
        stored = Swag.max(stored, ColumnDepths[other])
    }

    let view  = screenView(push.view)
    let depth = stored < 1 ? Swag.min(view.linearDepth(stored), push.far) : push.far
    Swag.Gpu.store(push.destination.image(), cast(S32x2, column), splat4(depth))
}

struct FogReachPush
{
    source:      Sampled
    destination: Texels!{.R32F}
    size:        U32x2
}

// Gives each column the farthest depth of its neighbors, once for all its slices.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func dilateColumns(push: FogReachPush)
{
    let column = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAll(column < push.size)
    {
        let at = cast(S32x2, column)
        Swag.Gpu.store(push.destination.image(), at, splat4(fogReach(push.source, at)))
    }
}

struct FogIntegratePush
{
    view:        ConstElements!{ScreenView}
    source:      SampledVolume
    destination: VolumeTexels!{.Rgba16F}
    slices:      u32
    size:        U32x2
    far:         f32
    reach:       Sampled     // Depths of the columns.
}

// Adds up the cells of a column. `IsDilated` tells that the depths of the columns include those of their neighbors.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func integrateColumns!{IsDilated: bool}(push: FogIntegratePush)
{
    let column = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAny(column >= push.size)
    {
        return
    }

    let view    = screenView(push.view)
    let slices  = FogSlices.of(ref view, push.slices, push.far)
    let at      = cast(S32x2, column)
    let reach   = IsDilated ? push.reach.fetch(at).x : fogReach(push.reach, at)
    let stretch = FogRay.through(ref view, (cast(F32x2, column) + 0.5) / cast(F32x2, push.size)).stretch
    let source  = push.source.texture()
    let output  = push.destination.image()
    var light   = splat3(0)
    var passing = 1.0_f32
    var start   = slices.near
    var slice   = 0_s32
    let count   = cast(s32, push.slices)
    while slice < count and start <= reach
    {
        let cell       = Swag.Gpu.fetch(source, [at.x, at.y, slice])
        let end        = slices.depthOf(cast(f32, slice + 1))
        let extinction = Swag.max(cell.w, 1e-7)
        let length     = (end - start) * stretch
        let depth      = extinction * length
        let segment    = Swag.exp(-depth)

        // A thin slice would lose its light in the difference of two near numbers.
        let integral = depth < 0.001 ? length * (1 - 0.5 * depth) : (1 - segment) / extinction

        // The light of the slice, that the slice itself attenuates, after Hillaire (2015).
        light   += cell.xyz * (passing * integral)
        passing *= segment
        start   = end
        Swag.Gpu.store(output, [at.x, at.y, slice], withAlpha(Swag.min(light, splat3(FogMost)), passing))
        slice += 1
    }

    // Only the filter of a neighbor reads the cells past the reach: it gets the last one.
    let rest = withAlpha(Swag.min(light, splat3(FogMost)), passing)
    while slice < count
    {
        Swag.Gpu.store(output, [at.x, at.y, slice], rest)
        slice += 1
    }
}
