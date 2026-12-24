//! Format: ICC profiles of grayscale, RGB and CMYK devices.
//! Supported: Version 2 to 4 profiles with tone curves and a matrix, or with lut8, lut16 and lutAToB transforms.
//! Not supported: Other device spaces, black point compensation, and the transforms to a device.
//! Role: Converts device colors to linear sRGB light with the relative colorimetric transform of a profile.

#global namespace Icc

using Swag, Core, Core.Errors

private const MaxInputs       = 4_u64
private const ColorCount      = 3_u64
private const ParametricSteps = 4096_u64

internal const MaxProfileBytes = 64_u64 * 1024 * 1024

private const TypeLut8       = 0x6D667431_u32     // "mft1"
private const TypeLut16      = 0x6D667432_u32     // "mft2"
private const TypeLutAToB    = 0x6D414220_u32     // "mAB "
private const TypeCurve      = 0x63757276_u32     // "curv"
private const TypeParametric = 0x70617261_u32     // "para"
private const TypeXyz        = 0x58595A20_u32     // "XYZ "

internal const XyzD50ToSrgb = Math.Matrix3x3{m: [
    [3.13385618, -0.97876835, 0.07194526],
    [-1.61686665, 1.91614144, -0.22899141],
    [-0.49061463, 0.03345396, 1.40524272]]}

internal enum DeviceSpace
{
    Gray
    Rgb
    Cmyk
}

// The shape of a parametric curve. A power from `threshold` on, and a line below it.
private struct CurveFormula
{
    gamma, scale: f32 = 1
    offset:       f32
    above:        f32     // Added to the power.
    slope, below: f32     // The line.
    threshold:    f32 = -1
}

// A curve from zero to one: evenly spaced samples, a formula, or the identity without either.
internal struct ToneCurve
{
    samples:    Array!{f32}
    formula:    CurveFormula
    hasFormula: bool
}

private impl ToneCurve
{
    internal mtd const evaluate(value: f32)->f32
    {
        let x = Math.saturate(value)
        if .hasFormula
        {
            let formula = ref .formula
            return Math.saturate(x >= formula.threshold ?
                                 Math.pow(Math.max(formula.scale * x + formula.offset, 0), formula.gamma) + formula.above :
                                 formula.slope * x + formula.below)
        }

        if .samples.count < 2
        {
            return x
        }

        let position = x * cast(f32, .samples.count - 1)
        let index    = Math.min(cast(u64, position), .samples.count - 2)
        let low      = .samples[index]
        return low + (.samples[index + 1] - low) * (position - cast(f32, index))
    }

    // Replaces a formula by samples, for a transform that evaluates every curve on every color.
    mtd tabulate()
    {
        if not .hasFormula
        {
            return
        }

        .samples.clear()
        for i in ParametricSteps
        {
            .samples.add(.evaluate(cast(f32, i) / (ParametricSteps - 1)))
        }

        .hasFormula = false
    }
}

// Converts device colors to linear sRGB light. An ink of one covers the paper.
//
// A color goes through `inputs`, then either a matrix or a lookup table with its own stages.
internal struct Transform
{
    space:       DeviceSpace = .Rgb
    inputCount:  u64
    inputs:      [4] ToneCurve
    toSrgb:      Math.Matrix3x3     // From the linear device color of an RGB profile without stages.
    hasStages:   bool     // The transform is a lookup one.
    hasTable:    bool
    grid:        [4] u64     // Points of the lookup table along each input.
    table:       Array!{f32}
    middle:      [3] ToneCurve
    matrix:      [12] f32     // Three rows of three factors, then three offsets.
    outputs:     [3] ToneCurve
    hasMatrix:   bool
    isLab:       bool
    lightScale:  f32         = 100     // Lightness of a connection sample of one.
    chromaScale: f32         = 255     // Chroma range of a connection sample of one.
}

#[Swag.Inline]
internal func readProfileWord(data: [*] const u8, offset: u64)->u32
{
    return cast(u32, data[offset]) << 24 |
           cast(u32, data[offset + 1]) << 16 |
           cast(u32, data[offset + 2]) << 8 |
           cast(u32, data[offset + 3])
}

