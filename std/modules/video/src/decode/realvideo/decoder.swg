// @LICENCE: LGPL-2.1-or-later
// @ORIGIN: FFmpeg n7.1, libavcodec/rv34.c and rv40.c
// @MODIFIED: 2026-10-27, Swag decoder with bounded packets and owned reference pictures.
// @NOTICE: THIRDPARTY.md#ffmpeg-realvideo-decoder
#global namespace RealVideo
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors

const Intra4        = 0_s32
const Intra16       = 1_s32
const Pred16        = 2_s32
const Pred8         = 3_s32
const Forward       = 4_s32
const Backward      = 5_s32
const Skip          = 6_s32
const Direct        = 7_s32
const Pred16x8      = 8_s32
const Pred8x16      = 9_s32
const Bidirectional = 10_s32
const Mixed16       = 11_s32

// Residual and chroma-pattern VLCs store four base-three digits. The leading residual
// digit also permits 3 for the escape, so a packed byte covers all 108 symbols.
private const SubblockDigits: [108] u8 = #run buildSubblockDigits()

private func buildSubblockDigits()->[108] u8
{
    var result: #returntype
    for code in 108
    {
        let first  = code / 27
        let second = code / 9 % 3
        let third  = code / 3 % 3
        let fourth = code % 3
        result[code] = cast(u8, (first | (second << 2) | (third << 4) | (fourth << 6)))
    }

    return result
}

#[Swag.NoCopy]
struct Decoder
{
    width:       s32
    height:      s32
    current:     Frame
    past:        Frame
    future:      Frame
    header:      SliceHeader
    modes:       Array!{s32}
    modeStride:  s32
    blockAt:     s32
    skipRun:     s32
    available:   [12] bool
    table:       s32
    interTable:  bool
    pictureKind: s32
}

impl Decoder
{
    mtd configure(width, height: s32) fail
    {
        if width <= 0 or height <= 0 or width > 8192 or height > 8192
        {
            fail InvalidFormatError{"RealVideo picture dimensions exceed the supported range"}
        }

        .width  = width
        .height = height
        .reset()
    }

    mtd reset()
    {
        .past.valid   = false
        .future.valid = false
    }

    mtd chooseTable(inter: bool)
    {
        var quant = .header.quant
        if .header.set == 2 and quant < 19
        {
            quant += 10
        }
        else if .header.set != 0 and quant < 26
        {
            quant += 5
        }

        .interTable = inter
        .table      = QuantSet[(inter ? 32 : 0) + quant]
    }

    mtd coefficient(bits: *Bits, value, escape, quant: s32)->s32
    {
        var result = value
        if not result
        {
            return 0
        }

        if result == escape
        {
            result = bits.code(.interTable ? InterCoeff[.table] : IntraCoeff[.table])
            if result > 23
            {
                let width = cast(u32, (result - 23))
                result = 22 + (1 << width) + cast(s32, bits.read(width))
            }

            result += escape
        }

        if bits.read(1)
        {
            result = -result
        }

        let scaled = (result * quant + 8) >> 4
        if scaled < -32768 or scaled > 32767
        {
            bits.broken = true
            return 0
        }

        return scaled
    }

    mtd subblock(bits: *Bits, block: *[16] s32, offset, code: s32, transpose: bool, dc, ac1, ac2: s32)
    {
        let digits = cast(s32, SubblockDigits[code])
        (deref block)[offset]                       = .coefficient(bits, digits & 3, 3, dc)
        (deref block)[offset + (transpose ? 4 : 1)] = .coefficient(bits, (digits >> 2) & 3, 2, ac1)
        (deref block)[offset + (transpose ? 1 : 4)] = .coefficient(bits, (digits >> 4) & 3, 2, ac1)
        (deref block)[offset + 5]                   = .coefficient(bits, digits >> 6, 2, ac2)
    }

    mtd coefficients(bits: *Bits, first, second, dc, ac1, ac2: s32)->[16] s32
    {
        var result: #returntype
        let root    = .interTable ? InterFirst[.table * 2 + first] : IntraFirst[.table * 4 + first]
        let code    = bits.code(root)
        let pattern = code & 7
        .subblock(bits, ref result, 0, code >> 3, false, dc, ac1, ac2)
        if (pattern & 4) != 0
        {
            .subblock(bits, ref result, 2, bits.code(.interTable ? InterSecond[.table * 2 + second] : IntraSecond[.table * 2 + second]), false, ac2, ac2, ac2)
        }

        if (pattern & 2) != 0
        {
            .subblock(bits, ref result, 8, bits.code(.interTable ? InterSecond[.table * 2 + second] : IntraSecond[.table * 2 + second]), true, ac2, ac2, ac2)
        }

        if (pattern & 1) != 0
        {
            .subblock(bits, ref result, 10, bits.code(.interTable ? InterThird[.table * 2 + second] : IntraThird[.table * 2 + second]), false, ac2, ac2, ac2)
        }

        return result
    }

