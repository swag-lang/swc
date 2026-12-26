#global #[Swag.StrictSafety]

//! Format: Windows Bitmap (BMP) encoder component.
//! Supported: Uncompressed 24- and 32-bit RGB/BGR source images with four-byte row alignment.
//! Not supported: Paletted, RLE, bitfield, and embedded-compression output.
//! Role: This file owns container header emission, validation, encoder registration, and top-level pixel dispatch.
//
#global namespace Bmp

using Core, Core.Errors

// Configures the BMP container around the encoded pixels.
public struct EncodeOptions
{
    // Includes the BMP file header by default. Disable it for a packed DIB, such as CF_DIB.
    public fileHeader = true
}

// Encodes 24-bit or 32-bit uncompressed Windows BMP images.
internal struct Encoder {}

// Encodes an image as BMP and returns the encoded bytes in one owned buffer.
//
// Premultiplied images are converted to straight alpha. Invalid images and BMP
// encoding errors are reported through `fail`.
public func encodeToBytes(image: Image, options: EncodeOptions = {})->Array!{u8} fail
{
    var buffer = try image.encodeWith!{Encoder}(options)
    return buffer.moveToArray()
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"BMP - Windows Bitmap", ".bmp"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        var userOptions: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"BMP encoder options must be Bmp.EncodeOptions"}
            }

            userOptions = assume cast(EncodeOptions, options)
        }

        if image.width <= 0 or image.height <= 0 or not image.pixels.buffer
        {
            fail InvalidFormatError{"invalid image"}
        }

        if image.pixelFormat != .BGR8 and
           image.pixelFormat != .BGRA8 and
           image.pixelFormat != .RGB8 and
           image.pixelFormat != .RGBA8
        {
            fail UnsupportedFormatError{"BMP encoding accepts only 8-bit RGB and BGR pixels"}
        }

        if image.width > Swag.S32.Max / image.bytesPerPixel or image.height > Swag.S32.Max / image.width
        {
            fail UnsupportedFormatError{"image is too big"}
        }

        let rowBytes  = cast(u64, image.width) * image.bytesPerPixel
        let stride    = rowStride(image.width, image.bitsPerPixel)
        let imageSize = stride * cast(u64, image.height)
        let fileSize  = (userOptions.fileHeader ? cast(u64, #sizeof(FileHeader)) : 0) + #sizeof(Header) + imageSize
        if fileSize > Swag.U32.Max
        {
            fail UnsupportedFormatError{"image is too big"}
        }

        result.grow(fileSize)

        if userOptions.fileHeader
        {
            with var fileHeader: FileHeader
            {
                .bfType    = 0x4D42
                .bfSize    = cast(u32, fileSize)
                .bfOffBits = #sizeof(FileHeader) + #sizeof(Header)
            }

            result.addStruct(fileHeader)
        }

        with var header: Header
        {
            .biSize        = #sizeof(Header)
            .biWidth       = image.width
            .biHeight      = image.height
            .biPlanes      = 1
            .biBitCount    = image.bitsPerPixel
            .biCompression = BI_RGB
            .biSizeImage   = cast(u32, imageSize)
        }

        let density = Metadata.densityOf(image.metadata.toSlice())
        if density.isKnown()
        {
            let meters = Metadata.perMeter(density)
            header.biXPelsPerMeter = meters[0]
            header.biYPelsPerMeter = meters[1]
        }

        result.addStruct(header)

        let target  = result.reserveInPlace(imageSize)
        let source  = image.pixels.toSlice()
        let padding = stride - rowBytes
        if not padding and (image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8)
        {
            Slice.copy(target, source[until imageSize])
            return
        }

        for y in image.height
        {
            let src = source[cast(u64, y) * rowBytes until cast(u64, y + 1) * rowBytes]
            let dst = target[cast(u64, y) * stride until cast(u64, y + 1) * stride]
            switch image.pixelFormat
            {
            case .RGB8:         PackedPixel.swapRedBlue24Row(src.buffer, dst.buffer, image.width)
            case .RGBA8:        PackedPixel.swapRedBlue32Row(src.buffer, dst.buffer, image.width)
            case .BGR8, .BGRA8: Slice.copy(dst[until rowBytes], src)
            default:            unreachable
            }

            if padding
            {
                Slice.clear(dst[rowBytes to])
            }
        }
    }
}