// Converts CIE L*a*b* over the D50 white point, which the ICC connection space uses, to linear sRGB.
#[Swag.Inline]
internal func labToLinearSrgb(lightness, a, b: f32)->Math.Vector3
{
    #[Swag.Inline]
    func fromLab(value: f32)->f32 => value > 6.0 / 29.0 ? value * value * value : (value - 4.0 / 29.0) * (108.0 / 841.0)

    let fy    = (lightness + 16.0) / 116.0
    let color = Math.Vector3{0.9642 * fromLab(fy + a / 500.0), fromLab(fy), 0.8249 * fromLab(fy - b / 200.0)}
    return XyzD50ToSrgb.transformVector(color)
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

// Reads the curve at `offset` of a tag, and moves it to the next one.
private func readCurve(target: *ToneCurve, tag: [..] const u8, offset: *u64) fail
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
            target.formula    = {gamma: cast(f32, Math.readBigEndian!{u16}(data + 12)) / 256}
            target.hasFormula = true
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

        with target
        {
            .hasFormula        = true
            .formula.gamma     = values[0]
            .formula.scale     = values[1]
            .formula.offset    = values[2]
            .formula.slope     = kind >= 3 ? values[3] : 0
            .formula.threshold = kind == 0 ? -1 : kind <= 2 ? (values[1] ? -values[2] / values[1] : 0) : values[4]
            .formula.above     = kind == 2 ? values[3] : kind == 4 ? values[5] : 0
            .formula.below     = kind == 2 ? values[3] : kind == 4 ? values[6] : 0
        }

    default:
        fail UnsupportedFormatError{"ICC profile uses an unknown curve"}
    }

    deref offset = start + ((size + 3) & ~3_u64)
}

// The tags of a profile whose header is valid.
private struct ProfileTags
{
    bytes: [..] const u8 = []
    count: u64
}

private impl ProfileTags
{
    mtd const find(code: u32)->[..] const u8 fail
    {
        let data = .bytes.buffer
        for index in .count
        {
            let entry = 132 + index * 12
            if readProfileWord(data, entry) != code
            {
                continue
            }

            let offset = cast(u64, readProfileWord(data, entry + 4))
            let length = cast(u64, readProfileWord(data, entry + 8))
            if offset > .bytes.count or length > .bytes.count - offset
            {
                fail InvalidFormatError{"ICC profile tag exceeds the profile size"}
            }

            return .bytes[offset until offset + length]
        }

        return []
    }
}

internal impl Transform
{
    // Reads the transform of a profile to the connection space. The relative colorimetric table is preferred to the
    // others, and a table to a matrix.
    func parse(bytes: [..] const u8)->Transform fail
    {
        if bytes.count > MaxProfileBytes
        {
            fail UnsupportedFormatError{"ICC profile exceeds the 64 MiB limit"}
        }

        if bytes.count < 132
        {
            fail InvalidFormatError{"ICC profile header is truncated"}
        }

        let data  = bytes.buffer
        let size  = cast(u64, readProfileWord(data, 0))
        let count = cast(u64, readProfileWord(data, 128))
        if size > bytes.count or
           count > 256 or
           size < 132 + count * 12 or
           readProfileWord(data, 36) != 0x61637370
        {
            fail InvalidFormatError{"ICC profile tag table is invalid"}
        }

        if data[8] < 2 or data[8] > 4
        {
            fail UnsupportedFormatError{"ICC profile needs version 2 to 4"}
        }

        let connection = readProfileWord(data, 20)
        if connection != 0x4C616220 and connection != TypeXyz
        {
            fail UnsupportedFormatError{"ICC profile connection space is not Lab or XYZ"}
        }

        var result: #returntype
        switch readProfileWord(data, 16)
        {
        case 0x47524159: result.space = .Gray
        case 0x52474220: result.space = .Rgb
        case 0x434D594B: result.space = .Cmyk
        default:         fail UnsupportedFormatError{"ICC profile device color space is not grayscale, RGB or CMYK"}
        }

        result.inputCount = result.space == .Gray ? 1 : result.space == .Rgb ? 3 : 4
        result.isLab      = connection == 0x4C616220
        let tags = ProfileTags{bytes[until size], count}
        for code in [0x41324231_u32, 0x41324230, 0x41324232]
        {
            let tag = try tags.find(code)
            if tag.count
            {
                try result.readTransform(tag)
                return result
            }
        }

        switch #complete result.space
        {
        case .Gray: try result.readGray(ref tags)
        case .Rgb:  try result.readMatrix(ref tags)
        case .Cmyk: fail UnsupportedFormatError{"ICC CMYK profile has no lookup transform"}
        }

        return result
    }

