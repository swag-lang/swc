//! Format: ICC profiles of CMYK devices.
//! Supported: The lut8, lut16 and lutAToB transforms from four inks to a Lab or XYZ connection space.
//! Not supported: Other device spaces, black point compensation, and the reverse transforms.
//! Role: Converts inks to linear sRGB light with the relative colorimetric transform of a profile.

#global namespace Icc

using Swag, Core, Core.Errors

private const InkCount        = 4_u64
private const ColorCount      = 3_u64
private const ParametricSteps = 4096_u64

private const TypeLut8       = 0x6D667431_u32     // "mft1"
private const TypeLut16      = 0x6D667432_u32     // "mft2"
private const TypeLutAToB    = 0x6D414220_u32     // "mAB "
private const TypeCurve      = 0x63757276_u32     // "curv"
private const TypeParametric = 0x70617261_u32     // "para"

// One evenly sampled curve from zero to one.
private struct SampledCurve
{
    samples: Array!{f32}
}

private impl SampledCurve
{
    mtd const evaluate(value: f32)->f32
    {
        if .samples.count < 2
        {
            return value
        }

        let position = Math.saturate(value) * cast(f32, .samples.count - 1)
        let index    = Math.min(cast(u64, position), .samples.count - 2)
        let low      = .samples[index]
        return low + (.samples[index + 1] - low) * (position - cast(f32, index))
    }
}

// Converts four inks to linear sRGB light. An ink of one covers the paper.
internal struct InkProfile
{
    inputs:      [4] SampledCurve
    grid:        [4] u64     // Points of the lookup table along each ink.
    table:       Array!{f32}
    middle:      [3] SampledCurve
    matrix:      [12] f32     // Three rows of three factors, then three offsets.
    outputs:     [3] SampledCurve
    hasMatrix:   bool
    isLab:       bool
    lightScale:  f32     // Lightness of a connection sample of one.
    chromaScale: f32     // Chroma range of a connection sample of one.
}

