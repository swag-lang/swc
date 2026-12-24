#global namespace SoftGpu.Image
#global internal

using Core

// Cube face tables, in the order +X, -X, +Y, -Y, +Z, -Z.
//
// A face has a major axis with a sign, and its texture coordinates are `s = (sc / |ma| + 1) / 2`
// and `t = (tc / |ma| + 1) / 2` where `ma` is the major component of the direction and `sc` and
// `tc` are a signed component each, as in the Vulkan specification.
const CubeMajorAxis: [6] u32 = [0, 0, 1, 1, 2, 2]
const CubeMajorSign: [6] s32 = [1, -1, 1, -1, 1, -1]
const CubeSAxis:     [6] u32 = [2, 2, 0, 0, 0, 0]
const CubeSSign:     [6] s32 = [-1, 1, 1, 1, 1, -1]
const CubeTAxis:     [6] u32 = [1, 1, 2, 2, 1, 1]
const CubeTSign:     [6] s32 = [-1, -1, 1, -1, -1, -1]

// Returns `a * (1 - t) + b * t` per component, the same values as `Math.lerp`.
func mix4(a, b: Math.Vector4, t: f32)->Math.Vector4
{
    if t == 0
    {
        return a
    }

    // Between two components of the same sign, `Math.lerp` has a single formula.
    let first  = Math.Simd.load(ref a.x)
    let second = Math.Simd.load(ref b.x)
    let signs  = cast #bit(Math.Simd.U32x4, first) ^ cast #bit(Math.Simd.U32x4, second)
    if t > 0 and t < 1 and Swag.vecMask(signs) == 0
    {
        var result: Math.Vector4
        Math.Simd.store(ref result.x, first + Math.Simd.splat(t) * (second - first))
        return result
    }

    return {Math.lerp(a.x, b.x, t), Math.lerp(a.y, b.y, t), Math.lerp(a.z, b.z, t), Math.lerp(a.w, b.w, t)}
}

// Returns the largest integer that is not above `x`, within a range where an offset cannot overflow.
// A shader can give any coordinate, even one that is not a number.
func floorIndex(x: f32)->s32
{
    const Limit = 1 << 30
    if not (x > -Limit)
    {
        return -Limit
    }

    return x < Limit ? Math.floorS32(x) : Limit
}

// Maps a texel index through an address mode: the index to read, or -1 for the border color.
func resolveIndex(mode: AddressMode, index, size: s32)->s32
{
    switch mode
    {
    case .Repeat:
        let wrapped = index % size
        return wrapped < 0 ? wrapped + size : wrapped

    case .MirroredRepeat:
        let period  = size * 2
        var wrapped = index % period
        if wrapped < 0
        {
            wrapped += period
        }

        return wrapped < size ? wrapped : period - 1 - wrapped

    case .ClampToEdge:
        return Math.clamp(index, 0, size - 1)

    case .ClampToBorder:
        return index < 0 or index >= size ? -1 : index

    case .MirrorClampToEdge:
        let mirrored = index >= 0 ? index : -1 - index
        return mirrored < size ? mirrored : size - 1
    }
}

// A texel of a cube face.
internal struct CubeTexel
{
    face: u32
    i:    s32
    j:    s32
}

// Returns the texel across a cube edge that neighbours texel `(i, j)` of a face one step outside it.
//
// Texel centers are placed on the surface of the cube `[-size, size]^3` in half-texel units, so
// that all arithmetic is exact in integers. The outside texel lies on the plane of the face one
// half-texel beyond an edge; folding it onto the adjacent face moves it that far inward along it.
// Exactly one of `i` and `j` is outside `[0, size)`.
func cubeAcrossEdge(face: u32, i, j, size: s32)->CubeTexel
{
    var point: [3] s32
    let majorAxis = CubeMajorAxis[face]
    let sAxis     = CubeSAxis[face]
    let tAxis     = CubeTAxis[face]
    point[majorAxis] = CubeMajorSign[face] * size
    point[sAxis]     = CubeSSign[face] * (2 * i + 1 - size)
    point[tAxis]     = CubeTSign[face] * (2 * j + 1 - size)

    let sOutside = i < 0 or i >= size
    let axis     = sOutside ? sAxis : tAxis
    let negative = point[axis] < 0
    point[axis]      = negative ? -size : size
    point[majorAxis] = CubeMajorSign[face] * (size - 1)

    let neighbour = axis * 2 + (negative ? 1 : 0)
    let s         = CubeSSign[neighbour] * point[CubeSAxis[neighbour]]
    let t         = CubeTSign[neighbour] * point[CubeTAxis[neighbour]]
    return {neighbour, (s + size - 1) / 2, (t + size - 1) / 2}
}

