#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

// The operations a material graph applies to its texels, once its parameters are known.
// Their values are part of the cooked texture programs.
enum TexelOperator: u8
{
    Constant     // `value`.
    Sample       // Image `a`, with the decoding of `SampleDecoding` in `b`.
    Add
    Subtract
    Multiply
    Divide
    Power
    Minimum
    Maximum
    Modulo
    Step           // One where `b` reaches `a`.
    Lerp           // From `a` to `b` by `c`.
    Select         // `b` where `a` is not zero, else `c`.
    SmoothStep     // From `a` to `b`, for `c`.
    Absolute
    Saturate
    Round
    Floor
    Ceiling
    Truncate
    Fraction
    Sign
    SquareRoot
    Sine
    Cosine
    Dot
    Cross
    Length
    Normalize
    Swizzle     // The lanes of `a` named by the bytes of `lanes`.
    Append      // The `offset` first lanes of `a`, then those of `b`.
    Coordinate  // Affine function of UV at the texel center. The set is in `a`.
}

enum SampleDecoding: u32
{
    Values
    TangentNormal
}

// Selects no lane of a swizzled value: the result is zero there.
const NoTexelLane = 4_u8

// One operation of a texel graph. Its operands are indices of earlier nodes.
//
// A value holds four lanes. A scalar fills them all, and a vector leaves zero after its width,
// so that every operation applies to whole values.
struct TexelNode
{
    operator: TexelOperator
    width:    u8 = 1
    offset:   u8
    lanes:    [4] u8
    a, b, c:  u32
    value:    Vector4
}

// A texture read by a texel graph.
struct TexelImage
{
    path:       String
    color:      bool     // Read as a color, which its file may encode.
    clamped:    bool     // Read without repeating outside one turn.
    coordinate: u32
    scale:      Vector2 = {1, 1}
    rotation:   f32     // Radians, as a texture transform counts them.
    offset:     Vector2
}

// An image computed from the texels of others: the graph, and the node it stores.
struct TexelProgram
{
    nodes:  Array!{TexelNode}
    images: Array!{TexelImage}
    result: u32
}

