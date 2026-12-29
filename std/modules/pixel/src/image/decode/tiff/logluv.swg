//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: SGI LogL and LogLuv pages, with run-length 16- and 32-bit or packed 24-bit samples.
//! Role: This file restores the linear luminance or RGB floats that these pages encode.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

const PHOTO_LOG_L         = 32844
const PHOTO_LOG_LUV       = 32845
const COMPRESSION_LOG_RLE = 34676
const COMPRESSION_LOG_LUV = 34677
const PackedLogLuvBytes   = 3_u64
const LogLuvPixelBytes    = 3_u64 * #sizeof(f32)

// The packed chromaticity numbers the squares of a grid over the visible (u', v') region, row by row.
private const ChromaStep:     f64 = 0.0035
private const ChromaFirstRow: f64 = 0.01694
private const ChromaRows          = 163
private const ChromaSquares       = 16289
private const NeutralU:       f64 = 0.210526316
private const NeutralV:       f64 = 0.473684211

// Lowest u' of each grid row.
private const ChromaRowStart: [ChromaRows] f32 = [
    0.247663, 0.243779, 0.241684, 0.237874, 0.235906, 0.232153, 0.228352, 0.226259, 0.222371, 0.220410, 0.214710,
    0.212714, 0.210721, 0.204976, 0.202986, 0.199245, 0.195525, 0.193560, 0.189878, 0.186216, 0.186216, 0.182592,
    0.179003, 0.175466, 0.172001, 0.172001, 0.168612, 0.168612, 0.163575, 0.158642, 0.158642, 0.158642, 0.153815,
    0.153815, 0.149097, 0.149097, 0.142746, 0.142746, 0.142746, 0.138270, 0.138270, 0.138270, 0.132166, 0.132166,
    0.126204, 0.126204, 0.126204, 0.120381, 0.120381, 0.120381, 0.120381, 0.112962, 0.112962, 0.112962, 0.107450,
    0.107450, 0.107450, 0.107450, 0.100343, 0.100343, 0.100343, 0.095126, 0.095126, 0.095126, 0.095126, 0.088276,
    0.088276, 0.088276, 0.088276, 0.081523, 0.081523, 0.081523, 0.081523, 0.074861, 0.074861, 0.074861, 0.074861,
    0.068290, 0.068290, 0.068290, 0.068290, 0.063573, 0.063573, 0.063573, 0.063573, 0.057219, 0.057219, 0.057219,
    0.057219, 0.050985, 0.050985, 0.050985, 0.050985, 0.050985, 0.044859, 0.044859, 0.044859, 0.044859, 0.040571,
    0.040571, 0.040571, 0.040571, 0.036339, 0.036339, 0.036339, 0.036339, 0.032139, 0.032139, 0.032139, 0.032139,
    0.027947, 0.027947, 0.027947, 0.023739, 0.023739, 0.023739, 0.023739, 0.019504, 0.019504, 0.019504, 0.016976,
    0.016976, 0.016976, 0.016976, 0.012639, 0.012639, 0.012639, 0.009991, 0.009991, 0.009991, 0.009016, 0.009016,
    0.009016, 0.006217, 0.006217, 0.005097, 0.005097, 0.005097, 0.003909, 0.003909, 0.002340, 0.002389, 0.001068,
    0.001653, 0.000717, 0.001614, 0.000270, 0.000484, 0.001103, 0.001242, 0.001188, 0.001011, 0.000709, 0.000301,
    0.002416, 0.003251, 0.003246, 0.004141, 0.005963, 0.008839, 0.010490, 0.016994, 0.023659]

// Squares of each grid row.
private const ChromaRowCount: [ChromaRows] u8 = [
    4, 6, 7, 9, 10, 12, 14, 15, 17, 18, 21, 22, 23, 26, 27, 29, 31, 32, 34, 36, 36, 38, 40, 42, 44, 44, 46, 46, 49,
    52, 52, 52, 55, 55, 58, 58, 62, 62, 62, 65, 65, 65, 69, 69, 73, 73, 73, 77, 77, 77, 77, 82, 82, 82, 86, 86, 86,
    86, 91, 91, 91, 95, 95, 95, 95, 100, 100, 100, 100, 105, 105, 105, 105, 110, 110, 110, 110, 115, 115, 115, 115,
    119, 119, 119, 119, 124, 124, 124, 124, 129, 129, 129, 129, 129, 134, 134, 134, 134, 138, 138, 138, 138, 142,
    142, 142, 142, 146, 146, 146, 146, 150, 150, 150, 154, 154, 154, 154, 158, 158, 158, 161, 161, 161, 161, 165,
    165, 165, 168, 168, 168, 170, 170, 170, 173, 173, 175, 175, 175, 177, 177, 177, 170, 164, 157, 150, 143, 136,
    129, 123, 115, 109, 103, 97, 89, 82, 76, 69, 62, 55, 47, 40, 31, 21]

private struct ChromaSquare
{
    row, column: u8
}

private func listChromaSquares()->[ChromaSquares] ChromaSquare
{
    var result: #returntype
    var index:  u64
    for count, row in ChromaRowCount
    {
        for column in count
        {
            result[index] = {cast(u8, row), column}
            index         += 1
        }
    }

    return result
}

private const ChromaSquareTable = #run listChromaSquares()

// Powers of two at the middle of each step of an octave.
private func listOctave!{Steps: u32}()->[Steps] f64
{
    var result: #returntype
    for step in Steps
    {
        result[step] = Math.exp2((cast(f64, step) + 0.5) / Steps)
    }

    return result
}

