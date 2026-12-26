#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Format: Phase One IIQ with an outer TIFF preview and an inner camera directory.
//! Role: Recognizes the container and reads its camera orientation for the stored preview.

#global namespace Raw

using Swag, Core, Core.Errors

private const IiqBase        = 8_u64
internal const IiqHeaderSize = 20_u32

internal func hasIiqSignature(bytes: [..] const u8)->bool
{
    if bytes.count < IiqHeaderSize
    {
        return false
    }

    let little = bytes[0] == 'I' and bytes[1] == 'I'
    if (not little and (bytes[0] != 'M' or bytes[1] != 'M')) or Tiff.rd16(bytes.buffer + 2, little) != 42
    {
        return false
    }

    let privateOrder = Tiff.rd32(bytes.buffer + IiqBase, true)
    if privateOrder != 0x49494949 and privateOrder != 0x4D4D4D4D
    {
        return false
    }

    // The remaining low byte is the Phase One container revision.
    return Tiff.rd32(bytes.buffer + IiqBase + 4, privateOrder == 0x49494949) >> 8 == 0x526177
}

// The caller has validated the Phase One signature with hasIiqSignature.
internal func readIiqOrientation(bytes: [..] const u8)->u32 fail
{
    let little   = bytes[IiqBase] == 'I'
    let relative = cast(u64, Tiff.rd32(bytes.buffer + IiqBase + 8, little))
    if relative < 12 or relative > bytes.count - IiqBase - 8
    {
        fail InvalidFormatError{"Phase One camera directory is outside the file"}
    }

    let directory = bytes.buffer + IiqBase + relative
    let count     = Tiff.rd32(directory, little)
    if count > 8192
    {
        fail UnsupportedFormatError{"Phase One camera directory exceeds the preview reader limit"}
    }

    if cast(u64, count) * 16 > bytes.count - IiqBase - relative - 8
    {
        fail InvalidFormatError{"Phase One camera directory is truncated"}
    }

    const Orientations: [4] u32 = [1, 6, 8, 3]
    for index in count
    {
        let entry = directory + 8 + cast(u64, index) * 16
        if Tiff.rd32(entry, little) == 0x0100 and Tiff.rd32(entry + 8, little) == 4
        {
            return Orientations[Tiff.rd32(entry + 12, little) & 3]
        }
    }

    return 0
}