// The fixed parameters of one sampling operation, shared by all of its taps.
internal struct Probe
{
    texture:   *const Texture
    sampler:   *const Sampler
    layer:     u32     // Array layer, or cube face
    first:     u32     // First face of the cube in an array of cubes.
    cube:      bool
    volume:    bool
    reference: f32
    offsetX:   s32
    offsetY:   s32
    offsetZ:   s32
}

impl Probe
{
    // Returns the color a sampler gives outside the image.
    mtd const border()->Math.Vector4
    {
        switch .sampler.borderColor
        {
        case .TransparentBlack: return {0, 0, 0, 0}
        case .OpaqueBlack:      return {0, 0, 0, 1}
        case .OpaqueWhite:      return {1, 1, 1, 1}
        }
    }

    // Applies the depth comparison of the sampler to a texel: one when the reference is less
    // than or equal to the stored value, else zero, in the first channel.
    mtd const compared(texel: Math.Vector4)->Math.Vector4
    {
        if not .sampler.compare
        {
            return texel
        }

        return {.reference <= texel.x ? 1 : 0, 0, 0, 0}
    }

    // Reads the texel at integer coordinates of a level, after the address modes.
    mtd const tap(level: u32, i, j, k: s32)->Math.Vector4
    {
        let slot = .texture.slotOf(level, .volume ? 0 : .layer)
        if slot and not .volume
        {
            // Every address mode maps an index inside the image to itself.
            let image = slot
            if i >= 0 and j >= 0 and cast(u32, i) < image.width and cast(u32, j) < image.height
            {
                return .compared(.texture.texelOf(image, cast(u32, i), cast(u32, j), 0, 0))
            }
        }

        let width  = cast(s32, .texture.levelWidth(level))
        let height = cast(s32, .texture.levelHeight(level))
        let x      = resolveIndex(.sampler.addressU, i, width)
        let y      = resolveIndex(.sampler.addressV, j, height)
        var z      = 0
        if .volume
        {
            z = resolveIndex(.sampler.addressW, k, cast(s32, .texture.levelDepth(level)))
        }

        if x < 0 or y < 0 or z < 0
        {
            return .compared(.border())
        }

        let layer = .volume ? 0 : .layer
        return .compared(.texture.fetchFloat(x, y, z, level, layer, 0))
    }

    // Reads a texel of a cube face, folding a texel just outside the face onto its neighbour.
    //
    // A corner texel has no neighbour of its own: it is the average of the two texels that touch it.
    mtd const cubeTap(level: u32, i, j: s32)->Math.Vector4
    {
        let size     = cast(s32, .texture.levelWidth(level))
        let iOutside = i < 0 or i >= size
        let jOutside = j < 0 or j >= size
        if iOutside and jOutside
        {
            let first  = .cubeTap(level, Math.clamp(i, 0, size - 1), j)
            let second = .cubeTap(level, i, Math.clamp(j, 0, size - 1))
            return {
                (first.x + second.x) * 0.5,
                (first.y + second.y) * 0.5,
                (first.z + second.z) * 0.5,
                (first.w + second.w) * 0.5}
        }

        var face = .layer
        var x    = i
        var y    = j
        if iOutside or jOutside
        {
            let across = cubeAcrossEdge(face, i, j, size)
            face = across.face
            x    = across.i
            y    = across.j
        }

        return .compared(.texture.fetchFloat(x, y, 0, level, .first + face, 0))
    }

    // Reads a texel for a gather: a cube face texel folds across edges, any other goes through the
    // address modes.
    mtd const gatherTap(level: u32, i, j: s32)->Math.Vector4
    {
        return .cube ? .cubeTap(level, i, j) : .tap(level, i, j, 0)
    }

    // Samples one level at normalized coordinates with the given filter.
    //
    // Linear filtering blends the nearest texels in x, then y, then z, each as `a * (1 - t) + b * t`.
    mtd const filtered(level: u32, u, v, w: f32, filter: FilterMode)->Math.Vector4
    {
        let width  = cast(f32, .texture.levelWidth(level))
        let height = cast(f32, .texture.levelHeight(level))
        let depth  = .volume ? cast(f32, .texture.levelDepth(level)) : 1
        if .cube
        {
            return .filteredCube(level, u, v, filter)
        }

        if filter == .Nearest
        {
            let k = .volume ? floorIndex(w * depth) + .offsetZ : 0
            return .tap(level, floorIndex(u * width) + .offsetX, floorIndex(v * height) + .offsetY, k)
        }

        let fx = Math.mulAdd(u, width, -0.5)
        let fy = Math.mulAdd(v, height, -0.5)
        let x0 = floorIndex(fx)
        let y0 = floorIndex(fy)
        let ax = fx - cast(f32, x0)
        let ay = fy - cast(f32, y0)
        let i0 = x0 + .offsetX
        let j0 = y0 + .offsetY
        if not .volume
        {
            return .bilinear(level, i0, j0, 0, ax, ay)
        }

        let fz = Math.mulAdd(w, depth, -0.5)
        let z0 = floorIndex(fz)
        let az = fz - cast(f32, z0)
        let k0 = z0 + .offsetZ
        return mix4(.bilinear(level, i0, j0, k0, ax, ay), .bilinear(level, i0, j0, k0 + 1, ax, ay), az)
    }

