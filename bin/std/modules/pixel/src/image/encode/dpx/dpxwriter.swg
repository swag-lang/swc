//! Format: SMPTE Digital Picture Exchange (DPX).
//! Supported: Uncompressed 8-, 10-, 12- and 16-bit grayscale, RGB and RGBA in either byte order.
//! Role: Writes a DPX header and converts Pixel rows to the selected integer packing.
//
#global namespace Dpx
#global private

using Swag, Core, Core.Errors

// Selects the sample arrangement for 10- and 12-bit DPX output.
public enum Packing: u16
{
    Packed  = 0       // Consecutive samples span 32-bit words.
    FilledA = 1       // Aligns samples toward the most significant side of each group.
    FilledB = 2       // Aligns samples toward the least significant side of each group.
}

// Controls the precision and byte order of a DPX frame.
public struct EncodeOptions
{
    public
    {
        bitDepth: u8                        // Zero selects 8 or 16 bits from the source precision.
        packing:  Packing = .FilledA        // Applies to 10- and 12-bit samples.
        bigEndian = true                    // Writes SDPX; false writes XPDS.
    }
}

internal struct Encoder {}

const HeaderBytes = 2048_u64

struct WriteLayout
{
    depth:      u8
    packing:    Packing
    bigEndian:  bool
    descriptor: u8
    format:     PixelFormat
    rowSamples: u64
    payload:    u64
    pitch:      u64
    total:      u64
}

#[Swag.Inline]
func save16(target: [*] u8, value: u16, big: bool)
{
    cast([*] u16, target)[0] = big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)
}

#[Swag.Inline]
func save32(target: [*] u8, value: u32, big: bool)
{
    cast([*] u32, target)[0] = big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value)
}

func planWrite(source: const *Image, options: EncodeOptions)->WriteLayout fail
{
    let input = source.pixelFormat
    let depth = options.bitDepth ? options.bitDepth : (input.bitDepth() > 8 ? 16_u8 : 8_u8)
    if depth != 8 and depth != 10 and depth != 12 and depth != 16
    {
        fail BadParameterError{"DPX encoder sample depth must be 8, 10, 12 or 16"}
    }
    if cast(u16, options.packing) > cast(u16, Packing.FilledB)
    {
        fail BadParameterError{"DPX encoder packing is invalid"}
    }

    let channels = input.hasAlpha() ? 4_u64 : (input.channels() == 1 ? 1_u64 : 3_u64)
    let format = outputFormat(channels, depth)
    let descriptor = channels == 1 ? 6_u8 : (channels == 3 ? 50_u8 : 51_u8)
    let width = cast(u64, source.width)
    let height = cast(u64, source.height)
    let rowSamples = width * channels
    let packing = depth == 10 or depth == 12 ? options.packing : Packing.Packed
    var payload: u64
    if depth == 10 and packing != .Packed
    {
        payload = (rowSamples + 2) / 3 * 4
    }
    else if (depth == 10 or depth == 12) and packing == .Packed
    {
        payload = (rowSamples * depth + 31) / 32 * 4
    }
    else
    {
        payload = rowSamples * (depth == 8 ? 1 : 2)
    }

    let pitch = (payload + 3) & ~3_u64
    if pitch > (cast(u64, Swag.U32.Max) - HeaderBytes) / height or
       rowSamples * cast(u64, depth == 8 ? 1 : 2) > Swag.S32.Max
    {
        fail UnsupportedFormatError{"DPX frame exceeds the file or row size limit"}
    }
    return {depth, packing, options.bigEndian, descriptor, format, rowSamples, payload, pitch, HeaderBytes + pitch * height}
}

func writeHeader(header: [*] u8, width, height: s32, layout: const *WriteLayout)
{
    const MagicBig    = 0x5344_5058_u32 // SDPX
    const MagicLittle = 0x5850_4453_u32 // XPDS
    const Version     = 0x5632_2E30_u32 // V2.0
    let big = layout.bigEndian
    Memory.set(header, 0, HeaderBytes)
    save32(header, big ? MagicBig : MagicLittle, true)
    save32(header + 4, cast(u32, HeaderBytes), big)
    save32(header + 8, Version, true)
    save32(header + 16, cast(u32, layout.total), big)
    save32(header + 20, 1, big)      // A new header, independent of other frames.
    save32(header + 24, 1664, big)   // Generic header length.
    save32(header + 28, 384, big)    // Industry header length.
    save32(header + 660, Undefined, big)
    save16(header + 770, 1, big)
    save32(header + 772, cast(u32, width), big)
    save32(header + 776, cast(u32, height), big)

    let element = header + ElementOffset
    save32(element + 4, Undefined, big)
    save32(element + 8, Undefined, big)
    save32(element + 12, Undefined, big)
    save32(element + 16, Undefined, big)
    element[20] = layout.descriptor
    element[23] = layout.depth
    save16(element + 24, cast(u16, layout.packing), big)
    save32(element + 28, cast(u32, HeaderBytes), big)
    save32(element + 32, cast(u32, layout.pitch - layout.payload), big)

    save32(header + 1628, 1, big) // Square sample aspect ratio.
    save32(header + 1632, 1, big)
}

