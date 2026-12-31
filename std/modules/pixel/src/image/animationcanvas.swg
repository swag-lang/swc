//! Updates and restores the owned canvas of an animation reader.
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

impl ImageReader
{
    mtd clearRectangle(frame: ImageFrameInfo)
    {
        let bottom = .canvas.height - frame.y - frame.height
        let stride = cast(u64, .canvas.rowStride)
        let size   = cast(u64, .canvas.bytesPerPixel)
        let target = .canvas.pixels.toSlice()[cast(u64, bottom) * stride + cast(u64, frame.x) * size to]
        let color  = .info.background
        if .canvas.pixelFormat == .RGBA8
        {
            let packed = cast(u32, color.r) | (cast(u32, color.g) << 8) |
                         (cast(u32, color.b) << 16) | (cast(u32, color.a) << 24)
            for y in frame.height
            {
                let row = target[cast(u64, y) * stride to][until cast(u64, frame.width) * 4]
                for x in row.count / 4
                {
                    Slice.storeAt(row, x * 4, packed)
                }
            }

            return
        }

        let value = .canvas.sampleValue(color)
        for y in frame.height
        {
            let row = target[cast(u64, y) * stride to][until cast(u64, frame.width) * size]
            for x in frame.width
            {
                writePixelValue(row[cast(u64, x) * size to][until size], .canvas.pixelFormat, value)
            }
        }
    }

    func savePreviousPixels(previous: *Array!{u8}, canvas: [..] const u8, stride, rowBytes, height: u64)
        where ends previous.buffer
        where previous.buffer apart from canvas
    {
        let bytes = rowBytes * height

        // Keep initialized storage when a later frame needs a smaller snapshot.
        if bytes <= previous.count
        {
            copySnapshotRows(previous.toSlice()[until bytes], canvas, rowBytes, stride, rowBytes, height)
            return
        }

        previous.clear()
        if rowBytes == stride
        {
            previous.add(canvas[until bytes])
            return
        }

        for y in height
        {
            let start = y * stride
            previous.add(canvas[start to][until rowBytes])
        }
    }

    #[Swag.Inline]
    func copySnapshotRows(target: [..] u8, source: [..] const u8, targetStride, sourceStride, rowBytes, height: u64)
    {
        if rowBytes == targetStride and rowBytes == sourceStride
        {
            let bytes = rowBytes * height
            Slice.copy(target[until bytes], source[until bytes])
            return
        }

        for y in height
        {
            let output = target[y * targetStride to][until rowBytes]
            let input  = source[y * sourceStride to][until rowBytes]
            Slice.copy(output, input)
        }
    }

    mtd composite(frame: ImageFrameInfo, image: Image, transparentBackground = false) fail
    {
        try .validateDecodedFrame(frame, image)
        let linear  = image.colorEncoding == .Linear
        let encodes = linear and not .canvas.pixelFormat.isFloat()
        if linear and not encodes
        {
            .canvas.setColorEncoding(.Linear)
        }

        let bottom       = .canvas.height - frame.y - frame.height
        let stride       = cast(u64, .canvas.rowStride)
        let size         = cast(u64, .canvas.bytesPerPixel)
        let width        = cast(u64, frame.width)
        let start        = .canvas.pixels.toSlice()[cast(u64, bottom) * stride + cast(u64, frame.x) * size to]
        let pixels       = image.pixels.toSlice()
        let packedCanvas = .canvas.pixelFormat == .RGBA8 and image.alphaMode == .Straight
        for y in frame.height
        {
            let source = pixels[cast(u64, y) * cast(u64, image.rowStride) to][until image.rowStride]
            let target = start[cast(u64, y) * stride to][until width * size]
            if packedCanvas and image.pixelFormat == .RGBA8
            {
                if frame.blend == .Replace
                {
                    Slice.copy(target, source)
                }
                else if transparentBackground
                {
                    copyOverTransparentRgba8(source, target, width)
                }
                else
                {
                    blendRgba8Row(source, target, width)
                }

                continue
            }

            if packedCanvas and image.pixelFormat == .RGB8
            {
                expandRgb8Alpha(source, target, width, false)
                continue
            }

            for x in width
            {
                let input  = source[x * image.bytesPerPixel to][until image.bytesPerPixel]
                let output = target[x * size to][until size]
                var value  = readLogicalPixelValue(input, image.pixelFormat, image.alphaMode)
                if encodes
                {
                    value = encodeLight(value, .canvas.pixelFormat)
                }

                if frame.blend == .Over and value.a < 1
                {
                    value = blendOver(value, readPixelValue(output, .canvas.pixelFormat))
                }

                writePixelValue(output, .canvas.pixelFormat, value)
            }
        }
    }

    mtd validateDecodedFrame(frame: ImageFrameInfo, image: Image) fail
    {
        if image.width != frame.width or
           image.height != frame.height or
           image.pixelFormat != frame.pixelFormat or
           (.options.decodePixels and not image.isValid())
        {
            fail InvalidFormatError{"decoded frame does not match its image index"}
        }
    }

    mtd const animationCanvasFormat()->PixelFormat
    {
        for frame in .info.frames where frame.kind == .Animation and frame.pixelFormat.bitDepth() > 8
        {
            return .RGBA16
        }

        return .RGBA8
    }
}