    private mtd const bilinear(level: u32, i0, j0, k: s32, ax, ay: f32)->Math.Vector4
    {
        if not .volume
        {
            let slot = .texture.slotOf(level, .layer)
            if slot
            {
                let image = slot
                if i0 >= 0 and
                   j0 >= 0 and
                   cast(u32, i0) + 1 < image.width and
                   cast(u32, j0) + 1 < image.height
                {
                    return .bilinearInside(image, cast(u32, i0), cast(u32, j0), ax, ay)
                }
            }
        }

        let top    = mix4(.tap(level, i0, j0, k), .tap(level, i0 + 1, j0, k), ax)
        let bottom = mix4(.tap(level, i0, j0 + 1, k), .tap(level, i0 + 1, j0 + 1, k), ax)
        return mix4(top, bottom, ay)
    }

    // Blends the texel at `(x, y)` with the next ones in x and y, all inside the image.
    private mtd const bilinearInside(image: *const ImageSlot, x, y: u32, ax, ay: f32)->Math.Vector4
    {
        let t      = .texture
        let top    = mix4(.compared(t.texelOf(image, x, y, 0, 0)), .compared(t.texelOf(image, x + 1, y, 0, 0)), ax)
        let bottom = mix4(.compared(t.texelOf(image, x, y + 1, 0, 0)), .compared(t.texelOf(image, x + 1, y + 1, 0, 0)), ax)
        return mix4(top, bottom, ay)
    }

    private mtd const filteredCube(level: u32, s, t: f32, filter: FilterMode)->Math.Vector4
    {
        let size = cast(f32, .texture.levelWidth(level))
        if filter == .Nearest
        {
            let last = cast(s32, .texture.levelWidth(level)) - 1
            return .cubeTap(level, Math.clamp(floorIndex(s * size), 0, last), Math.clamp(floorIndex(t * size), 0, last))
        }

        let fx = Math.mulAdd(s, size, -0.5)
        let fy = Math.mulAdd(t, size, -0.5)
        let i0 = floorIndex(fx)
        let j0 = floorIndex(fy)
        let ax = fx - cast(f32, i0)
        let ay = fy - cast(f32, j0)

        let slot = .texture.slotOf(level, .first + .layer)
        if slot
        {
            let image = slot
            if i0 >= 0 and
               j0 >= 0 and
               cast(u32, i0) + 1 < image.width and
               cast(u32, j0) + 1 < image.height
            {
                return .bilinearInside(image, cast(u32, i0), cast(u32, j0), ax, ay)
            }
        }

        let top    = mix4(.cubeTap(level, i0, j0), .cubeTap(level, i0 + 1, j0), ax)
        let bottom = mix4(.cubeTap(level, i0, j0 + 1), .cubeTap(level, i0 + 1, j0 + 1), ax)
        return mix4(top, bottom, ay)
    }

    // Samples the mip chain at a level of detail already clamped to the sampler range.
    //
    // The filter between texels is the magnification filter up to zero and the minification
    // filter above. A nearest mip filter takes level `ceil(lod + 1/2) - 1` above one half; a linear
    // one blends level `floor(lod)` and the next with the fraction of `lod`.
    mtd const mip(u, v, w, lod: f32)->Math.Vector4
    {
        let filter = lod > 0 ? .sampler.minFilter : .sampler.magFilter
        let last   = cast(s32, .texture.levels) - 1
        if .sampler.mipFilter == .None or last == 0 or lod <= 0
        {
            return .filtered(0, u, v, w, filter)
        }

        if .sampler.mipFilter == .Nearest
        {
            if lod <= 0.5
            {
                return .filtered(0, u, v, w, filter)
            }

            let level = Math.clamp(-floorIndex(-(lod + 0.5)) - 1, 0, last)
            return .filtered(cast(u32, level), u, v, w, filter)
        }

        if lod >= cast(f32, last)
        {
            return .filtered(cast(u32, last), u, v, w, filter)
        }

        let high  = floorIndex(lod)
        let delta = lod - cast(f32, high)
        return mix4(.filtered(cast(u32, high), u, v, w, filter), .filtered(cast(u32, high + 1), u, v, w, filter), delta)
    }
}