// Applies `node` to its operands. The same operations fold constants and compute texels.
#[Swag.Inline]
func texelOperation(node: *const TexelNode, a, b, c: Vector4)->Vector4
{
    var result: Vector4
    switch node.operator
    {
    case .Constant, .Sample, .Coordinate:
        return node.value

    case .Add:
        result = a + b

    case .Subtract:
        result = a - b

    case .Multiply:
        result = a * b

    case .Divide:
        result = {a.x / b.x, a.y / b.y, a.z / b.z, a.w / b.w}

    case .Power:

        // The slowest operation skips the lanes that nothing reads.
        let first = texelPower(a.x, b.x)
        result = node.width == 1 ? {first, first, first, first} :
                 {first, texelPower(a.y, b.y), node.width > 2 ? texelPower(a.z, b.z) : 0, node.width > 3 ? texelPower(a.w, b.w) : 0}

    case .Minimum:
        result = Vector4.min(a, b)

    case .Maximum:
        result = Vector4.max(a, b)

    case .Modulo:
        result = {texelModulo(a.x, b.x), texelModulo(a.y, b.y), texelModulo(a.z, b.z), texelModulo(a.w, b.w)}

    case .Step:
        result = {b.x >= a.x ? 1 : 0, b.y >= a.y ? 1 : 0, b.z >= a.z ? 1 : 0, b.w >= a.w ? 1 : 0}

    case .Lerp:
        result = a + (b - a) * c

    case .Select:
        result = {a.x != 0 ? b.x : c.x, a.y != 0 ? b.y : c.y, a.z != 0 ? b.z : c.z, a.w != 0 ? b.w : c.w}

    case .SmoothStep:
        result = {texelSmoothStep(a.x, b.x, c.x), texelSmoothStep(a.y, b.y, c.y),
                  texelSmoothStep(a.z, b.z, c.z), texelSmoothStep(a.w, b.w, c.w)}

    case .Absolute:
        result = a.absolute()

    case .Saturate:
        result = {Math.saturate(a.x), Math.saturate(a.y), Math.saturate(a.z), Math.saturate(a.w)}

    case .Round:
        result = {Math.floor(a.x + 0.5), Math.floor(a.y + 0.5), Math.floor(a.z + 0.5), Math.floor(a.w + 0.5)}

    case .Floor:
        result = {Math.floor(a.x), Math.floor(a.y), Math.floor(a.z), Math.floor(a.w)}

    case .Ceiling:
        result = {Math.ceil(a.x), Math.ceil(a.y), Math.ceil(a.z), Math.ceil(a.w)}

    case .Truncate:
        result = {Math.trunc(a.x), Math.trunc(a.y), Math.trunc(a.z), Math.trunc(a.w)}

    case .Fraction:
        result = {a.x - Math.floor(a.x), a.y - Math.floor(a.y), a.z - Math.floor(a.z), a.w - Math.floor(a.w)}

    case .Sign:
        result = a.sign()

    case .SquareRoot:
        result = {Math.sqrt(a.x), Math.sqrt(a.y), Math.sqrt(a.z), Math.sqrt(a.w)}

    case .Sine:
        result = {Math.sin(a.x), Math.sin(a.y), Math.sin(a.z), Math.sin(a.w)}

    case .Cosine:
        result = {Math.cos(a.x), Math.cos(a.y), Math.cos(a.z), Math.cos(a.w)}

    case .Dot:
        let total = a.dot(b)
        return {total, total, total, total}

    case .Cross:
        result = {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x, 0}

    case .Length:
        let size = a.length()
        return {size, size, size, size}

    case .Normalize:
        result = a * (1 / Math.sqrt(Math.max(a.lengthSquared(), 1e-16)))

    case .Swizzle:
        let source: [5] f32 = [a.x, a.y, a.z, a.w, 0]
        result = {source[node.lanes[0]], source[node.lanes[1]], source[node.lanes[2]], source[node.lanes[3]]}

    case .Append:
        let first  = [a.x, a.y, a.z, a.w]
        let second = [b.x, b.y, b.z, b.w]
        var lanes: [4] f32
        for lane in cast(u32, node.width)
        {
            lanes[lane] = lane < node.offset ? first[lane] : second[lane - node.offset]
        }

        result = {lanes[0], lanes[1], lanes[2], lanes[3]}
    }

    // Division and power leave no value in the lanes a vector does not have.
    switch node.width
    {
    case 2:  return {result.x, result.y, 0, 0}
    case 3:  return {result.x, result.y, result.z, 0}
    default: return result
    }
}

private func texelPower(base, exponent: f32)->f32  => base <= 2.980233e-8 ? 0 : Math.pow(base, exponent)
private func texelModulo(value, divisor: f32)->f32 => value - divisor * Math.trunc(value / divisor)

private func texelSmoothStep(low, high, value: f32)->f32
{
    let t = Math.saturate((value - low) / (high - low))
    return t * t * (3 - 2 * t)
}

