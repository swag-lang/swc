//! Format: FITS floating-point tile quantization.
//! Role: Restores scaled samples, undefined pixels, and subtractive dithering.

#global namespace Fits

using Swag, Core, Core.Errors

private const DitherLength = 10000_u64

// The tiled FITS convention specifies a fixed Park–Miller sequence for all files.
private func buildDitherSequence()->[DitherLength] f32
{
    const Modulus = 2147483647_u64
    var result: #returntype
    var state = 1_u64
    for index in DitherLength
    {
        state         = (state * 16807) % Modulus
        result[index] = cast(f32, cast(f64, state) / cast(f64, Modulus))
    }

    return result
}

private const DitherSequence = #run buildDitherSequence()

private func readTileScalar(row: [*] const u8, field: TileScalar)->f64
{
    let address = row + field.column
    if field.bytes == 4
    {
        return cast(f64, cast #bit(f32, Math.bigEndianToNative(cast([*] const u32, address)[0])))
    }

    return cast #bit(f64, Math.bigEndianToNative(cast([*] const u64, address)[0]))
}

private struct Quantization
{
    scale, zero: f64
    hasBlank:    bool
    blank:       s32
    dithered, preserveZero: bool
    seed:        u64
}

#[Swag.Safety(.NaN, false)]
private func restoreQuantized!{T}(output: [*] T, input: [*] const u32, count: u64, parameters: *const Quantization)
{
    let mode = parameters.dithered
    var seed = parameters.seed
    var at   = mode ? cast(u64, DitherSequence[seed] * 500.0_f32) : 0_u64
    for index in count
    {
        let q = cast #bit(s32, Math.bigEndianToNative(input[index]))
        var value: f64
        if parameters.hasBlank and q == parameters.blank
        {
            value = F64.NaN
        }
        else if not parameters.preserveZero or q != -2147483646
        {
            let code   = cast(f64, q)
            let sample = mode ? code - cast(f64, DitherSequence[at]) + 0.5 : code
            value = sample * parameters.scale + parameters.zero
        }

        #static if T == f32
        {
            output[index] = cast(f32, value)
        }
        else if T == u32
        {
            output[index] = Math.nativeToBigEndian(cast #bit(u32, cast(f32, value)))
        }
        else
        {
            output[index] = Math.nativeToBigEndian(cast #bit(u64, value))
        }

        if mode
        {
            at += 1
            if at == DitherLength
            {
                seed = seed + 1 == DitherLength ? 0 : seed + 1
                at   = cast(u64, DitherSequence[seed] * 500.0_f32)
            }
        }
    }
}

internal func reconstructQuantized(output: [*] u8, input: [*] const u8, count: u64, row: [*] const u8, index: u64, layout: *const Layout, nativeFloats: bool) fail
{
    let format = ref layout.tile.quantized
    let scale  = readTileScalar(row, format.scale)
    let zero   = readTileScalar(row, format.zero)
    if not Math.isFinite(scale) or not Math.isFinite(zero)
    {
        fail InvalidFormatError{"FITS quantization parameters must be finite"}
    }

    let blank = format.blank.bytes ?
                cast #bit(s32, Math.bigEndianToNative(cast([*] const u32, row + format.blank.column)[0])) :
                format.defaultBlank
    let dithered  = format.mode != .Nearest
    let seed      = dithered ? (index + format.ditherSeed - 1) % DitherLength : 0_u64
    let transform = Quantization{scale * layout.scale, zero * layout.scale + layout.zero, format.hasBlank,
                                 blank, dithered, format.mode == .PreserveZero, seed}
    let words = cast([*] const u32, input)
    if nativeFloats
    {
        restoreQuantized!{f32}(cast([*] f32, output), words, count, ref transform)
    }
    else if layout.bitpix == -32
    {
        restoreQuantized!{u32}(cast([*] u32, output), words, count, ref transform)
    }
    else
    {
        restoreQuantized!{u64}(cast([*] u64, output), words, count, ref transform)
    }
}