    mtd codedPattern(bits: *Bits, is16: bool)->u32
    {
        let selector = cast(s32, is16)
        let code     = bits.code(.interTable ? InterCbpPattern[.table] : IntraCbpPattern[.table * 2 + selector])
        let pattern  = code & 15
        let digits   = cast(s32, SubblockDigits[code >> 4])
        const Ones = [0, 0, 0, 1, 0, 1, 1, 2, 0, 1, 1, 2, 1, 2, 2, 3]
        const Shifts: [4] u32 = [0, 2, 8, 10]
        let count  = Ones[pattern]
        var result = 0_u32
        for i in 4_u32
        {
            if (pattern & (8 >> i)) != 0
            {
                let root = .interTable ? InterCbp[.table * 4 + count] : IntraCbp[.table * 8 + count * 2 + selector]
                result |= cast(u32, bits.code(root)) << Shifts[i]
            }
        }

        for i in 4_u32
        {
            let part = (digits >> (i * 2)) & 3
            if part == 1
            {
                result |= (bits.read(1) != 0 ? 0x010000_u32 : 0x100000_u32) << i
            }
            else if part == 2
            {
                result |= 0x110000_u32 << i
            }
        }

        return result
    }

    mtd modeAt()->s32 => (.blockAt / .current.columns * 4 + 1) * .modeStride + (.blockAt % .current.columns) * 4 + 1

    mtd readModes(bits: *Bits)
    {
        let base = .modeAt()
        for row in 4_s32
        {
            let start = base + row * .modeStride
            if row == 0 and .blockAt - .header.start < .current.columns
            {
                let pattern = bits.code(AicTop[0])
                for x in 4_s32
                {
                    .modes[start + x] = ((pattern >> cast(u32, (3 - x))) & 1) * 2
                }

                continue
            }

            var x = 0_s32
            while x < 4
            {
                let pos     = start + x
                let a       = .modes[pos - .modeStride + 1]
                let b       = .modes[pos - .modeStride]
                let c       = .modes[pos - 1]
                let pattern = a + b * 16 + c * 256
                var pair    = -1_s32
                for i in 20_s32 where AicPatterns[i] == pattern
                {
                    pair = i
                }

                if x < 3 and pair >= 0
                {
                    let code = bits.code(AicTwo[pair])
                    .modes[pos]     = code >> 4
                    .modes[pos + 1] = code & 15
                    x += 2
                    continue
                }

                var value: s32
                if b >= 0 and c >= 0
                {
                    value = bits.code(AicOne[b + c * 10])
                }
                else if c == -1 and b < 2
                {
                    value = cast(s32, bits.read(1)) ^ 1
                }
                else if c == 0 or c == 2
                {
                    value = (cast(s32, bits.read(1)) ^ 1) * 2
                }

                .modes[pos] = value
                x += 1
            }
        }
    }

    mtd availability()
    {
        for i in 12
        {
            .available[i] = false
        }

        .available[6]  = true
        .available[7]  = true
        .available[10] = true
        .available[11] = true
        let x    = .blockAt % .current.columns
        let dist = .blockAt - .header.start
        .available[5] = x > 0 and dist > 0
        .available[9] = .available[5]
        .available[2] = dist >= .current.columns
        .available[3] = .available[2]
        .available[4] = x + 1 < .current.columns and dist >= .current.columns - 1
        .available[1] = x > 0 and dist > .current.columns
    }

