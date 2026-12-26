//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8 intra prediction.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

const VP8_PRED_DC      = 0_u8
const VP8_PRED_TM      = 1_u8
const VP8_PRED_VE      = 2_u8
const VP8_PRED_HE      = 3_u8
const VP8_PRED_RD      = 4_u8
const VP8_PRED_VR      = 5_u8
const VP8_PRED_LD      = 6_u8
const VP8_PRED_VL      = 7_u8
const VP8_PRED_HD      = 8_u8
const VP8_PRED_HU      = 9_u8
const VP8_PRED_DC_TOP  = 10_u8
const VP8_PRED_DC_LEFT = 11_u8
const VP8_PRED_DC_NONE = 12_u8

func vp8TopLeftPredictor(mbX, mbY: s32, predictor: u8)->u8
{
    if predictor != VP8_PRED_DC
    {
        return predictor
    }

    if mbX == 0
    {
        return mbY == 0 ? VP8_PRED_DC_NONE : VP8_PRED_DC_LEFT
    }

    return mbY == 0 ? VP8_PRED_DC_TOP : VP8_PRED_DC
}

func vp8Average2(a, b: s32)->u8 => cast(u8, ((a + b + 1) / 2))

func vp8Average3(a, b, c: s32)->u8 => cast(u8, ((a + 2 * b + c + 2) / 4))

// Bytes between two rows of the work area of a macroblock.
const VP8_YBR_STRIDE = 32_u64