    // Returns the transform of the color primaries and transfer codes of Rec. ITU-T H.273 for a picture of standard range.
    //
    // The curves of video and an unspecified one are read as the sRGB curve, which viewers show them with.
    func fromCodePoints(primaries, transfer: u32)->Transform fail
    {
        var curve = CurveFormula{gamma: 2.4, scale: 1 / 1.055, offset: 0.055 / 1.055, slope: 1 / 12.92, threshold: 0.04045}
        switch transfer
        {
        case 1, 2, 6, 13, 14, 15: break
        case 4:  curve = {gamma: 2.2}
        case 5:  curve = {gamma: 2.8}
        case 8:  curve = {}
        default: fail UnsupportedFormatError{"color transfer code is not one of standard range"}
        }

        var result: #returntype
        result.inputCount = 3
        for i in result.inputCount
        {
            result.inputs[i].formula    = curve
            result.inputs[i].hasFormula = true
        }

        let source  = try (try ColorPrimaries.fromCicp(primaries == 2 ? 1 : primaries)).toXyz()
        let display = try SrgbPrimaries.toXyz()
        result.toSrgb = source.multiplied(display.inverted())
        return result
    }

    // Tells whether the transform keeps every color within one step of eight bits.
    mtd const isSrgb()->bool
    {
        const Steps = 8_u32
        if .space == .Cmyk
        {
            return false
        }

        func keeps(transform: *const Transform, red, green, blue: f32)->bool
        {
            let light = transform.toLinearSrgb([red, green, blue, 0])
            return Math.abs(linearToSrgb(light.x) - red) <= 1.0 / 255 and
                   Math.abs(linearToSrgb(light.y) - green) <= 1.0 / 255 and
                   Math.abs(linearToSrgb(light.z) - blue) <= 1.0 / 255
        }

        for level in 256
        {
            let gray = cast(f32, level) / 255
            if not keeps(me, gray, gray, gray)
            {
                return false
            }
        }

        if .space == .Gray
        {
            return true
        }

        const Stride = Steps + 1
        for index in Stride * Stride * Stride
        {
            let red   = cast(f32, index / (Stride * Stride)) / Steps
            let green = cast(f32, index / Stride % Stride) / Steps
            let blue  = cast(f32, index % Stride) / Steps
            if not keeps(me, red, green, blue)
            {
                return false
            }
        }

        return true
    }

    private mtd readGray(tags: *const ProfileTags) fail
    {
        let tag = try tags.find(0x6B545243)
        if not tag.count
        {
            fail UnsupportedFormatError{"ICC grayscale profile has no tone curve"}
        }

        var offset = 0_u64
        try readCurve(ref .inputs[0], tag, ref offset)
    }

    private mtd readMatrix(tags: *const ProfileTags) fail
    {
        const Colorants: [3] u32 = [0x7258595A, 0x6758595A, 0x6258595A]
        const Curves:    [3] u32 = [0x72545243, 0x67545243, 0x62545243]
        if .isLab
        {
            fail UnsupportedFormatError{"ICC RGB profile has no transform to its connection space"}
        }

        var matrix: Math.Matrix3x3
        for channel in 3_u64
        {
            let colorant = try tags.find(Colorants[channel])
            let curve    = try tags.find(Curves[channel])
            if not colorant.count or not curve.count
            {
                fail UnsupportedFormatError{"ICC RGB profile needs three colorants and tone curves"}
            }

            if colorant.count < 20 or readProfileWord(colorant.buffer, 0) != TypeXyz
            {
                fail InvalidFormatError{"ICC profile colorant is invalid"}
            }

            for component in 3_u64
            {
                let value = readNumber(colorant.buffer, 8 + component * 4)
                if Math.abs(value) > 2.0
                {
                    fail InvalidFormatError{"ICC profile colorant is out of range"}
                }

                matrix.m[channel, component] = value
            }

            var offset = 0_u64
            try readCurve(ref .inputs[channel], curve, ref offset)
        }

        if Math.abs(matrix.determinant()) < 0.00001
        {
            fail InvalidFormatError{"ICC profile colorant matrix is singular"}
        }

        .toSrgb = matrix.multiplied(XyzD50ToSrgb)
    }

