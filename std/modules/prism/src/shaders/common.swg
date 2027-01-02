#global internal
#global namespace Shading

// What every shader starts from: the vectors, and the tables of the device.
//
// The files of this namespace are compiled twice. They are a part of Prism, which shares their structures and checks their
// code. Their text is also given to the compiler that Prism holds, for each shader and each of its variants. So they
// only use each other and `Swag`.

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias U32x2 = #simd [2] u32
alias U32x3 = #simd [3] u32
alias U32x4 = #simd [4] u32
alias S32x2 = #simd [2] s32
alias S32x3 = #simd [3] s32
alias S32x4 = #simd [4] s32

// The bytes of a `Matrix4x4`: the columns that multiply a vector, one after the other.
alias Columns4x4 = [4] F32x4

// Set of the tables, and place of each one in it. Every pipeline has the same layout.
const TableSet    = 0_u32
const BufferTable = 2_u32

// Returns a vector whose lanes all have one value.
func splat2(x: f32)->F32x2 => [x, x]
func splat3(x: f32)->F32x3 => [x, x, x]
func splat4(x: f32)->F32x4 => [x, x, x, x]

// Returns the buffer of a descriptor, to read it.
func bufferAt!{T}(descriptor: u32)->[*] const T => Swag.Shader.readBuffer!{T}(TableSet, BufferTable, descriptor)

const PagedDrawRecords = 0x80000000_u32
const DrawRecordVectors = 10_u32

// The binding normally names the records directly. Its high bit marks a directory
// whose first vector gives the page shift and whose remaining words name the pages.
#[Swag.Inline]
func drawRecordPage(binding, slot: u32)->U32x2
{
    let directory = bufferAt!{u32}(binding & ~PagedDrawRecords)
    let shift     = directory[0]
    return [directory[4 + (slot >> shift)], slot & ((1_u32 << shift) - 1)]
}

#[Swag.Inline]
func drawRecordLocation(binding, slot: u32)->U32x2
{
    if binding & PagedDrawRecords == 0
    {
        return [binding, slot]
    }

    return drawRecordPage(binding, slot)
}

// Returns the buffer of a descriptor, to write it.
func writableAt!{T}(descriptor: u32)->[*] T => Swag.Shader.buffer!{T}(TableSet, BufferTable, descriptor)

// Returns the record that starts at a word of a buffer, to read it, and to write it.
//
// It starts at any word, so its fields are scalars.
func recordAt!{T}(words: [*] const u32, at: u32)->*const T => cast(*const T, cast(*const void, ref words[at]))
func recordTo!{T}(words: [*] u32, at: u32)->*T => cast(*T, cast(*void, ref words[at]))

// Returns a vector moved by a matrix.
func transform(m: Columns4x4, v: F32x4)->F32x4 => m[3] * v.w + m[2] * v.z + m[1] * v.y + m[0] * v.x

// Place of the tables of textures and of samplers.
const TextureTable = 0_u32
const SamplerTable = 1_u32

const Pi = 3.14159265358979_f32

// Radians from a point to the next one of a spiral that leaves no gap.
const GoldenAngle = 2.39996322972865_f32

// Weights of the linear channels in the luminance of Rec. 709.
const Luminance: F32x3 = [0.2126, 0.7152, 0.0722]

// Filtering unit normals shortens their mean. Its missing length measures the spread of the slopes (Toksvig).
// A margin for eight bits keeps the lobe of the author at every level of a constant tilted normal.
func normalSlopeVariance(local: F32x3, scale: f32)->f32
{
    let length = Swag.min(Swag.sqrt(Swag.vecDot(local, local)) + 0.0068, 1)
    return scale * scale * (1 - length) / Swag.max(length, 1e-4)
}

// Returns a perceptual roughness widened by the variation of the unit normal across the pixel, whose derivatives are `dx` and `dy`, so
// that a lobe narrower than the normals it covers does not alias: Tokuyoshi and Kaplanyan, "Improved Geometric Specular Antialiasing" (2019), with their kernel
// variance and clamp.
func filteredRoughness(dx, dy: F32x3, roughness, slopeVariance: f32)->f32
{
    let variance = 0.15915494 * (Swag.vecDot(dx, dx) + Swag.vecDot(dy, dy))
    let kernel   = Swag.min(2 * variance + slopeVariance, 0.18)
    let alpha    = roughness * roughness
    return Swag.sqrt(Swag.sqrt(clamp(alpha * alpha + kernel, 0.0_f32, 1.0_f32)))
}