private const WideOctave   = #run listOctave!{256}()
private const PackedOctave = #run listOctave!{64}()

// Computes a power of two in the normal range.
#[Swag.Inline]
private func powerOfTwo(exponent: s64)->f64 => cast #bit(f64, cast(u64, exponent + 1023) << 52)

// Converts a sign and a 15-bit logarithm to luminance.
#[Swag.Inline]
private func wideLuminance(sample: u32)->f64
{
    let level = sample & 0x7FFF
    if not level
    {
        return 0
    }

    let luminance = WideOctave[level & 255] * powerOfTwo(cast(s64, level >> 8) - 64)
    return sample & 0x8000 ? -luminance : luminance
}

// Converts a 10-bit logarithm to luminance.
#[Swag.Inline]
private func packedLuminance(level: u32)->f64
{
    return level ? PackedOctave[level & 63] * powerOfTwo(cast(s64, level >> 6) - 12) : 0.0
}

// Returns linear RGB with Rec. 709 primaries around the equal-energy white of the format.
#[Swag.Inline]
private func logLuvPixel(luminance, u, v: f64)->[3] f32
{
    if luminance <= 0
    {
        return [0.0, 0.0, 0.0]
    }

    let scale = luminance / (4 * v)
    let x     = 9 * u * scale
    let z     = (12 - 3 * u - 20 * v) * scale
    return [cast(f32, 2.690 * x - 1.276 * luminance - 0.414 * z),
            cast(f32, -1.022 * x + 1.978 * luminance + 0.044 * z),
            cast(f32, 0.061 * x - 0.224 * luminance + 1.163 * z)]
}

// Expands the byte planes of one row, from the most significant one. Returns the bytes read.
private func unpackLogRow(row: [..] u32, source: [..] const u8, planes: u32)->u64 fail
{
    var at: u64
    for ref sample in row
    {
        deref sample = 0
    }

    for plane in planes
    {
        let shift = (planes - 1 - plane) * 8
        var x: u64
        while x < row.count
        {
            if at >= source.count
            {
                fail InvalidFormatError{"TIFF LogLuv row is truncated"}
            }

            let code   = source[at]
            let repeat = code >= 128
            let count  = repeat ? cast(u64, code) - 126 : cast(u64, code)
            let bytes  = repeat ? 1_u64 : count
            at += 1
            if bytes > source.count - at or count > row.count - x
            {
                fail InvalidFormatError{"TIFF LogLuv run exceeds its row"}
            }

            for i in count
            {
                row[x + i] |= cast(u32, source[at + (repeat ? 0_u64 : i)]) << shift
            }

            at += bytes
            x  += count
        }
    }

    return at
}

// Writes the floats of one row in the bytes of `target`.
private func writeLogRow(row: [..] const u32, target: [..] u8, planes: u32)
{
    if planes == 2
    {
        for sample, x in row
        {
            Slice.storeAt(target, cast(u64, x) * #sizeof(f32), cast(f32, wideLuminance(sample)))
        }

        return
    }

    const Step = 1.0_f64 / 410
    for sample, x in row
    {
        let u = (cast(f64, (sample >> 8) & 255) + 0.5) * Step
        let v = (cast(f64, sample & 255) + 0.5) * Step
        Slice.storeAt(target, cast(u64, x) * LogLuvPixelBytes, logLuvPixel(wideLuminance(sample >> 16), u, v))
    }
}

private func writePackedLogRow(source: [..] const u8, target: [..] u8)
{
    for x in source.count / PackedLogLuvBytes
    {
        let bytes  = source[x * PackedLogLuvBytes until]
        let sample = (cast(u32, bytes[0]) << 16) | (cast(u32, bytes[1]) << 8) | bytes[2]
        let index  = sample & 0x3FFF
        var u      = NeutralU
        var v      = NeutralV
        if index < ChromaSquares
        {
            let square = ChromaSquareTable[index]
            u = ChromaRowStart[square.row] + (cast(f64, square.column) + 0.5) * ChromaStep
            v = ChromaFirstRow + (cast(f64, square.row) + 0.5) * ChromaStep
        }

        Slice.storeAt(target, x * LogLuvPixelBytes, logLuvPixel(packedLuminance(sample >> 14), u, v))
    }
}

// Decodes the rows of a block to one luminance or three RGB floats per pixel.
func unpackLogBlock(source: [..] const u8, width, rows: u64, channels: u32, packed: bool, target: *Array!{u8}) fail
    where ends target
{
    let rowBytes = width * channels * #sizeof(f32)
    if packed and source.count < width * rows * PackedLogLuvBytes
    {
        fail InvalidFormatError{"TIFF LogLuv block is truncated"}
    }

    // Every byte plane needs two bytes for each run of 129 pixels.
    if not packed and source.count < rows * ((width + 128) / 129) * 2 * (channels == 1 ? 2_u64 : 4_u64)
    {
        fail InvalidFormatError{"TIFF LogLuv block is truncated"}
    }

    let output = blockBytes(target, rowBytes * rows)
    if packed
    {
        for y in rows
        {
            let first = y * width * PackedLogLuvBytes
            writePackedLogRow(source[first until first + width * PackedLogLuvBytes], output[y * rowBytes until (y + 1) * rowBytes])
        }

        return
    }

    let planes = channels == 1 ? 2_u32 : 4_u32
    var samples: Array!{u32}
    var at:      u64
    samples.resize(width)
    for y in rows
    {
        at += try unpackLogRow(samples.toSlice(), source[at until], planes)
        writeLogRow(samples.toSlice(), output[y * rowBytes until (y + 1) * rowBytes], planes)
    }
}