    mtd blockKind(bits: *Bits)->s32
    {
        if not .skipRun
        {
            .skipRun = bits.unsignedCode() + 1
        }

        if .skipRun > .current.columns * .current.rows + 1
        {
            bits.broken = true
            return Intra4
        }

        .skipRun -= 1
        if .skipRun > 0
        {
            return Skip
        }

        var predicted: s32
        if .available[2]
        {
            var counts: [12] s32
            if .available[5]
            {
                counts[.current.blocks[.blockAt - 1].kind] += 1
            }

            counts[.current.blocks[.blockAt - .current.columns].kind] += 1
            if .available[4]
            {
                counts[.current.blocks[.blockAt - .current.columns + 1].kind] += 1
            }

            if .available[1]
            {
                counts[.current.blocks[.blockAt - .current.columns - 1].kind] += 1
            }

            var maximum: s32
            for i in 12_s32 where counts[i] > maximum
            {
                maximum   = counts[i]
                predicted = i
                if maximum > 1
                {
                    break
                }
            }
        }
        else if .available[5]
        {
            predicted = .current.blocks[.blockAt - 1].kind
        }

        let root = .pictureKind == 2 ? PType[PTypeMap[predicted]] : BType[BTypeMap[predicted]]
        let kind = bits.code(root)
        if kind >= 12
        {
            bits.broken = true
        }

        return kind < 12 ? kind : 0
    }

    mtd const motionAt(x, y, direction: s32)->Motion
    {
        if x < 0 or y < 0 or x >= .current.columns * 2 or y >= .current.rows * 2
        {
            return {}
        }

        return .current.blocks[(y / 2) * .current.columns + x / 2].motion[direction][(y & 1) * 2 + (x & 1)]
    }

    mtd predictedMotion(kind, part: s32, delta: Motion)
    {
        const Widths  = [2, 2, 2, 1, 2, 2, 2, 2, 2, 1, 2, 2]
        const Heights = [2, 2, 2, 1, 2, 2, 2, 2, 1, 2, 2, 2]
        const Slots   = [6, 7, 10, 11]
        let x     = (.blockAt % .current.columns) * 2 + (part & 1)
        let y     = (.blockAt / .current.columns) * 2 + (part >> 1)
        let slot  = Slots[part]
        let right = part == 3 ? -1 : Widths[kind]
        var a: Motion
        if .available[slot - 1]
        {
            a = .motionAt(x - 1, y, 0)
        }

        let b = .available[slot - 4] ? .motionAt(x, y - 1, 0) : a
        var c = a
        if .available[slot + right - 4]
        {
            c = .motionAt(x + right, y - 1, 0)
        }
        else if .available[slot - 4] and .available[slot - 1]
        {
            c = .motionAt(x - 1, y - 1, 0)
        }

        let mv = Motion{Math.median(a.x, b.x, c.x) + delta.x, Math.median(a.y, b.y, c.y) + delta.y}
        for row in Heights[kind]
        {
            for column in Widths[kind]
            {
                .current.blocks[.blockAt].motion[0][part + row * 2 + column] = mv
            }
        }
    }

    mtd predictedB(direction: s32, delta: Motion)
    {
        var vectors: [3] Motion
        var count:   s32
        let columns = .current.columns
        let x       = .blockAt % columns * 2
        let y       = .blockAt / columns * 2
        if .available[5] and hasDirection(.current.blocks[.blockAt - 1].kind, direction)
        {
            vectors[count] = .motionAt(x - 1, y, direction)
            count += 1
        }

        if .available[2] and hasDirection(.current.blocks[.blockAt - columns].kind, direction)
        {
            vectors[count] = .motionAt(x, y - 1, direction)
            count += 1
        }

        if .available[2] and
           .available[4] and
           hasDirection(.current.blocks[.blockAt - columns + 1].kind, direction)
        {
            vectors[count] = .motionAt(x + 2, y - 1, direction)
            count += 1
        }
        else if .blockAt % columns == columns - 1 and
                .available[1] and
                hasDirection(.current.blocks[.blockAt - columns - 1].kind, direction)
        {
            vectors[count] = .motionAt(x - 1, y - 1, direction)
            count += 1
        }

        var mv: Motion
        if count == 3
        {
            mv = {Math.median(vectors[0].x, vectors[1].x, vectors[2].x), Math.median(vectors[0].y, vectors[1].y, vectors[2].y)}
        }
        else
        {
            for i in count
            {
                mv.x += vectors[i].x
                mv.y += vectors[i].y
            }

            if count == 2
            {
                mv.x /= 2
                mv.y /= 2
            }
        }

        mv.x += delta.x
        mv.y += delta.y
        for part in 4
        {
            .current.blocks[.blockAt].motion[direction][part] = mv
        }
    }