// Returns how far the wind can move a vertex of an instance, in meters, from its response.
func windReachOf(response: F32x4)->f32 => response.z + response.w

// The first normal column stores one plus the local material margin for an invertible draw.
func deformationReach(response: F32x4, normalColumn: F32x4)->f32 =>
    windReachOf(response) + Swag.max(normalColumn.w - 1, 0.0_f32)

// Returns a texel of level `level` of the texture of a descriptor.
func fetchTexel(texture: u32, at: S32x2, level = 0_s32)->F32x4 => Swag.Shader.fetch(Swag.Shader.texture2D(TableSet, TextureTable, texture), at, level)

// Returns `x` kept between `low` and `high`, lane by lane.
func clamp!{T}(x, low, high: T)->T => Swag.min(Swag.max(x, low), high)

// Returns the texture of a descriptor.
func textureAt(descriptor: u32)->*const Swag.Shader.Texture2D => Swag.Shader.texture2D(TableSet, TextureTable, descriptor)

// Returns the sampler of a descriptor.
func samplerAt(descriptor: u32)->*const Swag.Shader.Sampler => Swag.Shader.sampler(TableSet, SamplerTable, descriptor)

// Returns level `level` of a texture, seen through a sampler.
func sampleTexture(texture, sampler: u32, at: F32x2, level = 0.0_f32)->F32x4
{
    return Swag.Shader.sampleLevel(textureAt(texture), samplerAt(sampler), at, level)
}

// Returns level `level` of a cube seen from its center along `direction`.
func sampleCube(texture, sampler: u32, direction: F32x3, level = 0.0_f32)->F32x4
{
    return Swag.Shader.sampleLevel(Swag.Shader.textureCube(TableSet, TextureTable, texture), samplerAt(sampler), direction, level)
}

// Returns a vector of length one with the direction of `v`.
func normalize(v: F32x3)->F32x3 => v * (1 / Swag.sqrt(Swag.vecDot(v, v)))

// Decodes values that have the transfer function of sRGB (IEC 61966-2-1) into linear ones: a number or three channels.
func decodeSrgb!{T}(encoded: T)->T
{
    let low  = encoded / 12.92
    let base = (encoded + 0.055) / 1.055
    #static if T == F32x3
    {
        return Swag.vecSelect(encoded >= 0.04045, Swag.pow(base, splat3(2.4)), low)
    }
    else
    {
        return encoded >= 0.04045 ? Swag.pow(base, 2.4) : low
    }
}

// Gives the transfer function of sRGB to linear values: a number or three channels.
func encodeSrgb!{T}(linear: T)->T
{
    let low = linear * 12.92
    #static if T == F32x3
    {
        return Swag.vecSelect(linear >= 0.0031308, Swag.pow(linear, splat3(1.0 / 2.4)) * 1.055 - 0.055, low)
    }
    else
    {
        return linear >= 0.0031308 ? Swag.pow(linear, 1.0 / 2.4) * 1.055 - 0.055 : low
    }
}

// Points of a disk that a reflection reuses its neighbors at, the nearest ones first. A user turns and scales them.
const ReuseDisk: [8] F32x2 = [[0, 0], [1, 0], [-0.5, 0.87], [-0.5, -0.87], [0, 2], [1.73, -1], [-1.73, -1], [2, 2]]

// Returns `Count` points of the unit disk along the golden angle, from the center out.
//
// A shader keeps them with `#run`: a fixed set makes no noise from frame to frame, and each part of it has the extent of the disk.
func goldenDisk!{Count: u32}()->[Count] F32x2
{
    var result: [Count] F32x2
    for ref point, index in result
    {
        let angle = cast(f32, index) * GoldenAngle
        let reach = Swag.sqrt((cast(f32, index) + 0.5) / cast(f32, Count))
        deref point = cast(F32x2, [Swag.cos(angle), Swag.sin(angle)]) * reach
    }

    return result
}

// Returns a number whose bits all depend on those of `value`: the `lowbias32` hash of Chris Wellons.
#[Swag.Inline]
func mixBits(value: u32)->u32
{
    let first  = (value ^ (value >> 16)) * #wrap 0x7FEB352D
    let second = (first ^ (first >> 15)) * #wrap 0x846CA68B
    return second ^ (second >> 16)
}

// Returns a number from zero to below one from the bits of a hash.
func unitOf(hash: u32)->f32 => cast(f32, hash >> 8) * (1.0 / 16777216.0)

// Returns a direction turned by the first three columns of a matrix.
func turn(m: Columns4x4, v: F32x3)->F32x3 => m[0].xyz * v.x + m[1].xyz * v.y + m[2].xyz * v.z

