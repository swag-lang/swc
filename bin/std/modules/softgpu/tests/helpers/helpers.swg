#global internal

using Swag, Core

<<<<<<< HEAD
// Returns the number of representable binary32 values between `a` and `b`.
//
// Two NaNs are at distance 0, and so are equal infinities. A NaN or an infinity against a
// different kind of value is infinitely far away, so a known answer that is non-finite must be
// matched exactly.
func ulpDistance(a, b: f32)->u64
{
    func ordered(bits: u32)->s64
    {
        let magnitude = cast(s64, bits & Det.AbsMask)
        return (bits & Det.SignBit) != 0 ? -magnitude : magnitude
    }

    let ab   = Det.bitsOf(a)
    let bb   = Det.bitsOf(b)
    let aNan = Det.isNanBits(ab)
    let bNan = Det.isNanBits(bb)
    if aNan or bNan
    {
        return aNan and bNan ? 0 : Swag.U64.Max
    }

    if Det.isInfBits(ab) != Det.isInfBits(bb)
    {
        return Swag.U64.Max
    }

    let delta = ordered(ab) - ordered(bb)
    return cast(u64, delta < 0 ? -delta : delta)
}

// Stops the test with the offending arguments when `got` is more than `maxUlp` away from `expected`.
func requireNear(name: string, got, expected: f32, maxUlp: u64, args: ...)
{
    let distance = ulpDistance(got, expected)
    if distance > maxUlp
    {
        Console.print(name, " args=", args, " got=", got, " (", Format.toString("%", Det.bitsOf(got)), ") expected=", expected, " ulp=", distance, "\n")
        Swag.require(false)
    }
}

// Checks `[input, expected]` pairs of bit patterns against a unary function.
func checkUnary(name: string, vectors: [..] const u32, f: func(f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 1 < vectors.count
    {
        let x = Det.f32FromBits(vectors[i])
        requireNear(name, f(x), Det.f32FromBits(vectors[i + 1]), maxUlp, x)
        i += 2
    }
}

// Checks `[a, b, expected]` triples of bit patterns against a binary function.
func checkBinary(name: string, vectors: [..] const u32, f: func(f32, f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 2 < vectors.count
    {
        let a = Det.f32FromBits(vectors[i])
        let b = Det.f32FromBits(vectors[i + 1])
        requireNear(name, f(a, b), Det.f32FromBits(vectors[i + 2]), maxUlp, a, b)
        i += 3
    }
}

// Checks `[a, b, c, expected]` quadruples of bit patterns against a ternary function.
func checkTernary(name: string, vectors: [..] const u32, f: func(f32, f32, f32)->f32, maxUlp: u64)
{
    var i = 0_u64
    while i + 3 < vectors.count
    {
        let a = Det.f32FromBits(vectors[i])
        let b = Det.f32FromBits(vectors[i + 1])
        let c = Det.f32FromBits(vectors[i + 2])
        requireNear(name, f(a, b, c), Det.f32FromBits(vectors[i + 3]), maxUlp, a, b, c)
        i += 4
    }
}

// Deterministic generator of bit patterns, identical on every host.
struct Lcg
{
    state: u32
}

impl Lcg
{
    // Returns the next 32 bits of the sequence.
    #[Swag.Safety(.Overflow, false)]
    mtd next()->u32
    {
        .state = .state * 1664525 + 1013904223
        return .state
    }

    // Returns a binary32 whose bits are uniformly random, NaN and infinity included.
    mtd nextAny()->f32 => Det.f32FromBits(.next())

    // Returns a finite binary32 between `-limit` and `limit`, uniformly spaced.
    mtd nextRange(limit: f32)->f32
    {
        let unit = cast(f32, .next() >> 8) * (1.0 / 16777216.0)
        return (unit * 2.0 - 1.0) * limit
    }
}

// Folds bit patterns into a 64-bit FNV-1a hash, mapping every NaN to the canonical one.
struct Hash
{
    state: u64 = 0xCBF29CE484222325
}

impl Hash
{
    // Mixes a 32-bit value into the hash, least significant byte first.
    #[Swag.Safety(.Overflow, false)]
    mtd mix(value: u32)
    {
        for i in 0 until 4
        {
            .state ^= cast(u64, (value >> cast(u32, i * 8)) & 0xFF)
            .state *= 0x100000001B3
        }
    }

    // Mixes the bits of a binary32, canonicalizing NaN.
    mtd mixFloat(value: f32)
    {
        let bits = Det.bitsOf(value)
        .mix(Det.isNanBits(bits) ? Det.NanBits : bits)
    }
}

// Returns the hash of `f` over `count` arguments drawn from every interesting range in turn.
func hashUnary(f: func(f32)->f32, count: u32, seed: u32)->u64
{
    var lcg = Lcg{seed}
    var hash: Hash
    for i in 0 until count
    {
        var x: f32
        switch i % 6
        {
        case 0:  x = lcg.nextAny()
        case 1:  x = lcg.nextRange(1.0)
        case 2:  x = lcg.nextRange(8.0)
        case 3:  x = lcg.nextRange(100.0)
        case 4:  x = Det.f32FromBits(lcg.next() & 0x7FFFFFFF)
        default: x = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 90) - 45)
        }

        hash.mixFloat(x)
        hash.mixFloat(f(x))
    }

    return hash.state
}