    private mtd readTransform(tag: [..] const u8) fail
    {
        if tag.count < 32
        {
            fail InvalidFormatError{"ICC lookup transform is truncated"}
        }

        let data = tag.buffer
        let kind = readProfileWord(data, 0)
        if kind != TypeLut8 and kind != TypeLut16 and kind != TypeLutAToB
        {
            fail UnsupportedFormatError{"ICC profile uses an unknown lookup transform"}
        }

        if data[8] != .inputCount or data[9] != ColorCount
        {
            fail InvalidFormatError{"ICC lookup transform does not map the device colors to three values"}
        }

        .hasStages = true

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
        var tableCount  = ColorCount
        for .inputCount
        {
            tableCount *= points
        }

        let total = .inputCount * inputCount + tableCount + ColorCount * outputCount
        if points < 2 or
           inputCount < 2 or
           outputCount < 2 or
           tag.count < start or
           total * sampleSize > tag.count - start
        {
            fail InvalidFormatError{"ICC lookup transform is truncated"}
        }

        var source = data + start
        .hasTable = true
        for index in .inputCount
        {
            readSamples(ref .inputs[index].samples, source, inputCount, wide)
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
        if not outputAt or
           (tableAt != 0) != (inputAt != 0) or
           (not tableAt and .inputCount != ColorCount)
        {
            fail InvalidFormatError{"ICC lookup transform is incomplete"}
        }

        if tableAt
        {
            if tableAt > tag.count or tag.count - tableAt < 20
            {
                fail InvalidFormatError{"ICC lookup transform is truncated"}
            }

            for index in .inputCount
            {
                try readCurve(ref .inputs[index], tag, ref inputAt)
                .inputs[index].tabulate()
            }

            let precision  = cast(u64, data[tableAt + 16])
            let left       = tag.count - tableAt - 20
            var tableCount = ColorCount
            for index in .inputCount
            {
                let points = cast(u64, data[tableAt + index])
                tableCount   *= points
                .grid[index] = points
                if points < 2
                {
                    fail InvalidFormatError{"ICC lookup table has an empty axis"}
                }
            }

            if (precision != 1 and precision != 2) or tableCount > left / precision
            {
                fail InvalidFormatError{"ICC lookup transform is truncated"}
            }

            readSamples(ref .table, data + tableAt + 20, tableCount, precision == 2)
            .hasTable = true
        }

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
                curve.tabulate()
            }
        }

        for ref curve in .outputs
        {
            try readCurve(curve, tag, ref outputAt)
            curve.tabulate()
        }
    }

    // Converts the first `inputCount` values, from zero to one, to linear sRGB light, which can leave the gamut.
    mtd const toLinearSrgb(values: [4] f32)->Math.Vector3
    {
        if not .hasStages
        {
            let first = .inputs[0].evaluate(values[0])
            if .space == .Gray
            {
                return .isLab ? labToLinearSrgb(first * 100, 0, 0) : Math.Vector3{first, first, first}
            }

            return .toSrgb.transformVector({first, .inputs[1].evaluate(values[1]), .inputs[2].evaluate(values[2])})
        }

        var color: [3] f32 = [values[0], values[1], values[2]]
        if .hasTable
        {
            color = .interpolate(values)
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

    // Reads the lookup table between its nearest points.
    private mtd const interpolate(values: [4] f32)->[3] f32
    {
        var cell:  [4] u64
        var share: [4] f32
        var step:  [4] u64
        var stride = ColorCount
        for i in reversed(.inputCount)
        {
            let position = Math.saturate(.inputs[i].evaluate(values[i])) * cast(f32, .grid[i] - 1)
            let index    = Math.min(cast(u64, position), .grid[i] - 2)
            cell[i]  = index * stride
            share[i] = position - cast(f32, index)
            step[i]  = stride
            stride   *= .grid[i]
        }

        // The first of four inks blends two cubes linearly. Each cube walks from its corner along its largest shares.
        let isBlended      = .inputCount == MaxInputs
        let axes           = isBlended ? 3_u64 : .inputCount
        var order: [3] u64 = isBlended ? [1, 2, 3] : [0, 1, 2]
        for i in 1 until axes
        {
            for j in reversed(i) where share[order[j]] < share[order[j + 1]]
            {
                let later = order[j + 1]
                order[j + 1] = order[j]
                order[j]     = later
            }
        }

        let table = .table.storage()
        var color: [3] f32
        for side in isBlended ? 2_u64 : 1
        {
            let weight = not isBlended ? 1 : side ? share[0] : 1 - share[0]
            var corner = table + cell[0] + cell[1] + cell[2] + cell[3] + side * step[0]
            var before = 1_f32
            for axis in axes + 1
            {
                let after = axis < axes ? share[order[axis]] : 0_f32
                for channel in ColorCount
                {
                    color[channel] += weight * (before - after) * corner[channel]
                }

                if axis < axes
                {
                    corner += step[order[axis]]
                    before = after
                }
            }
        }

        return color
    }
}