// Returns the part of a number after its point.
func fraction!{T}(x: T)->T => x - Swag.floor(x)

// Returns the smooth step from 0 at `low` to 1 at `high`.
func smoothstep!{T}(low, high: f32, x: T)->T
{
    let t = Swag.min(Swag.max((x - low) / (high - low), 0.0_f32), 1.0_f32)
    return t * t * (3 - 2 * t)
}

// Returns the value at `t` between `a` and `b`.
func mix!{T}(a, b: T, t: f32)->T => a + (b - a) * t

// Returns a light in one word: three mantissas of nine bits and the exponent that they share. `rounding` is from zero to one.
func packLight(light: F32x3, rounding: f32)->u32
{
    let color    = clamp(light, splat3(0), splat3(65408))
    let peak     = Swag.max(Swag.max(color.x, color.y), Swag.max(color.z, 1e-7))
    var exponent = Swag.max(cast(s32, cast #bit (u32, peak) >> 23), 111) - 111
    var scale    = cast #bit (f32, cast(u32, 151 - exponent) << 23)
    if Swag.floor(peak * scale + rounding) >= 512
    {
        scale    *= 0.5
        exponent += 1
    }

    let mantissa = cast(U32x3, color * scale + rounding)
    return mantissa.x | (mantissa.y << 9) | (mantissa.z << 18) | (cast(u32, exponent) << 27)
}

func unpackLight(packed: u32)->F32x3
{
    let mantissa: U32x3 = [packed & 511, (packed >> 9) & 511, (packed >> 18) & 511]
    return cast(F32x3, mantissa) * cast #bit (f32, ((packed >> 27) + 103) << 23)
}

// Place of the table of the images that a shader writes.
const ImageTable = 3_u32

// Returns the image of a descriptor.
func imageAt!{Format: Swag.Shader.ImageFormat}(descriptor: u32)->*Swag.Shader.Image2D => Swag.Shader.image2D(TableSet, ImageTable, descriptor, Format)

// Returns a color with its alpha.
func withAlpha(color: F32x3, alpha: f32)->F32x4 => [color.x, color.y, color.z, alpha]

// Returns the unit vector that a G-buffer stores in two octahedral coordinates of the range 0 to 1.
func decodeOctahedral(encoded: F32x2)->F32x3
{
    let f = encoded * 2 - 1
    let z = 1 - Swag.abs(f.x) - Swag.abs(f.y)
    let t = clamp(-z, 0.0_f32, 1.0_f32)
    return normalize([f.x + (f.x >= 0 ? -t : t), f.y + (f.y >= 0 ? -t : t), z])
}

// Returns the octahedral coordinates of a unit vector, in the range 0 to 1.
func encodeOctahedral(normal: F32x3)->F32x2
{
    let n      = normal / Swag.vecReduceAdd(Swag.abs(normal))
    let folded = n.z >= 0 ? n.xy : (1 - Swag.abs(n.yx)) * cast(F32x2, [n.x >= 0 ? 1.0_f32 : -1, n.y >= 0 ? 1.0_f32 : -1])
    return folded * 0.5 + 0.5
}

// Keeps only the authored terrain layers, with the first layer as the unpainted surface.
func terrainPaint(paint: F32x4, layers: U32x4)->F32x4
{
    let weights = Swag.vecSelect(layers != 0, clamp(paint, splat4(0), splat4(1)), splat4(0))
    return Swag.vecDot(weights, splat4(1)) > 1e-6 ? weights : cast(F32x4, [1, 0, 0, 0])
}

// Height narrows the blend around material detail. An unpainted layer contributes no weight.
func terrainHeightWeights(paint, heights: F32x4, strength: f32)->F32x4
{
    let relief   = 1 + heights * strength
    let adjusted = paint * relief * relief
    return adjusted / Swag.vecDot(adjusted, splat4(1))
}

// Suppresses negligible axes smoothly. An axis-aligned surface uses a single projection.
func terrainAxes(normal: F32x3)->F32x3
{
    let square  = normal * normal
    let weights = clamp(square * square - 0.015, splat3(0), splat3(1))
    let total   = Swag.vecDot(weights, splat3(1))
    return total > 1e-6 ? weights / total : cast(F32x3, [0, 1, 0])
}

func terrainPlanar(value: F32x3, axis: u32)->F32x2
{
    return axis == 0 ? value.zy : axis == 1 ? value.xz : value.xy
}

private func terrainMacroCorner(x, z, wrap, seed: u32)->f32
{
    var word = ((x & wrap) * 0x9E3779B9_u32) ^ ((z & wrap) * 0x85EBCA6B_u32) ^ seed
    word = (word ^ (word >> 16)) * 0x7FEB352D_u32
    return cast(f32, (word ^ (word >> 15)) & 65535) / 65535
}

private func terrainMacroBand(at: F32x2, wrap, seed: u32)->f32
{
    let floor  = Swag.floor(at)
    let x      = cast #bit (u32, cast(s32, floor.x))
    let z      = cast #bit (u32, cast(s32, floor.y))
    let f      = at - floor
    let t      = f * f * (3 - 2 * f)
    let a      = terrainMacroCorner(x, z, wrap, seed)
    let b      = terrainMacroCorner(x + 1, z, wrap, seed)
    let c      = terrainMacroCorner(x, z + 1, wrap, seed)
    let d      = terrainMacroCorner(x + 1, z + 1, wrap, seed)
    let first  = a + (b - a) * t.x
    let second = c + (d - c) * t.x
    return first + (second - first) * t.y
}

// Varies linear albedo across eight and thirty-two texture repeats. Both bands share a
// 256-repeat phase so a cooked tile can wrap UVs without changing either band's value.
func terrainMacroGain(uv: F32x2, strength: f32)->f32
{
    if strength <= 0
    {
        return 1
    }

    let phase = uv - Swag.floor(uv / 256) * 256
    let broad = terrainMacroBand(phase / 32, 7, 87211)
    let local = terrainMacroBand(phase / 8, 31, 17027)
    return 1 + strength * (1.3 * broad + 0.7 * local - 1)
}

// Warps repeated surface maps with a smooth, phase-matched field.
func terrainDetailUv(uv: F32x2, strength: f32)->F32x2
{
    if strength <= 0
    {
        return uv
    }

    let phase = (uv - Swag.floor(uv / 256) * 256) / 8
    let u     = terrainMacroBand(phase, 31, 31039)
    let v     = terrainMacroBand(phase, 31, 57457)
    return uv + (cast(F32x2, [u, v]) - 0.5) * (3 * strength)
}

// Maps a projection's perturbation into the actual tangent plane of the surface.
func terrainProjectedNormal(value, normal: F32x3, axis: u32)->F32x3
{
    let tilt = axis == 0 ? cast(F32x3, [0, value.y, value.x]) :
               axis == 1 ? cast(F32x3, [value.x, 0, value.y]) : cast(F32x3, [value.x, value.y, 0])
    return normal * (value.z - Swag.vecDot(tilt, normal)) + tilt
}

// The images and the buffers of a shader, in its push constants and in the records that it reads. Each type says what they hold
// and what the shader does with them, so that the compiler refuses to read an image as a buffer, to give another type to its
// elements, or to write what is only read. Each one is the descriptor of a table, in four bytes. Zero stands for nothing.

// Image that a shader reads by texel, or between texels through a sampler.
struct Sampled
{
    descriptor: u32
}

// Six images around a point, that a shader reads by direction.
struct SampledCube
{
    descriptor: u32
}

// Image with a depth, that a shader reads between its texels.
struct SampledVolume
{
    descriptor: u32
}

// Image with a depth, that a shader writes by texel.
struct VolumeTexels!{Format: Swag.Shader.ImageFormat}
{
    descriptor: u32
}

// Way to read between the texels of an image.
struct SamplerSlot
{
    descriptor: u32
}

// Image that a shader writes, and can read back, by texel.
struct Texels!{Format: Swag.Shader.ImageFormat}
{
    descriptor: u32
}

// Buffer of `T` that a shader only reads.
struct ConstElements!{T}
{
    descriptor: u32
}

// Buffer of `T` that a shader reads and writes.
struct Elements!{T}
{
    descriptor: u32
}

impl Sampled
{
    // Returns whether there is an image.
    #[Swag.Inline]
    mtd const exists()->bool => .descriptor != 0

    // Returns the image, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const texture()->*const Swag.Shader.Texture2D => textureAt(.descriptor)

    // Returns a texel of level `level`.
    #[Swag.Inline]
    mtd const fetch(at: S32x2, level = 0_s32)->F32x4 => Swag.Shader.fetch(.texture(), at, level)

    // Returns level `level` between its texels, seen through a sampler.
    #[Swag.Inline]
    mtd const sample(sampler: SamplerSlot, at: F32x2, level = 0.0_f32)->F32x4 => Swag.Shader.sampleLevel(.texture(), sampler.sampler(), at, level)

    // Returns the size of level `level`, in texels.
    #[Swag.Inline]
    mtd const extent(level = 0_s32)->S32x2 => Swag.Shader.extent(.texture(), level)
}

// Reads a depth image in full-view pixels. A crop has a packed origin plus one.
func fetchPaneDepth(pane: Sampled, at: S32x2, origin: u32)->f32
{
    if origin == 0
    {
        return pane.fetch(at).x
    }

    let packed = origin - 1
    let local  = at - cast(S32x2, [packed & 0xFFFF, packed >> 16])
    return Swag.vecAny(local < 0) or Swag.vecAny(local >= pane.extent()) ? 1.0_f32 : pane.fetch(local).x
}

impl SampledCube
{
    // Returns whether there are images.
    #[Swag.Inline]
    mtd const exists()->bool => .descriptor != 0

    // Returns the images, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const texture()->*const Swag.Shader.TextureCube => Swag.Shader.textureCube(TableSet, TextureTable, .descriptor)

    // Returns level `level` along `direction`, seen from the center through a sampler.
    #[Swag.Inline]
    mtd const sample(sampler: SamplerSlot, direction: F32x3, level = 0.0_f32)->F32x4 => Swag.Shader.sampleLevel(.texture(), sampler.sampler(), direction, level)
}

impl SampledVolume
{
    // Returns the image, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const texture()->*const Swag.Shader.Texture3D => Swag.Shader.texture3D(TableSet, TextureTable, .descriptor)
}

impl VolumeTexels
{
    // Returns the image, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const image()->*Swag.Shader.Image3D => Swag.Shader.image3D(TableSet, ImageTable, .descriptor, Format)
}

impl SamplerSlot
{
    // Returns the sampler, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const sampler()->*const Swag.Shader.Sampler => samplerAt(.descriptor)
}

impl Texels
{
    // Returns whether there is an image.
    #[Swag.Inline]
    mtd const exists()->bool => .descriptor != 0

    // Returns the image, for the functions of [[Swag.Shader]].
    #[Swag.Inline]
    mtd const image()->*Swag.Shader.Image2D => imageAt!{Format}(.descriptor)
}

impl ConstElements
{
    // Returns whether there is a buffer.
    #[Swag.Inline]
    mtd const exists()->bool => .descriptor != 0

    // Returns the first of all the elements.
    #[Swag.Inline]
    mtd const items()->[*] const T => bufferAt!{T}(.descriptor)

    // Returns the element at `at`, which must be in the buffer.
    #[Swag.Inline]
    mtd const opIndex(at: u32)->T => .items()[at]

    // Returns the place of the element at `at`, to read a part of it.
    #[Swag.Inline]
    mtd const opIndexPtr(at: u32)->*const T => .items() + at
}

impl Elements
{
    // Returns whether there is a buffer.
    #[Swag.Inline]
    mtd const exists()->bool => .descriptor != 0

    // Returns the first of all the elements.
    #[Swag.Inline]
    mtd const items()->[*] T => writableAt!{T}(.descriptor)

    // Returns the element at `at`, which must be in the buffer.
    #[Swag.Inline]
    mtd const opIndex(at: u32)->T => .items()[at]

    // Returns the place of the element at `at`, to change it.
    #[Swag.Inline]
    mtd const opIndexPtr(at: u32)->*T => .items() + at
}

// Returns the part of a rectangle of half extents `extent` that a point sees between the barn doors of the light: its least corner, then
// its greatest one. `receiver` is the point along the axes of the width and of the height, then in front of the rectangle. `doors` holds
// the cosine of their angle and their length. This is the visible rectangle of Unreal.
func barnDoorOpening(receiver: F32x3, extent, doors: F32x2)->F32x4
{
    let depth  = Swag.min(Swag.max(receiver.z, 0), doors.x * doors.y)
    let across = Swag.sqrt(Swag.max(1 - doors.x * doors.x, 0)) * depth / Swag.max(doors.x, 1e-4)
    let corner = extent + across
    let beyond = Swag.max(Swag.abs(receiver.xy) - corner, splat2(0))
    let hidden = beyond * (depth / Swag.max(receiver.z - depth, 1e-5)) - across
    let isHigh: F32x2 = [receiver.x > 0 ? 1 : 0, receiver.y > 0 ? 1 : 0]
    let low    = clamp(-extent + hidden * (1 - isHigh), -extent, extent)
    let high   = clamp(extent - hidden * isHigh, -extent, extent)
    return [low.x, low.y, high.x, high.y]
}
