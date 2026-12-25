//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8 intra prediction.
//
#global namespace Webp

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

func vp8Predict4(decoder: *Vp8Decoder, y, x: s32, predictor: u8)
{
    using Math.Simd

    #[Swag.Inline]
    func writeRow(row: [*] u8, a, b, c, d: u8)
    {
        cast([*] u32, row)[0] = cast(u32, a) | cast(u32, b) << 8 | cast(u32, c) << 16 | cast(u32, d) << 24
    }

    // Each prediction mode loads only the neighbors it uses.
    let top  = cast([*] const u8, ref decoder.ybr[y - 1][x - 1])
    let left = cast([*] const u8, ref decoder.ybr[y][x - 1])
    const Stride = #sizeof(decoder.ybr[0])

    switch predictor
    {
    case VP8_PRED_DC:
        let b     = cast(s32, top[1])
        let c     = cast(s32, top[2])
        let d     = cast(s32, top[3])
        let e     = cast(s32, top[4])
        let p     = cast(s32, left[0])
        let q     = cast(s32, left[Stride])
        let r     = cast(s32, left[2 * Stride])
        let s     = cast(s32, left[3 * Stride])
        let total = 4 + b + c + d + e + p + q + r + s
        let value = cast(u32, (total / 8)) * 0x01010101_u32
        for j in 4
        {
            cast([*] u32, ref decoder.ybr[y + j][x])[0] = value
        }

    case VP8_PRED_TM:
        let a     = cast(s32, top[0])
        let bytes = cast #bit(U8x16, splat(cast([*] const u32, top + 1)[0]))
        let upper = cast #bit(S16x8, widenLow(bytes)) - cast(s16, a)
        let zero  = splat(0_s16)
        for j in 4
        {
            let side = cast(s16, left[j * Stride])
            storeLow4(ref decoder.ybr[y + j][x], packUnsigned(upper + side, zero))
        }

    case VP8_PRED_VE:
        let a   = cast(s32, top[0])
        let b   = cast(s32, top[1])
        let c   = cast(s32, top[2])
        let d   = cast(s32, top[3])
        let e   = cast(s32, top[4])
        let f   = cast(s32, top[5])
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        let cde = vp8Average3(c, d, e)
        let def = vp8Average3(d, e, f)
        for j in 4
        {
            writeRow(ref decoder.ybr[y + j][x], abc, bcd, cde, def)
        }

    case VP8_PRED_HE:
        let a   = cast(s32, top[0])
        let p   = cast(s32, left[0])
        let q   = cast(s32, left[Stride])
        let r   = cast(s32, left[2 * Stride])
        let s   = cast(s32, left[3 * Stride])
        let apq = vp8Average3(a, p, q)
        let pqr = vp8Average3(p, q, r)
        let qrs = vp8Average3(q, r, s)
        let rss = vp8Average3(r, s, s)
        cast([*] u32, ref decoder.ybr[y + 0][x])[0] = cast(u32, apq) * 0x01010101_u32
        cast([*] u32, ref decoder.ybr[y + 1][x])[0] = cast(u32, pqr) * 0x01010101_u32
        cast([*] u32, ref decoder.ybr[y + 2][x])[0] = cast(u32, qrs) * 0x01010101_u32
        cast([*] u32, ref decoder.ybr[y + 3][x])[0] = cast(u32, rss) * 0x01010101_u32

    case VP8_PRED_RD:
        let a   = cast(s32, top[0])
        let b   = cast(s32, top[1])
        let c   = cast(s32, top[2])
        let d   = cast(s32, top[3])
        let e   = cast(s32, top[4])
        let p   = cast(s32, left[0])
        let q   = cast(s32, left[Stride])
        let r   = cast(s32, left[2 * Stride])
        let s   = cast(s32, left[3 * Stride])
        let srq = vp8Average3(s, r, q)
        let rqp = vp8Average3(r, q, p)
        let qpa = vp8Average3(q, p, a)
        let pab = vp8Average3(p, a, b)
        let abc = vp8Average3(a, b, c)
        let bcd = vp8Average3(b, c, d)
        let cde = vp8Average3(c, d, e)
        writeRow(ref decoder.ybr[y + 0][x], pab, abc, bcd, cde)
        writeRow(ref decoder.ybr[y + 1][x], qpa, pab, abc, bcd)
        writeRow(ref decoder.ybr[y + 2][x], rqp, qpa, pab, abc)
        writeRow(ref decoder.ybr[y + 3][x], srq, rqp, qpa, pab)

    case VP8_PRED_VR:
        let a   = cast(s32, top[0])
        let b   = cast(s32, top[1])
        let c   = cast(s32, top[2])
        let d   = cast(s32, top[3])
        let e   = cast(s32, top[4])
        let p   = cast(s32, left[0])
        let q   = cast(s32, left[Stride])
        let r   = cast(s32, left[2 * Stride])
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
        writeRow(ref decoder.ybr[y + 0][x], ab, bc, cd, de)
        writeRow(ref decoder.ybr[y + 1][x], pab, abc, bcd, cde)
        writeRow(ref decoder.ybr[y + 2][x], qpa, ab, bc, cd)
        writeRow(ref decoder.ybr[y + 3][x], rqp, pab, abc, bcd)

    case VP8_PRED_LD:
        let b    = cast(s32, top[1])
        let c    = cast(s32, top[2])
        let d    = cast(s32, top[3])
        let e    = cast(s32, top[4])
        let f    = cast(s32, top[5])
        let g    = cast(s32, top[6])
        let h    = cast(s32, top[7])
        let top7 = cast(s32, top[8])
        let abc  = vp8Average3(b, c, d)
        let bcd  = vp8Average3(c, d, e)
        let cde  = vp8Average3(d, e, f)
        let def  = vp8Average3(e, f, g)
        let efg  = vp8Average3(f, g, h)
        let fgh  = vp8Average3(g, h, top7)
        let ghh  = vp8Average3(h, top7, top7)
        writeRow(ref decoder.ybr[y + 0][x], abc, bcd, cde, def)
        writeRow(ref decoder.ybr[y + 1][x], bcd, cde, def, efg)
        writeRow(ref decoder.ybr[y + 2][x], cde, def, efg, fgh)
        writeRow(ref decoder.ybr[y + 3][x], def, efg, fgh, ghh)

    case VP8_PRED_VL:
        let b    = cast(s32, top[1])
        let c    = cast(s32, top[2])
        let d    = cast(s32, top[3])
        let e    = cast(s32, top[4])
        let f    = cast(s32, top[5])
        let g    = cast(s32, top[6])
        let h    = cast(s32, top[7])
        let top7 = cast(s32, top[8])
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
        writeRow(ref decoder.ybr[y + 0][x], ab, bc, cd, de)
        writeRow(ref decoder.ybr[y + 1][x], abc, bcd, cde, def)
        writeRow(ref decoder.ybr[y + 2][x], bc, cd, de, efg)
        writeRow(ref decoder.ybr[y + 3][x], bcd, cde, def, fgh)

    case VP8_PRED_HD:
        let a   = cast(s32, top[0])
        let b   = cast(s32, top[1])
        let c   = cast(s32, top[2])
        let d   = cast(s32, top[3])
        let p   = cast(s32, left[0])
        let q   = cast(s32, left[Stride])
        let r   = cast(s32, left[2 * Stride])
        let s   = cast(s32, left[3 * Stride])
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
        writeRow(ref decoder.ybr[y + 0][x], pa, pab, abc, bcd)
        writeRow(ref decoder.ybr[y + 1][x], qp, qpa, pa, pab)
        writeRow(ref decoder.ybr[y + 2][x], rq, rqp, qp, qpa)
        writeRow(ref decoder.ybr[y + 3][x], sr, srq, rq, rqp)

    case VP8_PRED_HU:
        let p   = cast(s32, left[0])
        let q   = cast(s32, left[Stride])
        let r   = cast(s32, left[2 * Stride])
        let s   = cast(s32, left[3 * Stride])
        let pq  = vp8Average2(p, q)
        let qr  = vp8Average2(q, r)
        let rs  = vp8Average2(r, s)
        let pqr = vp8Average3(p, q, r)
        let qrs = vp8Average3(q, r, s)
        let rss = vp8Average3(r, s, s)
        writeRow(ref decoder.ybr[y + 0][x], pq, pqr, qr, qrs)
        writeRow(ref decoder.ybr[y + 1][x], qr, qrs, rs, rss)
        writeRow(ref decoder.ybr[y + 2][x], rs, rss, cast(u8, s), cast(u8, s))
        for i in 4
        {
            decoder.ybr[y + 3][x + i] = cast(u8, s)
        }
    }
}

