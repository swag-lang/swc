#global #[Swag.Proven(.BoundCheck)]
//! Format: JPEG Network Graphics (JNG) encoder component.
//! Supported: Eight-bit grayscale and color JPEG, sequential or progressive, with optional exact Deflate alpha.
//! Role: This file owns the JNG stream and delegates image compression to the native JPEG and PNG encoders.

#global namespace Jng

using Core, Core.Errors

private const Signature:  [8] u8 = [0x8B, 'J', 'N', 'G', 13, 10, 26, 10]
private const TypeHeader: [4] u8 = ['J', 'H', 'D', 'R']
private const TypeColor:  [4] u8 = ['J', 'D', 'A', 'T']
private const TypeEnd:    [4] u8 = ['I', 'E', 'N', 'D']

// Configures JPEG color compression and lossless alpha in a JNG image.
public struct EncodeOptions
{
    public
    {
        jpeg: Jpg.EncodeOptions          // Quality, chroma sampling, and progressive coding for color.
        alphaCompressionLevel = Compress.Deflate.CompressionLevel.Default     // Deflate compression level for the alpha plane.
        alphaFiltering        = true     // Select adaptive PNG scanline filters for the alpha plane.
    }
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JNG - JPEG Network Graphics", ".jng"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        var settings: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"JNG encoder options must be Jng.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, unwrap options.buffer)
        }

        let grayscale = image.pixelFormat == .Gray8 or image.pixelFormat == .GrayAlpha8
        let hasAlpha  = image.pixelFormat.hasAlpha()
        if not grayscale and
           image.pixelFormat != .RGB8 and
           image.pixelFormat != .BGR8 and
           image.pixelFormat != .RGBA8 and
           image.pixelFormat != .BGRA8
        {
            fail UnsupportedFormatError{"JNG encoder supports eight-bit grayscale and RGB images with optional alpha"}
        }

        let color = image.pixelFormat == .GrayAlpha8 ? try image.convertedTo(.Gray8).encode("color.jpg", settings.jpeg) :
                    try image.encode("color.jpg", settings.jpeg)
        try Png.validateChunkLength(color.count())

        var sink = ByteSink.createMemory(result)
        try sink.write(Signature)
        let colorType = cast(u8, (grayscale ? 8 : 10) + (hasAlpha ? 4 : 0))
        var header: [16] u8
        cast([*] u32, ref header[0])[0] = Math.nativeToBigEndian(cast(u32, image.width))
        cast([*] u32, ref header[4])[0] = Math.nativeToBigEndian(cast(u32, image.height))
        header[8]                       = colorType
        header[9]                       = 8
        header[10]                      = 8
        header[11]                      = settings.jpeg.progressive ? 8 : 0
        header[12]                      = hasAlpha ? 8 : 0
        try Png.writeFramedChunk(ref sink, TypeHeader, header)

        var crc: Hash.Crc32
        crc.update(TypeColor)
        try sink.writeBigEndian(cast(u32, color.count()))
        try sink.write(TypeColor)
        for bucket in color
        {
            if bucket.count
            {
                let bytes = Swag.makeSlice(unwrap bucket.data, bucket.count)
                crc.update(bytes)
                try sink.write(bytes)
            }
        }

        try sink.writeBigEndian(crc.value())

        if hasAlpha
        {
            try writeAlpha(ref sink, image, settings)
        }

        try Png.writeFramedChunk(ref sink, TypeEnd, "")
        try sink.close()
    }
}

private func writeAlpha(sink: *ByteSink, image: Image, options: EncodeOptions) fail
{
    var alpha  = Image.create(image.width, image.height, .Gray8)
    let source = image.pixels.storage() + image.bytesPerPixel - 1
    let output = alpha.pixels.storage()
    for i in alpha.pixels.count
    {
        output[i] = source[i * image.bytesPerPixel]
    }

    let png = Png.EncodeOptions{compressionLevel: options.alphaCompressionLevel, filtering: options.alphaFiltering}
    try Png.Encoder.writeGrayscalePayload(sink, alpha, png)
}
