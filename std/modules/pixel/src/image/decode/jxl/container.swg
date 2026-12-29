//! Format: JPEG XL file containers (ISO/IEC 18181-2).
//! Role: Locates a complete codestream or joins its numbered partial boxes.

#global namespace Jxl
#global private
#global #[Swag.StrictSafety]

using Core, Core.Errors

const SignatureBox: [12] u8 = [0, 0, 0, 12, 'J', 'X', 'L', ' ', 13, 10, 0x87, 10]
const CompleteBox = 0x6A786C63_u32     // jxlc
const PartialBox  = 0x6A786C70_u32     // jxlp
const ExifBox     = 0x45786966_u32
const XmpBox      = 0x786D6C20_u32     // "xml " box.
const JpegBox     = 0x6A627264_u32     // jbrd
const BrotliBox   = 0x62726F62_u32     // brob, a compressed box of another type.
const FirstBox    = 0x4A584C20_u32     // The signature of another file.

const MaxMetadataBytes = 64_u64 * 1024 * 1024

// A part of a file.
internal struct ByteRange
{
    start, count: u64
}

impl ByteRange
{
    #[Swag.Inline]
    internal mtd const of(bytes: [..] const u8)->[..] const u8
        where result from bytes
    {
        return bytes[.start until .start + .count]
    }
}

internal struct Container
{
    codestream: ByteRange      // In the joined parts, or in the file when no part was joined.
    jpeg:       ByteRange      // What the original JPEG has beyond the picture.
    exif:       Array!{u8}     // A TIFF block.
    xmp:        Array!{u8}
}

impl Container
{
    internal mtd const bytes(data: [..] const u8, joined: *const Array!{u8})->[..] const u8
        where result from data or joined
    {
        return .codestream.of(joined.isEmpty() ? data : joined.toSlice())
    }
}

// Keeps the metadata of a box, which can be compressed. A damaged one does not prevent reading the picture.
func readMetadataBox(view: *Container, kind: u32, body: [..] const u8)
{
    var source = kind
    var plain  = body
    var unpacked: Array!{u8}
    if kind == BrotliBox
    {
        if body.count < 4
        {
            return
        }

        source = boxWord(body)
        if source != ExifBox and source != XmpBox
        {
            return
        }

        unpacked = catch Compress.Brotli.decompress(body[4 to], MaxMetadataBytes)
        {
            return
        }
        plain    = unpacked.toSlice()
    }

    switch source
    {
    case ExifBox:
        if plain.count >= 4
        {
            let tiff = cast(u64, boxWord(plain)) + 4
            if tiff < plain.count
            {
                view.exif.clear()
                view.exif.add(plain[tiff to])
            }
        }

    case XmpBox:
        view.xmp.clear()
        view.xmp.add(plain)
    }
}

#[Swag.Inline]
internal func boxWord(data: [..] const u8)->u32 => Math.readBigEndian!{u32}(data, 0)

internal func openContainer(data: [..] const u8, joined: *Array!{u8}, options: DecodeOptions)->Container fail
    where ends joined
{
    if options.maxInputBytes and data.count > options.maxInputBytes
    {
        fail UnsupportedFormatError{"JPEG XL exceeds the encoded byte limit"}
    }

    joined.clear()
    if data.count >= 2 and data[0] == 255 and data[1] == 10
    {
        return {codestream: {0, data.count}}
    }

    if data.count < SignatureBox.count or not Slice.equals(data[until SignatureBox.count], SignatureBox)
    {
        fail InvalidFormatError{"JPEG XL file signature is invalid"}
    }

    var result:   Container
    var offset = cast(u64, SignatureBox.count)
    var nextPart: u32
    var finished: bool
    while offset < data.count
    {
        let remain = data.count - offset
        if remain < 8
        {
            fail InvalidFormatError{"JPEG XL box header is truncated"}
        }

        let first      = data[offset to]
        var headerSize = 8_u64
        var size       = cast(u64, boxWord(first))
        let kind       = boxWord(first[4 to])
        if not size
        {
            size = remain
        }
        else if size == 1
        {
            if remain < 16
            {
                fail InvalidFormatError{"JPEG XL extended box size is truncated"}
            }

            size       = (cast(u64, boxWord(first[8 to ])) << 32) | boxWord(first[12 to])
            headerSize = 16
        }

        if size < headerSize or size > remain
        {
            fail InvalidFormatError{"JPEG XL box exceeds its file"}
        }

        if kind == FirstBox
        {
            break     // Readers show the first of several concatenated files.
        }

        let place = ByteRange{offset + headerSize, size - headerSize}
        let body  = place.of(data)
        switch kind
        {
        case CompleteBox:
            if finished or nextPart or not body.count
            {
                fail InvalidFormatError{"JPEG XL complete codestream is empty or duplicated"}
            }

            result.codestream = place
            finished = true

        case PartialBox:
            if finished or body.count < 4
            {
                fail InvalidFormatError{"JPEG XL partial codestream is invalid or duplicated"}
            }

            let index = boxWord(body)
            if (index & 0x7FFF_FFFF) != nextPart
            {
                fail InvalidFormatError{"JPEG XL partial codestream boxes are out of sequence"}
            }

            joined.add(body[4 to])
            nextPart += 1
            finished = (index & 0x8000_0000) != 0

        case ExifBox, XmpBox, BrotliBox:
            readMetadataBox(ref result, kind, body)

        case JpegBox:
            result.jpeg = place
        }

        offset += size
    }

    if nextPart
    {
        result.codestream = {0, joined.count}
    }

    if not finished or not result.codestream.count
    {
        fail InvalidFormatError{"JPEG XL container has no complete codestream"}
    }

    return result
}

const JxlFileType: [20] u8 = [0, 0, 0, 20, 'f', 't', 'y', 'p', 'j', 'x', 'l', ' ',
                              0, 0, 0, 0, 'j', 'x', 'l', ' ']

func appendBoxHeader(output: *ConcatBuffer, kind: u32, count: u64)
{
    if count <= Swag.U32.Max - 8
    {
        output.addBigEndian(cast(u32, count + 8))
        output.addBigEndian(kind)
    }
    else
    {
        output.addBigEndian(1_u32)
        output.addBigEndian(kind)
        let size = Math.nativeToBigEndian(count + 16)
        output.addNative(size)
    }
}

internal func writeContainer(output: *ConcatBuffer, exif, xmp: [..] const u8, codestream: *ConcatBuffer)
    where ends output.firstBucket
    where output.firstBucket apart from codestream
{
    output.addBytes(SignatureBox)
    output.addBytes(JxlFileType)
    if exif.count
    {
        appendBoxHeader(output, ExifBox, exif.count + 4)
        output.addBigEndian(0_u32)     // TIFF starts immediately after the offset field.
        output.addBytes(exif)
    }

    if xmp.count
    {
        appendBoxHeader(output, XmpBox, xmp.count)
        output.addBytes(xmp)
    }

    appendBoxHeader(output, CompleteBox, codestream.count())
    for bucket in deref codestream where bucket.count
    {
        output.addBytes(bucket.bytes(), false)
    }
}