    mtd motion(bits: *Bits, kind: s32) fail
    {
        const Counts = [0, 0, 1, 4, 1, 1, 0, 0, 2, 2, 2, 1]
        var deltas: [4] Motion
        for i in Counts[kind]
        {
            deltas[i] = {bits.signedCode(), bits.signedCode()}
        }

        for delta in deltas where Math.abs(delta.x) > 32767 or Math.abs(delta.y) > 32767
        {
            fail InvalidFormatError{"RealVideo motion difference exceeds its signed 16-bit range"}
        }

        if kind <= Intra16
        {
            return
        }

        let direct = kind == Direct or (kind == Skip and .pictureKind == 3)
        if .pictureKind == 2 and not .future.valid
        {
            fail InvalidFormatError{"RealVideo predicted picture has no reference picture"}
        }

        if .pictureKind == 3 and (not .past.valid or not .future.valid)
        {
            fail InvalidFormatError{"RealVideo bidirectional picture has no reference pictures"}
        }

        if kind == Pred16 or kind == Mixed16
        {
            .predictedMotion(kind, 0, deltas[0])
        }
        else if kind == Pred8
        {
            for i in 4_s32
            {
                .predictedMotion(kind, i, deltas[i])
            }
        }
        else if kind == Pred16x8 or kind == Pred8x16
        {
            .predictedMotion(kind, 0, deltas[0])
            .predictedMotion(kind, kind == Pred16x8 ? 2 : 1, deltas[1])
        }
        else if kind == Forward or kind == Backward
        {
            .predictedB(kind == Backward ? 1 : 0, deltas[0])
        }
        else if kind == Bidirectional
        {
            .predictedB(0, deltas[0])
            .predictedB(1, deltas[1])
        }

        let distance = (.future.timestamp - .past.timestamp + 8192) & 8191
        let ahead    = (.header.timestamp - .past.timestamp + 8192) & 8191
        let behind   = (.future.timestamp - .header.timestamp + 8192) & 8191
        let w1       = distance != 0 ? (ahead << 14) / distance : 8192
        let w2       = distance != 0 ? (behind << 14) / distance : 8192
        if .pictureKind == 3 and distance != 0 and (ahead > distance or behind > distance)
        {
            fail InvalidFormatError{"RealVideo bidirectional timestamp lies outside its reference interval"}
        }

        if direct
        {
            for i in 4_s32
            {
                let anchor = .future.blocks[.blockAt].motion[0][i]
                .current.blocks[.blockAt].motion[0][i] = {(anchor.x * w1 + 8192) >> 14, (anchor.y * w1 + 8192) >> 14}
                .current.blocks[.blockAt].motion[1][i] = {(-anchor.x * w2 + 8192) >> 14, (-anchor.y * w2 + 8192) >> 14}
            }
        }

        let two = direct or kind == Bidirectional
        for direction in 2
        {
            for vector in .current.blocks[.blockAt].motion[direction] where
                vector.x < -32768 or vector.x > 32767 or vector.y < -32768 or vector.y > 32767
            {
                fail InvalidFormatError{"RealVideo motion vector exceeds its signed 16-bit range"}
            }
        }

        let vectors = .current.blocks[.blockAt].motion
        for channel in 3_s32
        {
            let chroma    = channel != 0
            let size      = chroma ? 4 : 8
            let baseX     = .blockAt % .current.columns * size * 2
            let baseY     = .blockAt / .current.columns * size * 2
            let plane     = ref .current.planes[channel]
            let reference = .pictureKind == 2 ? ref .future.planes[channel] : ref .past.planes[channel]
            for part in 4_s32
            {
                let x   = baseX + (part & 1) * size
                let y   = baseY + (part >> 1) * size
                let dst = plane.pixels.toSlice()[plane.offset(x, y) to]
                if kind == Backward
                {
                    predictMotion(dst, plane.stride, ref .future.planes[channel], x, y, size, vectors[1][part], chroma)
                    continue
                }

                predictMotion(dst, plane.stride, reference, x, y, size, vectors[0][part], chroma)
                if two
                {
                    var next: [64] u8
                    predictMotion(next[0 to], size, ref .future.planes[channel], x, y, size, vectors[1][part], chroma)
                    let average = kind == Bidirectional or w1 == 8192

                    // Two-reference modes only occur in B pictures, with weights bounded by the interval check.
                    if chroma
                    {
                        blendMotion!{4}(dst, next[0 to], plane.stride, average, cast(u16, w2), cast(u16, w1))
                    }
                    else
                    {
                        blendMotion!{8}(dst, next[0 to], plane.stride, average, cast(u16, w2), cast(u16, w1))
                    }
                }
            }
        }

        if direct
        {
            for i in 4
            {
                .current.blocks[.blockAt].motion[0][i] = {}
            }
        }
    }