func vp8PredictLarge(decoder: *Vp8Decoder, y, x, size: s32, predictor: u8)
{
    using Math.Simd

    #[Swag.Inline]
    func storeRow(destination: [*] u8, pixels: U8x16, size: s32)
    {
        if size == 16
        {
            store(destination, pixels)
        }
        else
        {
            storeLow8(destination, pixels)
        }
    }

    #[Swag.Inline]
    func fillBlock(decoder: *Vp8Decoder, y, x, size: s32, value: u8)
    {
        let pixels = splat(value)
        for row in size
        {
            storeRow(ref decoder.ybr[y + row][x], pixels, size)
        }
    }

    // The samples above the block, a row that one register holds.
    #[Swag.Inline]
    func sumAbove(decoder: *Vp8Decoder, y, x, size: s32)->u32
    {
        let above = cast([*] const u8, ref decoder.ybr[y - 1][x])
        let bytes = size == 16 ? load(above) : cast #bit(U8x16, cast(U64x2, [cast([*] const u64, above)[0], 0_u64]))
        return sumAbsoluteDifferences(bytes, splat(0_u8))
    }

    // The samples left of the block, one per row.
    #[Swag.Inline]
    func sumLeft(decoder: *Vp8Decoder, y, x, size: s32)->u32
    {
        const Stride = #sizeof(decoder.ybr[0])
        var left  = cast([*] const u8, ref decoder.ybr[y][x - 1])
        var total = 0_u32
        for size / 4
        {
            total += cast(u32, left[0]) + left[Stride] + left[2 * Stride] + left[3 * Stride]
            left  += 4 * Stride
        }

        return total
    }

    // Averages divide by a power of two: the block has eight or sixteen samples a side.
    let sizeLog2 = size == 16 ? 4_u32 : 3_u32
    switch predictor
    {
    case VP8_PRED_DC:
        let total = cast(u32, size) + sumAbove(decoder, y, x, size) + sumLeft(decoder, y, x, size)
        let value = cast(u8, (total >> (sizeLog2 + 1)))
        fillBlock(decoder, y, x, size, value)

    case VP8_PRED_TM:
        let above  = ref decoder.ybr[y - 1][x]
        let bytes  = size == 16 ? load(above) : cast #bit(U8x16, splat(cast([*] const u64, above)[0]))
        let corner = cast(s16, decoder.ybr[y - 1][x - 1])
        let low    = cast #bit(S16x8, widenLow(bytes)) - corner
        let high   = cast #bit(S16x8, widenHigh(bytes)) - corner
        for row in size
        {
            let left = cast(s16, decoder.ybr[y + row][x - 1])
            storeRow(ref decoder.ybr[y + row][x], packUnsigned(low + left, high + left), size)
        }

    case VP8_PRED_VE:
        let above  = ref decoder.ybr[y - 1][x]
        let pixels = size == 16 ? load(above) : cast #bit(U8x16, splat(cast([*] const u64, above)[0]))
        for row in size
        {
            storeRow(ref decoder.ybr[y + row][x], pixels, size)
        }

    case VP8_PRED_HE:
        for row in size
        {
            let pixels = splat(decoder.ybr[y + row][x - 1])
            storeRow(ref decoder.ybr[y + row][x], pixels, size)
        }

    case VP8_PRED_DC_TOP:
        let total = cast(u32, size) / 2 + sumLeft(decoder, y, x, size)
        let value = cast(u8, (total >> sizeLog2))
        fillBlock(decoder, y, x, size, value)

    case VP8_PRED_DC_LEFT:
        let total = cast(u32, size) / 2 + sumAbove(decoder, y, x, size)
        let value = cast(u8, (total >> sizeLog2))
        fillBlock(decoder, y, x, size, value)

    case VP8_PRED_DC_NONE:
        fillBlock(decoder, y, x, size, 0x80)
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

    let modes = cast(u32, predictor) * 0x01010101_u32
    cast([*] u32, ref decoder.upMb[mbX].predictor[0])[0] = modes
    cast([*] u32, ref decoder.leftMb.predictor[0])[0]    = modes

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
func vp8ReadPredY4(partition: *Vp8Partition, probability: [*] const u8)->u8
{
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
    let above     = cast([*] u8, ref decoder.upMb[mbX].predictor[0])
    let left      = cast([*] u8, ref decoder.leftMb.predictor[0])
    let modes     = cast([*] u32, ref decoder.predY4[0][0])

    // Each top mode has ten left contexts of nine probabilities.
    let table = cast([*] const u8, ref VP8_PRED_PROB[0])

    for row in 4
    {
        var predictor = left[row]
        for column in 4
        {
            let probability = table + cast(u64, above[column]) * 90 + cast(u64, predictor) * 9
            predictor     = vp8ReadPredY4(partition, probability)
            above[column] = predictor
        }

        modes[row] = cast([*] const u32, above)[0]
        left[row]  = predictor
    }
}