// Returns the hash of `f` over `count` pairs of arguments.
func hashBinary(f: func(f32, f32)->f32, count: u32, seed: u32)->u64
{
    var lcg = Lcg{seed}
    var hash: Hash
    for i in 0 until count
    {
        var a: f32
        var b: f32
        switch i % 4
        {
        case 0:
            a = lcg.nextAny()
            b = lcg.nextAny()

        case 1:
            a = lcg.nextRange(8.0)
            b = lcg.nextRange(8.0)

        case 2:
            a = Det.f32FromBits(lcg.next() & 0x7FFFFFFF)
            b = lcg.nextRange(20.0)

        default:
            a = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 60) - 30)
            b = Det.ldexp(lcg.nextRange(1.0), cast(s32, lcg.next() % 20) - 10)
        }

        hash.mixFloat(a)
        hash.mixFloat(b)
        hash.mixFloat(f(a, b))
    }

    return hash.state
}

// Returns `value` as 16 hexadecimal digits, the way the recorded hashes are written.
func hex64(value: u64)->String
{
    let digits = "0123456789ABCDEF"
    var text: String
    var shift  = 60
    while shift >= 0
    {
        text.append(digits[cast(u64, (value >> cast(u64, shift)) & 15)])
        shift -= 4
    }

    return text
=======
// An attachment kept in memory, for exercising the rasterizer without a texture module.
//
// Normalized classes quantize to eight bits with round-to-nearest-even, so a stored value
// reads back as the number a GPU would.
struct MemoryAttachment
{
    w, h, sampleCount: u32
    class:   AttachmentFormat
    colors:  Array!{Math.Vector4}
    uints:   Array!{u32}
    depths:  Array!{f32}
    stencil: Array!{u8}
}

impl MemoryAttachment
{
    func create(w, h, samples: u32, class: AttachmentFormat = .Float32)->MemoryAttachment
    {
        var result: MemoryAttachment
        result.w           = w
        result.h           = h
        result.sampleCount = samples
        result.class       = class
        let count = cast(u64, w) * h * samples
        result.colors.resize(count)
        result.uints.resize(count * 4)
        result.depths.resize(count)
        result.stencil.resize(count)
        return result
    }

    mtd const slot(x, y, sample: u32)->u64 => (cast(u64, y) * .w + x) * .sampleCount + sample
}

func quantize(value: f32)->f32
{
    let clamped = saturate(value)
    return cast(f32, roundEven(clamped * 255.0)) / 255.0
}

impl IAttachment for MemoryAttachment
{
    mtd impl width()->u32   => .w
    mtd impl height()->u32  => .h
    mtd impl samples()->u32 => .sampleCount
    mtd impl formatClass()->AttachmentFormat => .class

    mtd impl loadFloat(x, y, sample: u32)->Math.Vector4 => .colors[.slot(x, y, sample)]

    mtd impl storeFloat(x, y, sample: u32, value: Math.Vector4)
    {
        var stored = value
        if .class == .Unorm8 or .class == .Srgb8
        {
            stored = Math.Vector4{quantize(value.x), quantize(value.y), quantize(value.z), quantize(value.w)}
        }

        .colors[.slot(x, y, sample)] = stored
    }

    mtd impl loadUint(x, y, sample: u32)->[4] u32
    {
        let base = .slot(x, y, sample) * 4
        return [.uints[base], .uints[base + 1], .uints[base + 2], .uints[base + 3]]
    }

    mtd impl storeUint(x, y, sample: u32, value: [4] u32)
    {
        let base = .slot(x, y, sample) * 4
        for i in 4
        {
            .uints[base + i] = value[i]
        }
    }

    mtd impl loadDepth(x, y, sample: u32)->f32 => .depths[.slot(x, y, sample)]
    mtd impl storeDepth(x, y, sample: u32, value: f32) { .depths[.slot(x, y, sample)] = value }
    mtd impl loadStencil(x, y, sample: u32)->u8 => .stencil[.slot(x, y, sample)]
    mtd impl storeStencil(x, y, sample: u32, value: u8) { .stencil[.slot(x, y, sample)] = value }
}

// A fragment runner that shades every lane with one constant color, or with a varying.
struct SolidRunner
{
    color:       Math.Vector4
    fromVarying: bool     // Writes varying 0 instead of `color`.
    idColor:     bool     // Writes `(primitiveId + 1, frontFacing, sampleId, 1)` instead.
    quads:       u32      // Number of quads shaded.
    activeLanes: u32
    discardOdd:  bool     // Discards lanes of odd columns.
    depth:       f32
    writeDepth:  bool
    sampleMask:  u32 = 0xFFFFFFFF
    keep:        bool     // Records every quad.
    recorded:    Array!{FragmentQuad}
}

impl IFragmentRunner for SolidRunner
{
    mtd impl shade(quad: *FragmentQuad, result: *FragmentResult)
    {
        .quads += 1
        if .keep
        {
            .recorded.add(deref quad)
        }

        for lane in 4
        {
            let l = ref quad.lanes[lane]
            if l.active
            {
                .activeLanes += 1
            }

            var color = .color
            if .fromVarying
            {
                color = l.varyings[0]
            }

            if .idColor
            {
                color = Math.Vector4{cast(f32, quad.primitiveId + 1), l.frontFacing ? 1 : 0, cast(f32, quad.sampleId), 1}
            }

            for output in 4
            {
                result.lanes[lane].colors[output] = color
            }

            result.lanes[lane].sampleMask = .sampleMask
            if .discardOdd and (lane & 1)
            {
                result.lanes[lane].discarded = true
            }

            if .writeDepth
            {
                result.lanes[lane].writesDepth = true
                result.lanes[lane].depth       = .depth
            }
        }
    }
}

// Returns a vertex at clip position (`x`, `y`, `z`, `w`) carrying `color` in varying 0.
func vertex(x, y, z, w: f32, color: Math.Vector4 = {0, 0, 0, 0})->VertexOutput
{
    var result: VertexOutput
    result.position    = Math.Vector4{x, y, z, w}
    result.varyings[0] = color
    return result
}

// Returns a vertex at pixel (`px`, `py`) of a `size` by `size` target, at window depth `z`.
func pixelVertex(px, py: f32, size: f32, z: f32 = 0, color: Math.Vector4 = {0, 0, 0, 0})->VertexOutput
{
    return vertex(px / size * 2 - 1, py / size * 2 - 1, z, 1, color)
}

// Counts the written samples (`x` of the color is nonzero) in a single sample attachment.
func countWritten(target: *MemoryAttachment)->u32
{
    var total = 0_u32
    for y in target.h
    {
        for x in target.w
        {
            if target.colors[target.slot(x, y, 0)].x != 0
            {
                total += 1
            }
        }
    }

    return total
}

// Returns attachments over `color` alone.
func colorOnly(color: *MemoryAttachment)->Attachments
{
    var result: Attachments
    result.colors[0]  = cast(IAttachment, color)
    result.colorCount = 1
    return result
}

// Returns attachments over `color` and `depth`.
func colorAndDepth(color, depth: *MemoryAttachment)->Attachments
{
    var result = colorOnly(color)
    result.depth = cast(IAttachment, depth)
    return result
}

// Returns the red channel of pixel (`x`, `y`), sample zero.
func red(target: *MemoryAttachment, x, y: u32, sample: u32 = 0)->f32 => target.colors[target.slot(x, y, sample)].x

// Returns the additive blend state used to count how many times a pixel is shaded.
func countingBlend()->Raster.BlendState
{
    var blend: Raster.BlendState
    blend.enable   = true
    blend.srcColor = .One
    blend.dstColor = .One
    blend.srcAlpha = .One
    blend.dstAlpha = .One
    return blend
}

// Draws `vertices` and requires success.
func drawChecked(state: *const RasterState, vertices: [..] const VertexOutput, attachments: *const Attachments, runner: *SolidRunner)
{
    expect Raster.draw(state, vertices, attachments, cast(IFragmentRunner, runner))
}

// Returns two triangles covering the pixel rectangle from (`x0`, `y0`) to (`x1`, `y1`) of a `size` target at depth `z`.
func rectangle(size, x0, y0, x1, y1, z: f32, color: Math.Vector4 = {0, 0, 0, 0})->[6] VertexOutput
{
    let a = pixelVertex(x0, y0, size, z, color)
    let b = pixelVertex(x1, y0, size, z, color)
    let c = pixelVertex(x1, y1, size, z, color)
    let d = pixelVertex(x0, y1, size, z, color)
    return [a, b, c, a, c, d]
}

// Returns a target of `size` pixels with a depth attachment cleared to `clear`.
func depthTarget(size, samples: u32, clear: f32 = 1)->MemoryAttachment
{
    var depth = MemoryAttachment.create(size, size, samples)
    Raster.clearDepth(cast(IAttachment, depth), {}, clear)
    return depth
>>>>>>> worktree-agent-ad7916cdab24a8c26
}