    mtd macroblock(bits: *Bits) fail
    {
        .availability()
        let modeBase = .modeAt()
        var kind: s32
        if .pictureKind == 0
        {
            kind = bits.read(1) != 0 ? Intra16 : Intra4
        }
        else
        {
            kind = .blockKind(bits)
        }

        .current.blocks[.blockAt].kind  = kind == Skip ? (.pictureKind == 2 ? Pred16 : Direct) : kind
        .current.blocks[.blockAt].quant = .header.quant
        if .pictureKind != 0
        {
            try .motion(bits, kind)
        }

        let intra = kind == Intra4 or kind == Intra16
        let is16  = kind == Intra16 or kind == Mixed16
        if kind == Intra4
        {
            if .pictureKind == 0 and not bits.read(1)
            {
                if bits.broken
                {
                    fail InvalidFormatError{"RealVideo intra macroblock header is truncated"}
                }

                fail UnsupportedFormatError{"RealVideo intra macroblock requests a quantizer change"}
            }

            .readModes(bits)
        }
        else
        {
            let mode = kind == Intra16 ? cast(s32, bits.read(2)) : 0
            for y in 4_s32
            {
                for x in 4_s32
                {
                    .modes[modeBase + y * .modeStride + x] = mode
                }
            }
        }

        .chooseTable(not intra and kind != Mixed16)
        let pattern = kind == Skip ? 0_u32 : .codedPattern(bits, is16)
        .current.blocks[.blockAt].cbp     = pattern
        .current.blocks[.blockAt].deblock = intra ? 65535 : ((pattern & 65535) | .motionEdges())
        let luma = kind == Intra4 ? 1 : (is16 ? 2 : 0)
        var dcBlock: [16] s32
        if is16
        {
            let dc = Quant[LumaDcQuant[(kind == Mixed16 ? 32 : 0) + .header.quant]]
            dcBlock = .coefficients(bits, 3, 0, dc, dc, Quant[.header.quant])
            inverseTransform(ref dcBlock, true)
        }

        for channel in 3_s32
        {
            if channel == 1 and kind == Mixed16
            {
                .chooseTable(true)
            }

            let size   = channel == 0 ? 16 : 8
            let blocks = size / 4
            let baseX  = .blockAt % .current.columns * size
            let baseY  = .blockAt / .current.columns * size
            let plane  = ref .current.planes[channel]
            let quant  = channel == 0 ? Quant[.header.quant] : Quant[ChromaQuant[.header.quant]]
            let dc     = channel == 0 ? quant : Quant[ChromaQuant[32 + .header.quant]]
            if kind == Intra16
            {
                predictLarge(plane.pixels.toSlice(), plane.offset(baseX, baseY), plane.stride, size, .modes[modeBase], .available[2], .available[5])
            }

            var available: [48] bool
            available[0]  = .available[1]
            available[1]  = .available[2]
            available[2]  = .available[2]
            available[3]  = .available[3]
            available[4]  = .available[3]
            available[5]  = .available[4]
            available[8]  = .available[5]
            available[16] = .available[5]
            available[24] = .available[9]
            available[32] = .available[9]
            for y in blocks
            {
                for x in blocks
                {
                    let dst = plane.offset(baseX + cast(s32, x) * 4, baseY + cast(s32, y) * 4)
                    let pos = 9 + y * 8 + x
                    if kind == Intra4
                    {
                        if channel == 0
                        {
                            predictSmall(plane.pixels.toSlice(), dst, plane.stride, .modes[modeBase + y * .modeStride + x], available[pos - 8], available[pos - 1], available[pos + 7], available[pos - 7])
                        }
                        else
                        {
                            let top   = y > 0 or .available[2]
                            let left  = x > 0 or .available[5]
                            let right = y == 0 ? (x == 0 ? .available[3] : .available[4]) : x == 0
                            predictSmall(plane.pixels.toSlice(), dst, plane.stride, .modes[modeBase + y * 2 * .modeStride + x * 2], top, left, x == 0 and y == 0, right)
                        }

                        available[pos] = true
                    }

                    let shift  = channel == 0 ? y * 4 + x : 16 + (channel - 1) * 4 + y * 2 + x
                    let lumaDc = channel == 0 and is16
                    if (pattern & (1_u32 << cast(u32, shift))) == 0
                    {
                        if lumaDc and dcBlock[y * 4 + x]
                        {
                            addDcResidual(plane.pixels.toSlice(), dst, plane.stride, dcBlock[y * 4 + x])
                        }

                        continue
                    }

                    var coeff = .coefficients(bits, channel == 0 ? luma : (intra ? 0 : 1), channel == 0 ? 0 : 1, dc, quant, quant)
                    if lumaDc
                    {
                        coeff[0] = dcBlock[y * 4 + x]
                    }

                    addResidual(plane.pixels.toSlice(), dst, plane.stride, ref coeff)
                }
            }
        }

        if bits.broken
        {
            fail InvalidFormatError{"RealVideo macroblock exceeds its slice or contains an invalid code"}
        }
    }