#[Swag.Inline]
func(Bits: u32) quantize(value: u16)->u32
{
    const Maximum = (1_u32 << Bits) - 1
    let scaled = cast(u32, value) * Maximum + 32767
    return (scaled + (scaled >> 16) + 1) >> 16
}

func(Big: bool, Pad: u32, Gray: bool) writeFilled10(source: const [*] u16, target: [*] u8, count: u64)
{
    const FirstShift = Gray ? Pad : Pad + 20
    const LastShift = Gray ? Pad + 20 : Pad
    let groups = count / 3
    for i in groups
    {
        let first = quantize!{10}(source[i * 3])
        let second = quantize!{10}(source[i * 3 + 1])
        let third = quantize!{10}(source[i * 3 + 2])
        save32(target + i * 4, (first << FirstShift) | (second << (Pad + 10)) | (third << LastShift), Big)
    }
    let tail = count % 3
    if tail
    {
        var word = quantize!{10}(source[groups * 3]) << FirstShift
        if tail == 2
        {
            word |= quantize!{10}(source[groups * 3 + 1]) << (Pad + 10)
        }
        save32(target + groups * 4, word, Big)
    }
}

func(Big: bool, Bits: u32) writePacked(source: const [*] u16, target: [*] u8, count: u64)
{
    var word: u64
    var bits: u32
    var offset = 0_u64
    for i in count
    {
        word |= cast(u64, quantize!{Bits}(source[i])) << bits
        bits += Bits
        if bits >= 32
        {
            save32(target + offset, cast #wrap(u32, word), Big)
            offset += 4
            bits -= 32
            word >>= 32
        }
    }
    if bits
    {
        save32(target + offset, cast(u32, word), Big)
    }
}

func(Big: bool, Shift: u32) writeFilled12(source: const [*] u16, target: [*] u8, count: u64)
{
    for i in count
    {
        save16(target + i * 2, cast(u16, (quantize!{12}(source[i]) << Shift)), Big)
    }
}

func(Big: bool) writeRow(source: const [*] u8, target: [*] u8, layout: const *WriteLayout)
{
    let words = cast(const [*] u16, source)
    let count = layout.rowSamples
    switch layout.depth
    {
    case 8:
        Memory.copy(target, source, count)
    case 10:
        if layout.packing == .Packed
        {
            writePacked!{Big, 10}(words, target, count)
        }
        else if layout.packing == .FilledA
        {
            if layout.descriptor == 6
            {
                writeFilled10!{Big, 2, true}(words, target, count)
            }
            else
            {
                writeFilled10!{Big, 2, false}(words, target, count)
            }
        }
        else if layout.descriptor == 6
        {
            writeFilled10!{Big, 0, true}(words, target, count)
        }
        else
        {
            writeFilled10!{Big, 0, false}(words, target, count)
        }
    case 12:
        if layout.packing == .Packed
        {
            writePacked!{Big, 12}(words, target, count)
        }
        else if layout.packing == .FilledA
        {
            writeFilled12!{Big, 4}(words, target, count)
        }
        else
        {
            writeFilled12!{Big, 0}(words, target, count)
        }
    case 16:
        if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            swapSampleBytes!{16}(source, target, count)
        }
        else
        {
            Memory.copy(target, source, count * 2)
        }
    }
}

func(Big: bool) writeRows(image: const *Image, target: [*] u8, layout: const *WriteLayout)
{
    let height = cast(u64, image.height)
    let stride = cast(u64, image.rowStride)
    let pixels = image.pixels.storage()
    let padding = layout.pitch - layout.payload
    for y in height
    {
        let source = pixels + (height - 1 - y) * stride
        let row = target + y * layout.pitch
        writeRow!{Big}(source, row, layout)
        if padding
        {
            Memory.set(row + layout.payload, 0, padding)
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"DPX - Digital Picture Exchange", ".dpx"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: any?) fail
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"DPX encoder options must be Dpx.EncodeOptions"}
            }
            settings = cast(const *EncodeOptions, options.buffer)[]
        }

        let layout = try planWrite(&img, settings)
        var converted: Image
        var source: const *Image = &img
        if img.pixelFormat != layout.format
        {
            converted = img.convertedTo(layout.format)
            source = &converted
        }

        let bytes = buf.reserveInPlace(layout.total)
        writeHeader(bytes, source.width, source.height, &layout)
        if layout.bigEndian
        {
            writeRows!{true}(source, bytes + HeaderBytes, &layout)
        }
        else
        {
            writeRows!{false}(source, bytes + HeaderBytes, &layout)
        }
    }
}