func vp8Predict4(decoder: *Vp8Decoder, y, x: s32, predictor: u8)
{
    using Math.Simd

    // The four rows of the block follow the row above it, whose samples start one to its left.
    const Stride = VP8_YBR_STRIDE
    const Body   = Stride + 1
    let corner = cast(u64, y - 1) * Stride + cast(u64, x - 1)
    let block  = Slice.asMutableBytes(decoder.ybr)[corner until corner + 4 * Stride + 9]

    #[Swag.Inline]
    func writeRow(block: [..] u8, row: u64, a, b, c, d: u8)
    {
        Slice.storeAt(block, Body + row * Stride, cast(u32, a) | cast(u32, b) << 8 | cast(u32, c) << 16 | cast(u32, d) << 24)
    }

    #[Swag.Inline]
    func fillRow(block: [..] u8, row: u64, sample: u8)
    {
        Slice.storeAt(block, Body + row * Stride, cast(u32, sample) * 0x01010101_u32)
    }

    // Each prediction mode loads only the neighbors it uses.
    switch predictor
    {
    case VP8_PRED_DC:
        let b     = cast(s32, block[1])
        let c     = cast(s32, block[2])
        let d     = cast(s32, block[3])
        let e     = cast(s32, block[4])
        let p     = cast(s32, block[Stride])
        let q     = cast(s32, block[2 * Stride])
        let r     = cast(s32, block[3 * Stride])
        let s     = cast(s32, block[4 * Stride])
        let total = 4 + b + c + d + e + p + q + r + s
        let value = cast(u8, total / 8)
        for j in 4_u64
        {
            fillRow(block, j, value)
        }

    case VP8_PRED_TM:
        let a     = cast(s32, block[0])
        let bytes = cast #bit(U8x16, splat(Slice.loadAt!{u32}(block, 1)))
        let upper = cast #bit(S16x8, widenLow(bytes)) - cast(s16, a)
        let zero  = splat(0_s16)
        for j in 4_u64
        {
            let side = cast(s16, block[(j + 1) * Stride])
            Slice.storeAt(block, Body + j * Stride, cast #bit(U32x4, packUnsigned(upper + side, zero))[0])
        }

    case VP8_PRED_VE:
        let a   = cast(s32, block[0])
        let b   = cast(s32, block[1])
        let c   = cast(s32, block[2])
        let d   = cast(s32, block[3])
        let e   = cast(s32, block[4])
        let f   = cast(s32, block[5])
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        let cde = vp8Average3(c, d, e)
        let def = vp8Average3(d, e, f)
        for j in 4_u64
        {
            writeRow(block, j, abc, bcd, cde, def)
        }

    case VP8_PRED_HE:
        let a   = cast(s32, block[0])
        let p   = cast(s32, block[Stride])
        let q   = cast(s32, block[2 * Stride])
        let r   = cast(s32, block[3 * Stride])
        let s   = cast(s32, block[4 * Stride])
        let apq = vp8Average3(a, p, q)
        let pqr = vp8Average3(p, q, r)
        let qrs = vp8Average3(q, r, s)
        let rss = vp8Average3(r, s, s)
        fillRow(block, 0, apq)
        fillRow(block, 1, pqr)
        fillRow(block, 2, qrs)
        fillRow(block, 3, rss)

    case VP8_PRED_RD:
        let a   = cast(s32, block[0])
        let b   = cast(s32, block[1])
        let c   = cast(s32, block[2])
        let d   = cast(s32, block[3])
        let e   = cast(s32, block[4])
        let p   = cast(s32, block[Stride])
        let q   = cast(s32, block[2 * Stride])
        let r   = cast(s32, block[3 * Stride])
        let s   = cast(s32, block[4 * Stride])
        let srq = vp8Average3(s, r, q)
        let rqp = vp8Average3(r, q, p)
        let qpa = vp8Average3(q, p, a)
        let pab = vp8Average3(p, a, b)
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        let cde = vp8Average3(c, d, e)
        writeRow(block, 0, pab, abc, bcd, cde)
        writeRow(block, 1, qpa, pab, abc, bcd)
        writeRow(block, 2, rqp, qpa, pab, abc)
        writeRow(block, 3, srq, rqp, qpa, pab)

    case VP8_PRED_VR:
        let a   = cast(s32, block[0])
        let b   = cast(s32, block[1])
        let c   = cast(s32, block[2])
        let d   = cast(s32, block[3])
        let e   = cast(s32, block[4])
        let p   = cast(s32, block[Stride])
        let q   = cast(s32, block[2 * Stride])
        let r   = cast(s32, block[3 * Stride])
        let ab  = vp8Average2(a, b)
        let bc  = vp8Average2(b, c)
        let cd  = vp8Average2(c, d)
        let de  = vp8Average2(d, e)
        let rqp = vp8Average3(r, q, p)
        let qpa = vp8Average3(q, p, a)
        let pab = vp8Average3(p, a, b)
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        let cde = vp8Average3(c, d, e)
        writeRow(block, 0, ab, bc, cd, de)
        writeRow(block, 1, pab, abc, bcd, cde)
        writeRow(block, 2, qpa, ab, bc, cd)
        writeRow(block, 3, rqp, pab, abc, bcd)

    case VP8_PRED_LD:
        let b    = cast(s32, block[1])
        let c    = cast(s32, block[2])
        let d    = cast(s32, block[3])
        let e    = cast(s32, block[4])
        let f    = cast(s32, block[5])
        let g    = cast(s32, block[6])
        let h    = cast(s32, block[7])
        let top7 = cast(s32, block[8])
        let abc  = vp8Average3(b, c, d)
        let bcd  = vp8Average3(c, d, e)
        let cde  = vp8Average3(d, e, f)
        let def  = vp8Average3(e, f, g)
        let efg  = vp8Average3(f, g, h)
        let fgh  = vp8Average3(g, h, top7)
        let ghh  = vp8Average3(h, top7, top7)
        writeRow(block, 0, abc, bcd, cde, def)
        writeRow(block, 1, bcd, cde, def, efg)
        writeRow(block, 2, cde, def, efg, fgh)
        writeRow(block, 3, def, efg, fgh, ghh)

    case VP8_PRED_VL:
        let b    = cast(s32, block[1])
        let c    = cast(s32, block[2])
        let d    = cast(s32, block[3])
        let e    = cast(s32, block[4])
        let f    = cast(s32, block[5])
        let g    = cast(s32, block[6])
        let h    = cast(s32, block[7])
        let top7 = cast(s32, block[8])
        let ab   = vp8Average2(b, c)
        let bc   = vp8Average2(c, d)
        let cd   = vp8Average2(d, e)
        let de   = vp8Average2(e, f)
        let abc  = vp8Average3(b, c, d)
        let bcd  = vp8Average3(c, d, e)
        let cde  = vp8Average3(d, e, f)
        let def  = vp8Average3(e, f, g)
        let efg  = vp8Average3(f, g, h)
        let fgh  = vp8Average3(g, h, top7)
        writeRow(block, 0, ab, bc, cd, de)
        writeRow(block, 1, abc, bcd, cde, def)
        writeRow(block, 2, bc, cd, de, efg)
        writeRow(block, 3, bcd, cde, def, fgh)

    case VP8_PRED_HD:
        let a   = cast(s32, block[0])
        let b   = cast(s32, block[1])
        let c   = cast(s32, block[2])
        let d   = cast(s32, block[3])
        let p   = cast(s32, block[Stride])
        let q   = cast(s32, block[2 * Stride])
        let r   = cast(s32, block[3 * Stride])
        let s   = cast(s32, block[4 * Stride])
        let sr  = vp8Average2(s, r)
        let rq  = vp8Average2(r, q)
        let qp  = vp8Average2(q, p)
        let pa  = vp8Average2(p, a)
        let srq = vp8Average3(s, r, q)
        let rqp = vp8Average3(r, q, p)
        let qpa = vp8Average3(q, p, a)
        let pab = vp8Average3(p, a, b)
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        writeRow(block, 0, pa, pab, abc, bcd)
        writeRow(block, 1, qp, qpa, pa, pab)
        writeRow(block, 2, rq, rqp, qp, qpa)
        writeRow(block, 3, sr, srq, rq, rqp)

    case VP8_PRED_HU:
        let p   = cast(s32, block[Stride])
        let q   = cast(s32, block[2 * Stride])
        let r   = cast(s32, block[3 * Stride])
        let s   = cast(s32, block[4 * Stride])
        let pq  = vp8Average2(p, q)
        let qr  = vp8Average2(q, r)
        let rs  = vp8Average2(r, s)
        let pqr = vp8Average3(p, q, r)
        let qrs = vp8Average3(q, r, s)
        let rss = vp8Average3(r, s, s)
        writeRow(block, 0, pq, pqr, qr, qrs)
        writeRow(block, 1, qr, qrs, rs, rss)
        writeRow(block, 2, rs, rss, cast(u8, s), cast(u8, s))
        fillRow(block, 3, cast(u8, s))
    }
}

// Predicts a square block of `SIZE` samples a side, either 8 or 16.
func vp8PredictLarge!{SIZE: u64}(decoder: *Vp8Decoder, y, x: s32, predictor: u8)
{
    using Math.Simd

    // The rows of the block follow the row above it, whose samples start one to its left.
    const Stride = VP8_YBR_STRIDE
    const Body   = Stride + 1
    let corner = cast(u64, y - 1) * Stride + cast(u64, x - 1)
    let block  = Slice.asMutableBytes(decoder.ybr)[corner until corner + SIZE * Stride + SIZE + 1]

    #[Swag.Inline]
    func storeRow(block: [..] u8, row: u64, pixels: U8x16)
    {
        #static if SIZE == 16
        {
            Slice.storeAt(block, Body + row * Stride, pixels)
        }
        else
        {
            Slice.storeAt(block, Body + row * Stride, cast #bit(U64x2, pixels)[0])
        }
    }

    #[Swag.Inline]
    func fillBlock(block: [..] u8, value: u8)
    {
        let pixels = splat(value)
        for row in SIZE
        {
            storeRow(block, row, pixels)
        }
    }

    // The samples above the block, a row that one register holds.
    #[Swag.Inline]
    func loadAbove(block: [..] const u8)->U8x16
    {
        #static if SIZE == 16
        {
            return Slice.loadAt!{U8x16}(block, 1)
        }
        else
        {
            return cast #bit(U8x16, splat(Slice.loadAt!{u64}(block, 1)))
        }
    }

    #[Swag.Inline]
    func sumAbove(block: [..] const u8)->u32
    {
        let total = sumAbsoluteDifferences(loadAbove(block), splat(0_u8))

        // An eight-sample row fills the register twice.
        return SIZE == 16 ? total : total / 2
    }

    // The samples left of the block, one per row.
    #[Swag.Inline]
    func sumLeft(block: [..] const u8)->u32
    {
        var total = 0_u32
        for row in SIZE
        {
            total += block[(row + 1) * Stride]
        }

        return total
    }

    // Averages divide by a power of two: the block has eight or sixteen samples a side.
    const SizeLog2 = SIZE == 16 ? 4_u32 : 3_u32
    const Half     = cast(u32, SIZE) / 2
    switch predictor
    {
    case VP8_PRED_DC:
        let total = 2 * Half + sumAbove(block) + sumLeft(block)
        fillBlock(block, cast(u8, total >> (SizeLog2 + 1)))

    case VP8_PRED_TM:
        let bytes  = loadAbove(block)
        let corner = cast(s16, block[0])
        let low    = cast #bit(S16x8, widenLow(bytes)) - corner
        let high   = cast #bit(S16x8, widenHigh(bytes)) - corner
        for row in SIZE
        {
            let left = cast(s16, block[(row + 1) * Stride])
            storeRow(block, row, packUnsigned(low + left, high + left))
        }

    case VP8_PRED_VE:
        let pixels = loadAbove(block)
        for row in SIZE
        {
            storeRow(block, row, pixels)
        }

    case VP8_PRED_HE:
        for row in SIZE
        {
            storeRow(block, row, splat(block[(row + 1) * Stride]))
        }

    case VP8_PRED_DC_TOP:
        fillBlock(block, cast(u8, (Half + sumLeft(block)) >> SizeLog2))

    case VP8_PRED_DC_LEFT:
        fillBlock(block, cast(u8, (Half + sumAbove(block)) >> SizeLog2))

    case VP8_PRED_DC_NONE:
        fillBlock(block, 0x80)
    }
}

func vp8ParsePredY16(decoder: *Vp8Decoder, mbX: s32)
{
    let partition = ref decoder.firstPart
    var predictor: u8
    if not partition.readBit(156)
    {
        predictor = partition.readBit(163) ? VP8_PRED_VE : VP8_PRED_DC
    }
    else if not partition.readBit(128)
    {
        predictor = VP8_PRED_HE
    }
    else
    {
        predictor = VP8_PRED_TM
    }

    let modes: [4] u8 = [predictor, predictor, predictor, predictor]
    decoder.upMb[mbX].predictor = modes
    decoder.leftMb.predictor    = modes

    decoder.predY16 = predictor
}

func vp8ParsePredC8(decoder: *Vp8Decoder)
{
    let partition = ref decoder.firstPart
    if not partition.readBit(142)
    {
        decoder.predC8 = VP8_PRED_DC
    }
    else if not partition.readBit(114)
    {
        decoder.predC8 = VP8_PRED_VE
    }
    else if not partition.readBit(183)
    {
        decoder.predC8 = VP8_PRED_HE
    }
    else
    {
        decoder.predC8 = VP8_PRED_TM
    }
}

#[Swag.Inline]
func vp8ReadPredY4(partition: *Vp8Partition, probabilities: [..] const u8)->u8
{
    let probability = probabilities[0 until 9]
    if not partition.readBit(probability[0])
    {
        return VP8_PRED_DC
    }

    if not partition.readBit(probability[1])
    {
        return VP8_PRED_TM
    }

    if not partition.readBit(probability[2])
    {
        return VP8_PRED_VE
    }

    if not partition.readBit(probability[3])
    {
        if not partition.readBit(probability[4])
        {
            return VP8_PRED_HE
        }

        return partition.readBit(probability[5]) ? VP8_PRED_VR : VP8_PRED_RD
    }

    if not partition.readBit(probability[6])
    {
        return VP8_PRED_LD
    }

    if not partition.readBit(probability[7])
    {
        return VP8_PRED_VL
    }

    return partition.readBit(probability[8]) ? VP8_PRED_HU : VP8_PRED_HD
}

func vp8ParsePredY4(decoder: *Vp8Decoder, mbX: s32)
{
    let partition = ref decoder.firstPart
    let upper     = ref decoder.upMb[mbX]
    var above     = upper.predictor
    for row in 4
    {
        var predictor = decoder.leftMb.predictor[row]
        for column in 4
        {
            // Each top mode has ten left contexts of nine probabilities.
            let context = cast(u64, above[column]) * 90 + cast(u64, predictor) * 9
            predictor     = vp8ReadPredY4(partition, VP8_PRED_PROB[context until context + 9])
            above[column] = predictor
        }

        decoder.predY4[row] = above
        decoder.leftMb.predictor[row] = predictor
    }

    upper.predictor = above
}