impl TexelProgram
{
    // Identifies the image, whatever the path that led to its graph.
    mtd const key()->String
    {
        var result = Format.toString("texels%", .result)
        for ref image in .images
        {
            result += Format.toString("|%", image.path)
        }

        if not .hasOneLayout()
        {
            for ref image in .images
            {
                result += Format.toString("|%,%,%,%,%,%", cast(u32, image.clamped),
                                          cast #bit(u32, image.scale.x), cast #bit(u32, image.scale.y),
                                          cast #bit(u32, image.offset.x), cast #bit(u32, image.offset.y),
                                          cast #bit(u32, image.rotation))
            }
        }

        for ref node in .nodes
        {
            result += Format.toString("|%,%,%,%,%,%,%,%",
                                      cast(u32, node.operator),
                                      node.width,
                                      node.offset,
                                      Math.make32(node.lanes[0], node.lanes[1], node.lanes[2], node.lanes[3]),
                                      node.a,
                                      node.b,
                                      node.c,
                                      texelValueKey(node.value))
        }

        return #move result
    }

    // Leaves only what computes `root`, and its images.
    mtd const extracted(root: u32)->TexelProgram
    {
        var used: Array!{bool}
        used.resize(.nodes.count)
        used[root] = true
        var result: TexelProgram
        for step in root + 1
        {
            let index = root - step
            if used[index]
            {
                let node     = ref .nodes[index]
                let operands = [node.a, node.b, node.c]
                for place in texelOperandCount(node.operator)
                {
                    used[operands[place]] = true
                }
            }
        }

        var places, imagePlaces: Array!{u32}
        places.resize(.nodes.count)
        for _ in .images.count
        {
            imagePlaces.add(Swag.U32.Max)
        }

        for index in root + 1 where used[index]
        {
            var node = .nodes[index]
            if node.operator == .Sample
            {
                if imagePlaces[node.a] == Swag.U32.Max
                {
                    imagePlaces[node.a] = cast(u32, result.images.count)
                    result.images.add(.images[node.a])
                }

                node.a = imagePlaces[node.a]
            }
            else if node.operator != .Coordinate
            {
                node.a = places[node.a]
                node.b = places[node.b]
                node.c = places[node.c]
            }

            places[index] = cast(u32, result.nodes.count)
            result.nodes.add(node)
        }

        result.result = places[root]
        return #move result
    }

    // Reports whether every texture and coordinate of the graph reads the same set.
    mtd const hasOneSet()->bool
    {
        if .images.isEmpty()
        {
            return false
        }

        let set = .images[0].coordinate
        for ref node in .nodes where node.operator == .Coordinate
        {
            if node.a != set
            {
                return false
            }
        }

        for ref image in .images
        {
            if image.coordinate != set
            {
                return false
            }
        }

        return true
    }

    // Reports whether one image can hold the result: its textures share a single layout.
    mtd const hasOneLayout()->bool
    {
        for ref node in .nodes where node.operator == .Coordinate
        {
            if .images.isEmpty() or .images[0].coordinate != node.a or
               .images[0].scale != (Vector2{1, 1}) or .images[0].rotation != 0 or .images[0].offset != (Vector2{0, 0})
            {
                return false
            }
        }

        for ref image in .images
        {
            let first = ref .images[0]
            if image.coordinate != first.coordinate or
               image.clamped != first.clamped or
               image.scale != first.scale or
               image.rotation != first.rotation or
               image.offset != first.offset
            {
                return false
            }
        }

        return true
    }
}

func texelOperandCount(operator: TexelOperator)->u32
{
    switch operator
    {
    case .Constant, .Sample, .Coordinate: return 0
    case .Lerp, .Select, .SmoothStep: return 3

    case .Add, .Subtract, .Multiply, .Divide, .Power, .Minimum,
         .Maximum, .Modulo, .Step, .Dot, .Cross, .Append:
        return 2

    default: return 1
    }
}

private func texelValueKey(value: Vector4)->String
{
    return Format.toString("%,%,%,%", cast #bit(u32, value.x), cast #bit(u32, value.y), cast #bit(u32, value.z), cast #bit(u32, value.w))
}

// What the bands of [[computeTexels]] share.
private struct TexelJob
{
    program:       *const TexelProgram
    images:        [..] const SourceTexture = []
    axes:          Array!{struct {u, v: Vector2}}     // Of each image, when the program places them itself.
    width, height: u64
    usage:         ImageUsage
    resampled:     bool
    linear:        [256] f32
    even:          [256] f32
    shades:        Array!{u8}
}

// Computes the texels of `program` from its images, one per entry of `program.images`.
//
// The result covers the largest image. The others are magnified with the wrapping filter a
// repeated texture has.
func computeTexels(program: *const TexelProgram, images: [..] const SourceTexture, usage: ImageUsage, side = 0_s32)->Pixel.Image fail
{
    const BandRows = 16_u64
    let resampled = not program.hasOneLayout()
    var width, height = 1_s32
    for ref texture in images
    {
        width  = Math.max(width, texture.image.width)
        height = Math.max(height, texture.image.height)
    }

    var job = TexelJob{program: program, images: images, usage: usage, resampled: resampled}
    if resampled
    {
        for ref image in program.images
        {
            let cosine = Math.cos(image.rotation)
            let sine   = Math.sin(image.rotation)
            job.axes.add({u: {cosine * image.scale.x, sine * image.scale.y}, v: {-sine * image.scale.x, cosine * image.scale.y}})
        }

        width  = composedSide(program, width)
        height = composedSide(program, height)
        if side > 0
        {
            width  = Math.min(width, side)
            height = Math.min(height, side)
        }
    }

    for code in job.linear.count
    {
        job.linear[code] = Pixel.Color{r: cast(u8, code)}.toLinear().x
        job.even[code]   = code / 255.0
    }

    // The curve of a byte costs more than the graph. These steps are finer than any of its codes.
    if usage == .Color or usage == .ShaderColor
    {
        job.shades.resize(ShadeCount)
        for index in ShadeCount
        {
            job.shades[index] = Pixel.linearToSrgbByte(cast(f32, index) / (ShadeCount - 1))
        }
    }

    job.width  = cast(u64, width)
    job.height = cast(u64, height)
    var result = Pixel.Image.create(width, height, .RGBA8)
    let bands  = Swag.partsOf(result.pixels.toSlice(), BandRows * job.width * 4)
    let shared = ref job
    try parallel for |const shared, const bands| band in bands.count()
    {
        try computeTexelRows(shared, band * BandRows, bands[band])
    }

    return #move result
}

// Computes the rows of `job` from `firstRow` that `pixels` holds.
private func computeTexelRows(job: *const TexelJob, firstRow: u64, pixels: [..] u8) fail
{
    // A short run keeps every register in the cache, and the operator out of the inner loop.
    const Run = 128_u64
    let program = job.program
    let width   = job.width
    let height  = job.height
    var registers: Array!{Vector4}
    registers.resize(program.nodes.count * Run)
    for ref node, index in program.nodes where node.operator == .Constant
    {
        for place in Run
        {
            registers[index * Run + place] = node.value
        }
    }

    for y in firstRow until firstRow + pixels.count / (width * 4)
    {
        try checkCancellation()
        for run in (width + Run - 1) / Run
        {
            let start = run * Run
            let count = Math.min(Run, width - start)
            for ref node, index in program.nodes where node.operator != .Constant
            {
                let output = registers.toSlice()[index * Run until index * Run + count]
                if node.operator == .Coordinate
                {
                    let v = 1 - (cast(f32, y) + 0.5) / cast(f32, height)
                    for place in count
                    {
                        let u = (cast(f32, start + place) + 0.5) / cast(f32, width)
                        let t = node.value.x * u + node.value.y * v + node.value.z
                        output[place] = {t, t, t, t}
                    }

                    continue
                }

                if node.operator == .Sample
                {
                    let texture = ref job.images[node.a]
                    let codes   = Swag.makeSlice(cast([*] const f32, texture.srgb ? ref job.linear[0] : ref job.even[0]), 256)
                    if not job.resampled
                    {
                        for place in count
                        {
                            output[place] = decodeTexel(texture, alignedTexel(texture, start + place, y, cast(s32, width), cast(s32, height), codes), node.b)
                        }

                        continue
                    }

                    let image = ref program.images[node.a]
                    let axes  = ref job.axes[node.a]
                    let v     = 1 - (cast(f32, y) + 0.5) / cast(f32, height)
                    for place in count
                    {
                        let u  = (cast(f32, start + place) + 0.5) / cast(f32, width)
                        let uv = Vector2{axes.u.x * u + axes.u.y * v + image.offset.x, axes.v.x * u + axes.v.y * v + image.offset.y}
                        output[place] = decodeTexel(texture, sampleTexel(texture, uv, image.clamped, codes), node.b)
                    }

                    continue
                }

                let a = registers.toSlice()[node.a * Run until node.a * Run + count]
                let b = registers.toSlice()[node.b * Run until node.b * Run + count]
                let c = registers.toSlice()[node.c * Run until node.c * Run + count]
                for place in count
                {
                    output[place] = texelOperation(node, a[place], b[place], c[place])
                }
            }

            let values = registers.toSlice()[program.result * Run until program.result * Run + count]
            for place in count
            {
                let at    = ((y - firstRow) * width + start + place) * 4
                let texel = encodeTexel(values[place], job.usage, job.shades.toSlice())
                pixels[at]     = texel[0]
                pixels[at + 1] = texel[1]
                pixels[at + 2] = texel[2]
                pixels[at + 3] = 255
            }
        }
    }
}

// Side of an image composed from textures of `side` texels: a repeated texture keeps more of
// them, within a bound.
func composedSide(program: *const TexelProgram, side: s32)->s32
{
    var repeats: f32 = 1
    for ref image in program.images
    {
        repeats = Math.max(repeats, Math.max(Math.abs(image.scale.x), Math.abs(image.scale.y)))
    }

    return cast(s32, Math.min(cast(f32, side) * Math.ceil(repeats), cast(f32, Math.max(2048, side))))
}

// The texel of an image as large as the result, or magnified into it.
private func alignedTexel(texture: *const SourceTexture, x, y: u64, width, height: s32, codes: [..] const f32)->Vector4
{
    let image = ref texture.image
    if image.width == width and image.height == height
    {
        return readTexel(image, x, y, codes)
    }

    // Texel centers, so that a power of two of the size keeps its phase.
    let across = (cast(f32, x) + 0.5) * image.width / width - 0.5
    let down   = (cast(f32, y) + 0.5) * image.height / height - 0.5
    return filterTexels(image, across, down, false, codes)
}

// The texel of an image at the coordinates `uv`.
private func sampleTexel(texture: *const SourceTexture, uv: Vector2, clamped: bool, codes: [..] const f32)->Vector4
{
    let image = ref texture.image
    let u     = clamped ? Math.saturate(uv.x) : uv.x - Math.floor(uv.x)
    let v     = clamped ? Math.saturate(uv.y) : uv.y - Math.floor(uv.y)
    return filterTexels(image, u * image.width - 0.5, (1 - v) * image.height - 0.5, clamped, codes)
}

private func filterTexels(image: *const Pixel.Image, across, down: f32, clamped: bool, codes: [..] const f32)->Vector4
{
    let left = Math.floor(across)
    let top  = Math.floor(down)
    let x0   = texelPlace(cast(s32, left), image.width, clamped)
    let y0   = texelPlace(cast(s32, top), image.height, clamped)
    let x1   = texelPlace(cast(s32, left) + 1, image.width, clamped)
    let y1   = texelPlace(cast(s32, top) + 1, image.height, clamped)
    let upper = Vector4.lerp(readTexel(image, x0, y0, codes), readTexel(image, x1, y0, codes), across - left)
    let lower = Vector4.lerp(readTexel(image, x0, y1, codes), readTexel(image, x1, y1, codes), across - left)
    return Vector4.lerp(upper, lower, down - top)
}

private func texelPlace(place, size: s32, clamped: bool)->u64
    => cast(u64, clamped ? Math.clamp(place, 0, size - 1) : (place + size) % size)

private func decodeTexel(texture: *const SourceTexture, sampled: Vector4, decoding: u32)->Vector4
{
    var value = sampled
    if texture.flipGreen
    {
        value.y = 1 - value.y
    }

    if decoding != cast(u32, SampleDecoding.TangentNormal)
    {
        return value
    }

    // A normal map stores two components, and the third one follows from its unit length.
    let nx = value.x * 2 - 1
    let ny = value.y * 2 - 1
    return {nx, ny, Math.sqrt(Math.saturate(1 - nx * nx - ny * ny)), 1}
}

private func readTexel(image: *const Pixel.Image, x, y: u64, codes: [..] const f32)->Vector4
{
    let at = (y * cast(u64, image.width) + x) * 4
    return {codes[image.pixels[at]], codes[image.pixels[at + 1]], codes[image.pixels[at + 2]], image.pixels[at + 3] / 255.0}
}

private const ShadeCount = 65536_u64

private func shade(value: f32, shades: [..] const u8)->u8 => shades[cast(u64, Math.saturate(value) * (ShadeCount - 1) + 0.5)]

private func encodeTexel(value: Vector4, usage: ImageUsage, shades: [..] const u8)->[3] u8
{
    switch usage
    {
    case .Color, .ShaderColor:
        return [shade(value.x, shades), shade(value.y, shades), shade(value.z, shades)]

    case .Data, .LinearColor:
        return [texelByte(value.x), texelByte(value.y), texelByte(value.z)]

    case .Normal:

        // Unreal's green points down the image, and Prism's points up.
        let length = Math.sqrt(value.x * value.x + value.y * value.y + value.z * value.z)
        let scale  = length > 1e-6 ? 0.5 / length : 0
        return length > 1e-6 ? [texelByte(value.x * scale + 0.5), texelByte(0.5 - value.y * scale), texelByte(value.z * scale + 0.5)] :
               [128, 128, 255]
    }
}

private func texelByte(value: f32)->u8 => cast(u8, Math.saturate(value) * 255 + 0.5)
