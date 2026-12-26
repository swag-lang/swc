//! Reconstructs OpenEXR HTJ2K and LJ2K chunks, which hold a high-throughput JPEG 2000 codestream
//! after a table that maps its components to channels.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

const Htj2k256Compression = 10_u8
const Htj2k32Compression  = 11_u8
const Lj2kCompression     = 12_u8

#[Swag.Inline]
func isJ2k(compression: u8)->bool => compression >= Htj2k256Compression and compression <= Lj2kCompression

// Undoes the 2.2 power up to one, then exponential, that OpenEXR 3.5.0 applied before lossy coding.
private func undoPerceptualCurve(value: f64)->f64
{
    const Gamma = cast(f64, 2.2_f32)
    let magnitude = Math.abs(value)
    let linear    = magnitude <= 1 ? Math.pow(magnitude, Gamma) : Math.exp(Gamma * (magnitude - 1))
    return value < 0 ? -linear : linear
}

// Converts a lossy sample of an early LJ2K file to the bits of a half or float.
private func convertEarlySample(value: s32, sampleBytes: u64)->u32
{
    // The largest finite sample maps to the largest integer.
    const HalfScale  = cast(f64, 5424.23808866629)
    const FloatScale = cast(f64, 51961246.180338)
    if sampleBytes == 2
    {
        let clamped = Math.clamp(value, -32767, 32767)
        return floatToHalf(cast(f32, undoPerceptualCurve(clamped / HalfScale)))
    }

    let linear = undoPerceptualCurve(value / FloatScale)
    return cast #bit(u32, cast(f32, Math.clamp(linear, -cast(f64, Swag.F32.Max), cast(f64, Swag.F32.Max))))
}

func decodeJ2k(packed: [..] const u8, expected: u64, compression: u8, width, rows: s32, planes: [..] const ChunkPlane, reordered: *Array!{u8}) fail
    where ends reordered
{
    const ChunkMagic  = 0x4854_u16     // "HT".
    const LookupMagic = 0x484C_u16     // "HL", in which the codestream carries the curve of lossy samples.
    const PrefixBytes = 6_u64
    if packed.count < PrefixBytes + 2
    {
        fail InvalidFormatError{"OpenEXR JPEG 2000 chunk is truncated"}
    }

    let magic = Math.readBigEndian!{u16}(packed, 0)
    if magic != ChunkMagic and (magic != LookupMagic or compression != Lj2kCompression)
    {
        fail InvalidFormatError{"OpenEXR JPEG 2000 chunk has an invalid header"}
    }

    // Bytes after the component table are reserved.
    let tableBytes = cast(u64, Math.readBigEndian!{u32}(packed, 2))
    let count      = cast(u64, Math.readBigEndian!{u16}(packed, PrefixBytes))
    if tableBytes > packed.count - PrefixBytes or tableBytes < 2 + count * 2 or count != planes.count
    {
        fail InvalidFormatError{"OpenEXR JPEG 2000 chunk has an invalid channel table"}
    }

    reordered.resizeUninitialized(expected)
    var targets: Array!{Jp2.PlaneTarget}
    var seen:    Array!{bool}
    seen.resize(count)
    for component in count
    {
        let channel = Math.readBigEndian!{u16}(packed, PrefixBytes + 2 + component * 2)
        if channel >= count or seen[channel]
        {
            fail InvalidFormatError{"OpenEXR JPEG 2000 chunk has an invalid channel table"}
        }

        seen[channel] = true
        let plane = ref planes[channel]
        let count = plane.rows ? (plane.rows - 1) * plane.stride + plane.width * plane.sampleBytes : 0
        let bytes = reordered.toSlice()[plane.offset until plane.offset + count]
        #[Swag.Trusted("The slice has every row that the target describes, and `reordered` keeps its storage until the codestream is decoded")]
        {
            targets.add({bytes.buffer, plane.stride, plane.sampleBytes, plane.width, plane.rows})
        }
    }

    let early = compression == Lj2kCompression and magic == ChunkMagic
    try Jp2.decodePlanes(packed[PrefixBytes + tableBytes to],
                         cast(u32, width),
                         cast(u32, rows),
                         targets.toSlice(),
                         lossy: compression == Lj2kCompression,
                         convertLossy: early ? ref convertEarlySample : null)
}