    mtd motionEdges()->u32
    {
        var horizontalMask = 0_u32
        var verticalMask   = 0_u32
        let x              = .blockAt % .current.columns * 2
        let y              = .blockAt / .current.columns * 2
        for row in 2_s32
        {
            for column in 2_s32
            {
                let current = .motionAt(x + column, y + row, 0)
                let left    = .motionAt(x + column - 1, y + row, 0)
                let top     = .motionAt(x + column, y + row - 1, 0)
                if Math.abs(current.x - left.x) > 3 or Math.abs(current.y - left.y) > 3
                {
                    verticalMask |= 0x11_u32 << cast(u32, (row * 8 + column * 2))
                }

                if (row > 0 or y > 0) and (Math.abs(current.x - top.x) > 3 or Math.abs(current.y - top.y) > 3)
                {
                    horizontalMask |= 3_u32 << cast(u32, (row * 8 + column * 2))
                }
            }
        }

        if .blockAt - .header.start < .current.columns
        {
            horizontalMask &= ~15_u32
        }

        if not x
        {
            verticalMask &= ~0x1111_u32
        }

        return horizontalMask | verticalMask
    }

    mtd decode(payload: [..] const u8, target: *PlanarFrame) fail
        where ends .current.blocks
        where ends .current.planes
        where ends .future.blocks
        where ends .future.planes
        where ends .past.blocks
        where ends .past.planes
        where ends target
        where ends .modes
    {
        defer #fail .reset()
        let packet = try Packet.open(payload)
        var bits = Bits.open(packet.slice(0))
        let first = try SliceHeader.read(ref bits, .width, .height)
        if first.start != 0
        {
            fail InvalidFormatError{"RealVideo picture does not start with its first macroblock"}
        }

        if first.kind != 0 and .future.valid and (first.width != .width or first.height != .height)
        {
            fail InvalidFormatError{"RealVideo predicted picture changes the reference dimensions"}
        }

        .width       = first.width
        .height      = first.height
        .pictureKind = first.kind
        .current.resize(.width, .height)
        .current.timestamp = first.timestamp
        .modeStride        = .current.columns * 4 + 2
        .modes.resize(cast(u64, ((.current.rows * 4 + 2) * .modeStride)))
        var next = 0_s32
        for slice in packet.offsets.count
        {
            bits    = Bits.open(packet.slice(slice))
            .header = try SliceHeader.read(ref bits, .width, .height)
            if .header.kind != first.kind or
               .header.timestamp != first.timestamp or
               .header.width != .width or
               .header.height != .height or
               .header.start != next
            {
                fail InvalidFormatError{"RealVideo slices disagree on the picture header or macroblock order"}
            }

            var end = .current.columns * .current.rows
            if slice + 1 < packet.offsets.count
            {
                var look      = Bits.open(packet.slice(slice + 1))
                let following = try SliceHeader.read(ref look, .width, .height)
                end = following.start
            }

            if end <= next or end > .current.columns * .current.rows
            {
                fail InvalidFormatError{"RealVideo slice has no macroblocks or exceeds the picture"}
            }

            Slice.fill(.modes.toSlice(), -1_s32)
            .skipRun = 0
            while next < end
            {
                .blockAt = next
                try .macroblock(ref bits)
                next += 1
            }
        }

        filterFrame(ref .current)
        .current.valid = true
        .current.write(target)
        if first.kind != 3
        {
            // Reuse the old past picture as the next reconstruction buffer.
            Core.swap(ref .past, ref .future)
            Core.swap(ref .future, ref .current)
        }
    }
}

private func hasDirection(kind, direction: s32)->bool => direction == 0 ? (kind == Forward or kind == Bidirectional) : (kind == Backward or kind == Bidirectional)
