//! Format: Seattle FilmWorks SFW image decoder.
//! Supported: The main baseline JPEG image in compressed SFW94 containers, including abbreviated Huffman tables.
//! Not supported: SFW93, uncompressed SFW94, SFW98, and PWP photo albums.
//! Role: Restores the JPEG framing and orientation before returning the image.
//
#global namespace Sfw

using Swag, Core, Core.Errors

private const Magic: [5] u8 = ['S', 'F', 'W', '9', '4']
private const StartMarker: [4] u8 = [0xFF, 0xC8, 0xFF, 0xD0]
private const EndMarker: [2] u8 = [0xFF, 0xC9]
private const JfifIdentifier: [7] u8 = ['J', 'F', 'I', 'F', 0, 1, 0]

internal struct Decoder {}

private func jpegMarker(marker: u8)->u8 fail
{
    switch marker
    {
    case 0xD0: return 0xE0 // APP0
    case 0xCB: return 0xDB // DQT
    case 0xA0: return 0xC0 // SOF0
    case 0xA4: return 0xC4 // DHT
    case 0xCA: return 0xDA // SOS
    default:
        if marker == 0xDD or marker == 0xFE or (marker >= 0xE1 and marker <= 0xEF)
        {
            return marker // DRI, COM and additional application markers are unchanged.
        }

        fail UnsupportedFormatError{"unsupported marker in SFW JPEG header"}
    }
}

private func restoreJpeg(buffer: const [..] u8, decodePixels: bool)->Array!{u8} fail
{
    if buffer.count < Magic.count or not Slice.equals(buffer[0 until Magic.count], Magic)
    {
        fail InvalidFormatError{"invalid SFW94 signature"}
    }

    let relativeStart = Slice.findSubslice(buffer[Magic.count to], StartMarker)
    if relativeStart == Swag.U64.Max
    {
        fail InvalidFormatError{"SFW file has no compressed JPEG image"}
    }

    let start  = Magic.count + relativeStart
    let source = buffer.buffer
    var offset = start + 2
    var output: Array!{u8}
    output.reserve(768)
    output.add([0xFF_u8, 0xD8])
    while buffer.count - offset >= 4
    {
        if source[offset] != 0xFF
        {
            fail InvalidFormatError{"invalid SFW JPEG marker prefix"}
        }

        let marker     = try jpegMarker(source[offset + 1])
        let length     = (cast(u64, source[offset + 2]) << 8) | source[offset + 3]
        let nextMarker = offset + length + 2
        if length < 2 or nextMarker > buffer.count
        {
            fail InvalidFormatError{"invalid SFW JPEG segment length"}
        }

        let writeOffset = output.count
        output.add(buffer[offset until nextMarker])
        output[writeOffset + 1] = marker
        if offset == start + 2
        {
            if length < 16 or not Slice.equals(buffer[offset + 4 until offset + 9], Magic)
            {
                fail InvalidFormatError{"invalid SFW JPEG application header"}
            }

            Memory.copy(output.storage() + writeOffset + 4, JfifIdentifier.buffer, JfifIdentifier.count)
        }

        offset = nextMarker
        if marker == 0xDA
        {
            // Thumbnail and file metadata can follow the image. Only the first scan belongs
            // to the primary baseline JPEG, and its payload uses normal JPEG byte stuffing.
            let length = Slice.findSubslice(buffer[offset to], EndMarker)
            if length == Swag.U64.Max
            {
                fail InvalidFormatError{"SFW JPEG end marker is missing"}
            }

            if decodePixels
            {
                output.add(buffer[offset until offset + length])
            }

            output.add([0xFF_u8, 0xD9])
            return #move output
        }
    }

    fail InvalidFormatError{"SFW JPEG scan header is missing"}
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Seattle FilmWorks", ".sfw"}

    mtd impl decode(buffer: const [..] u8, options: DecodeOptions)->Image fail
    {
        // Abbreviated SFW scans use the JPEG decoder's standard Huffman tables. If the file
        // supplies tables, the restored DHT segments take their normal precedence.
        let jpeg = try restoreJpeg(buffer, options.decodePixels)
        var image = try Image.decode("frame.jpg", jpeg.toSlice(), options)
        if options.decodePixels
        {
            image.flip()
        }

        return #move image
    }
}