private func readNumber(data: [*] const u8, offset: u64)->f32 => cast(f32, cast #bit(s32, readProfileWord(data, offset))) * (1.0 / 65536)

private func readSamples(target: *Array!{f32}, source: [*] const u8, count: u64, wide: bool)
{
    target.reserve(count)
    for i in count
    {
        target.add(wide ? cast(f32, Math.readBigEndian!{u16}(source + 2 * i)) / 65535 : cast(f32, source[i]) / 255)
    }
}

// Reads a curve of a lutAToB element at `offset`, and moves it to the next one.
private func readCurve(target: *SampledCurve, tag: [..] const u8, offset: *u64) fail
{
    let start = deref offset
    if start > tag.count or tag.count - start < 12
    {
        fail InvalidFormatError{"ICC curve is truncated"}
    }

    let data = tag.buffer + start
    let left = tag.count - start
    var size = 12_u64
    switch readProfileWord(data, 0)
    {
    case TypeCurve:
        let count = cast(u64, readProfileWord(data, 8))
        size += count * 2
        if size > left
        {
            fail InvalidFormatError{"ICC curve is truncated"}
        }

        if count == 1
        {
            let gamma = cast(f32, Math.readBigEndian!{u16}(data + 12)) / 256
            for i in ParametricSteps
            {
                target.samples.add(Math.pow(cast(f32, i) / (ParametricSteps - 1), gamma))
            }
        }
        else
        {
            readSamples(ref target.samples, data + 12, count, wide: true)
        }

    case TypeParametric:
        const Counts: [5] u64 = [1, 3, 4, 5, 7]
        let kind = Math.readBigEndian!{u16}(data + 8)
        if kind >= Counts.count
        {
            fail UnsupportedFormatError{"ICC parametric curve has an unknown function"}
        }

        size += Counts[kind] * 4
        if size > left
        {
            fail InvalidFormatError{"ICC curve is truncated"}
        }

        // Gamma, scale, offset, linear slope and threshold, then the two constants.
        var values: [7] f32 = [1, 1, 0, 0, 0, 0, 0]
        for i in Counts[kind]
        {
            values[i] = readNumber(data, 12 + 4 * i)
        }

        let threshold = kind == 0 ? -1_f32 : kind <= 2 ? (values[1] ? -values[2] / values[1] : 0) : values[4]
        let above     = kind == 2 ? values[3] : kind == 4 ? values[5] : 0_f32
        let below     = kind == 2 ? values[3] : kind == 4 ? values[6] : 0_f32
        let slope     = kind >= 3 ? values[3] : 0_f32
        for i in ParametricSteps
        {
            let x      = cast(f32, i) / (ParametricSteps - 1)
            let result = x >= threshold ? Math.pow(Math.max(values[1] * x + values[2], 0), values[0]) + above : slope * x + below
            target.samples.add(Math.saturate(result))
        }

    default:
        fail UnsupportedFormatError{"ICC lookup transform uses an unknown curve"}
    }

    for sample in target.samples where not Math.isFinite(sample)
    {
        fail InvalidFormatError{"ICC curve has an invalid parameter"}
    }

    deref offset = start + ((size + 3) & ~3_u64)
}

internal impl InkProfile
{
    // Reads the transform of a CMYK profile. The relative colorimetric one is preferred.
    func parse(bytes: [..] const u8)->InkProfile fail
    {
        if bytes.count < 132 or bytes.count > MaxProfileBytes
        {
            fail InvalidFormatError{"ICC profile header is truncated"}
        }

        let data     = bytes.buffer
        let count    = cast(u64, readProfileWord(data, 128))
        let tableEnd = 132 + count * 12
        if tableEnd > bytes.count or count > 256 or readProfileWord(data, 36) != 0x61637370
        {
            fail InvalidFormatError{"ICC profile tag table is invalid"}
        }

        if readProfileWord(data, 16) != 0x434D594B
        {
            fail UnsupportedFormatError{"ICC profile device color space is not CMYK"}
        }

        let connection = readProfileWord(data, 20)
        if connection != 0x4C616220 and connection != 0x58595A20
        {
            fail UnsupportedFormatError{"ICC profile connection space is not Lab or XYZ"}
        }

        for code in [0x41324231_u32, 0x41324230, 0x41324232]
        {
            for index in count
            {
                let entry = 132 + index * 12
                if readProfileWord(data, entry) != code
                {
                    continue
                }

                let offset = cast(u64, readProfileWord(data, entry + 4))
                let length = cast(u64, readProfileWord(data, entry + 8))
                if offset > bytes.count or length > bytes.count - offset or length < 32
                {
                    fail InvalidFormatError{"ICC profile tag exceeds the profile size"}
                }

                var result: #returntype
                result.isLab       = connection == 0x4C616220
                result.lightScale  = 100
                result.chromaScale = 255
                try result.readTransform(bytes[offset until offset + length])
                return result
            }
        }

        fail UnsupportedFormatError{"ICC CMYK profile has no lookup transform"}
    }

    private mtd readTransform(tag: [..] const u8) fail
    {
        let data = tag.buffer
        let kind = readProfileWord(data, 0)
        if kind != TypeLut8 and kind != TypeLut16 and kind != TypeLutAToB
        {
            fail UnsupportedFormatError{"ICC profile uses an unknown lookup transform"}
        }

        if data[8] != InkCount or data[9] != ColorCount
        {
            fail InvalidFormatError{"ICC CMYK transform does not map four inks to three colors"}
        }

        if kind == TypeLutAToB
        {
            try .readStages(tag)
            return
        }

        // The older transforms keep every table at a fixed position.
        let wide        = kind == TypeLut16
        let sampleSize  = wide ? 2_u64 : 1
        let points      = cast(u64, data[10])
        let start       = wide ? 52_u64 : 48
        let inputCount  = wide and tag.count >= 52 ? cast(u64, Math.readBigEndian!{u16}(data + 48)) : 256
        let outputCount = wide and tag.count >= 52 ? cast(u64, Math.readBigEndian!{u16}(data + 50)) : 256
        let tableCount  = points * points * points * points * ColorCount
        let total       = InkCount * inputCount + tableCount + ColorCount * outputCount
        if points < 2 or
           inputCount < 2 or
           outputCount < 2 or
           tag.count < start or
           total * sampleSize > tag.count - start
        {
            fail InvalidFormatError{"ICC lookup transform is truncated"}
        }

        var source = data + start
        for ref curve, index in .inputs
        {
            readSamples(ref curve.samples, source, inputCount, wide)
            .grid[index] = points
            source       += inputCount * sampleSize
        }

        readSamples(ref .table, source, tableCount, wide)
        source += tableCount * sampleSize
        for ref curve in .outputs
        {
            readSamples(ref curve.samples, source, outputCount, wide)
            source += outputCount * sampleSize
        }

        if wide and .isLab
        {
            // The 16-bit encoding of version 2 places a lightness of 100 at 0xFF00.
            .lightScale  = 65535.0 / 652.8
            .chromaScale = 65535.0 / 256
        }
    }

    private mtd readStages(tag: [..] const u8) fail
    {
        let data     = tag.buffer
        var outputAt = cast(u64, readProfileWord(data, 12))
        let matrixAt = cast(u64, readProfileWord(data, 16))
        var middleAt = cast(u64, readProfileWord(data, 20))
        let tableAt  = cast(u64, readProfileWord(data, 24))
        var inputAt  = cast(u64, readProfileWord(data, 28))
        if not tableAt or
           not inputAt or
           not outputAt or
           tableAt > tag.count or
           tag.count - tableAt < 20
        {
            fail InvalidFormatError{"ICC lookup transform is truncated"}
        }

        for ref curve in .inputs
        {
            try readCurve(curve, tag, ref inputAt)
        }

        let precision  = cast(u64, data[tableAt + 16])
        let left       = tag.count - tableAt - 20
        var tableCount = ColorCount
        for ref points, index in .grid
        {
            deref points = data[tableAt + index]
            tableCount   *= deref points
            if deref points < 2
            {
                fail InvalidFormatError{"ICC lookup table has an empty axis"}
            }
        }

        if (precision != 1 and precision != 2) or tableCount > left / precision
        {
            fail InvalidFormatError{"ICC lookup transform is truncated"}
        }

        readSamples(ref .table, data + tableAt + 20, tableCount, precision == 2)
        if matrixAt and middleAt
        {
            if matrixAt > tag.count or tag.count - matrixAt < 48
            {
                fail InvalidFormatError{"ICC lookup transform is truncated"}
            }

            .hasMatrix = true
            for ref value, index in .matrix
            {
                deref value = readNumber(data, matrixAt + 4 * index)
            }

            for ref curve in .middle
            {
                try readCurve(curve, tag, ref middleAt)
            }
        }

        for ref curve in .outputs
        {
            try readCurve(curve, tag, ref outputAt)
        }
    }

    // Converts four inks from zero to one to linear sRGB light, which can leave the gamut.
    mtd const toLinearSrgb(inks: [4] f32)->Math.Vector3
    {
        var cell:  [4] u64
        var share: [4] f32
        var step:  [4] u64
        var stride = ColorCount
        for i in reversed(InkCount)
        {
            let position = Math.saturate(.inputs[i].evaluate(inks[i])) * cast(f32, .grid[i] - 1)
            let index    = Math.min(cast(u64, position), .grid[i] - 2)
            cell[i]  = index * stride
            share[i] = position - cast(f32, index)
            step[i]  = stride
            stride   *= .grid[i]
        }

        // The first ink blends two cubes linearly. Each cube walks from its corner along its largest shares.
        let table = .table.storage()
        var order: [3] u64 = [1, 2, 3]
        if share[order[0]] < share[order[1]]
        {
            order = [order[1], order[0], order[2]]
        }

        if share[order[1]] < share[order[2]]
        {
            order = [order[0], order[2], order[1]]
        }

        if share[order[0]] < share[order[1]]
        {
            order = [order[1], order[0], order[2]]
        }

        var color: [3] f32
        for side in 2_u64
        {
            let weight = side ? share[0] : 1 - share[0]
            var corner = table + cell[0] + side * step[0] + cell[1] + cell[2] + cell[3]
            var before = 1_f32
            for axis in 4_u64
            {
                let after = axis < 3 ? share[order[axis]] : 0_f32
                for channel in ColorCount
                {
                    color[channel] += weight * (before - after) * corner[channel]
                }

                if axis < 3
                {
                    corner += step[order[axis]]
                    before = after
                }
            }
        }

        if .hasMatrix
        {
            let first  = .middle[0].evaluate(color[0])
            let second = .middle[1].evaluate(color[1])
            let third  = .middle[2].evaluate(color[2])
            for channel in ColorCount
            {
                let row = 3 * channel
                color[channel] = .matrix[row] * first + .matrix[row + 1] * second + .matrix[row + 2] * third + .matrix[9 + channel]
            }
        }

        for ref value, channel in color
        {
            deref value = .outputs[channel].evaluate(deref value)
        }

        if .isLab
        {
            return labToLinearSrgb(color[0] * .lightScale, color[1] * .chromaScale - 128, color[2] * .chromaScale - 128)
        }

        const XyzScale = 65535.0 / 32768
        return XyzD50ToSrgb.transformVector({color[0] * XyzScale, color[1] * XyzScale, color[2] * XyzScale})
    }
}
