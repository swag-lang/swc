#global #[Swag.StrictSafety]
//! Format: HEIF image overlay derived item.
//! Role: Parses the overlay canvas and composites its referenced images in order.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const MaxOverlayDepth  = 8_u32
private const MaxOverlayLayers = 256_u32

struct OverlayTraversal
{
    items: [MaxOverlayDepth] u32
    depth: u32
    remainingLayers: u32 = MaxOverlayLayers
}

private struct OverlayOffset
{
    x, y: s32
}

struct Overlay
{
    background:  Color
    transparent: bool
    offsets:     Array!{OverlayOffset}
}

impl Container
{
    mtd const readOverlay(item: *const Item, width, height: s32)->Overlay fail
    {
        if not item.sources.count
        {
            fail InvalidFormatError{"HEIF overlay has no source images"}
        }

        if item.sources.count > MaxOverlayLayers
        {
            fail UnsupportedFormatError{"HEIF overlay exceeds the source image limit"}
        }

        var storage: Array!{u8}
        let bytes   = try .itemBytes(item, ref storage)
        var reader  = ByteStream.openRead(bytes)
        let version = try reader.readBigEndian!{u8}()
        let flags   = try reader.readBigEndian!{u8}()
        if version or (flags & 0xFE) != 0
        {
            fail UnsupportedFormatError{"HEIF uses an unsupported overlay version or flags"}
        }

        let wide       = (flags & 1) != 0
        let fieldBytes = wide ? 4_u64 : 2_u64
        if bytes.count != 10 + fieldBytes * 2 * (1 + item.sources.count)
        {
            fail InvalidFormatError{"HEIF overlay data does not match its source images"}
        }

        let red          = try reader.readBigEndian!{u16}()
        let green        = try reader.readBigEndian!{u16}()
        let blue         = try reader.readBigEndian!{u16}()
        let alpha        = try reader.readBigEndian!{u16}()
        let canvasWidth  = wide ? try reader.readBigEndian!{u32}() : cast(u32, try reader.readBigEndian!{u16}())
        let canvasHeight = wide ? try reader.readBigEndian!{u32}() : cast(u32, try reader.readBigEndian!{u16}())
        if width <= 0 or
           height <= 0 or
           canvasWidth != cast(u32, width) or
           canvasHeight != cast(u32, height)
        {
            fail InvalidFormatError{"HEIF overlay canvas does not match its spatial extents"}
        }

        var result: Overlay
        result.background.r = cast(u8, red >> 8)
        result.background.g = cast(u8, green >> 8)
        result.background.b = cast(u8, blue >> 8)
        result.background.a = cast(u8, alpha >> 8)
        result.transparent  = alpha != U16.Max
        result.offsets.reserve(item.sources.count)
        for _ in item.sources.count
        {
            let x = wide ? try reader.readBigEndian!{s32}() : cast(s32, try reader.readBigEndian!{s16}())
            let y = wide ? try reader.readBigEndian!{s32}() : cast(s32, try reader.readBigEndian!{s16}())
            result.offsets.add(OverlayOffset{x, y})
        }

        return #move result
    }

    mtd const decodeOverlay(overlay: *const Overlay, id: u32, item: *const Item, width, height: s32, options: DecodeOptions, traversal: maybe *OverlayTraversal)->Image fail
        where waits
    {
        var top: OverlayTraversal
        let path = traversal orelse ref top
        for index in path.depth where path.items[index] == id
        {
            fail InvalidFormatError{"HEIF overlay image references form a cycle"}
        }

        if path.depth >= MaxOverlayDepth or item.sources.count > path.remainingLayers
        {
            fail UnsupportedFormatError{"HEIF overlay exceeds the composition limit"}
        }

        path.remainingLayers   -= cast(u32, item.sources.count)
        path.items[path.depth] = id
        path.depth += 1
        defer path.depth -= 1

        var result = Image.create(width, height, overlay.transparent ? PixelFormat.RGBA8 : PixelFormat.RGB8)
        result.fill(overlay.background)
        var layerOptions = options
        layerOptions.decodeMetadata = false
        var index = 0_u64
        while index < item.sources.count
        {
            let sourceId = item.sources[index]
            var source   = try .decodeItem(sourceId, layerOptions, path)
            if source.pixelFormat.isFloat()
            {
                fail UnsupportedFormatError{"HEIF overlay layer uses an HDR transfer function"}
            }

            if source.pixelFormat != .RGB8 and source.pixelFormat != .RGBA8
            {
                source.convertTo(source.pixelFormat.hasAlpha() ? PixelFormat.RGBA8 : PixelFormat.RGB8)
            }

            // Consecutive placements can reuse their decoded source without changing layer order.
            for
            {
                compositeOverlay(ref result, ref source, overlay.offsets[index])
                index += 1
                if index == item.sources.count or item.sources[index] != sourceId
                {
                    break
                }

                try checkDecodeCancellation()
            }
        }

        return #move result
    }
}

private func compositeOverlay(canvas: *Image, layer: *const Image, offset: OverlayOffset)
{
    let x      = cast(s64, offset.x)
    let y      = cast(s64, offset.y)
    let left   = Math.max(0_s64, x)
    let top    = Math.max(0_s64, y)
    let right  = Math.min(cast(s64, canvas.width), x + layer.width)
    let bottom = Math.min(cast(s64, canvas.height), y + layer.height)
    if right <= left or bottom <= top
    {
        return
    }

    let targetHasAlpha = canvas.pixelFormat == .RGBA8
    let layerHasAlpha  = layer.pixelFormat == .RGBA8
    let premultiplied  = layer.alphaMode == .Premultiplied
    let width          = cast(u64, right - left)
    let pixels         = canvas.pixels.toSlice()
    let source         = layer.pixels.toSlice()
    for row in top until bottom
    {
        let start = cast(u64, canvas.height - row - 1) * cast(u64, canvas.rowStride) +
                    cast(u64, left) * canvas.bytesPerPixel
        let input = cast(u64, layer.height - (row - y) - 1) * cast(u64, layer.rowStride) +
                    cast(u64, left - x) * layer.bytesPerPixel
        let target  = pixels[start until start + width * canvas.bytesPerPixel]
        let samples = source[input until input + width * layer.bytesPerPixel]
        if not layerHasAlpha and not targetHasAlpha
        {
            Slice.copy(target, samples)
            continue
        }

        for column in width
        {
            let pixel  = samples[column * layer.bytesPerPixel to]
            let output = target[column * canvas.bytesPerPixel to]
            let alpha  = layerHasAlpha ? cast(u32, pixel[3]) : 255_u32
            if alpha == 255
            {
                output[0] = pixel[0]
                output[1] = pixel[1]
                output[2] = pixel[2]
                if targetHasAlpha
                {
                    output[3] = 255
                }
            }
            else if alpha
            {
                let behind       = targetHasAlpha ? cast(u32, output[3]) : 255_u32
                let sourceWeight = (premultiplied ? 255_u32 : alpha) * 255
                let behindWeight = behind * (255 - alpha)
                let combined     = alpha * 255 + behindWeight

                // The canvas retains straight RGB. The numerator uses the stored
                // source channels directly when their alpha is already associated.
                for channel in 3_u32
                {
                    let light = cast(u32, pixel[channel]) * sourceWeight + cast(u32, output[channel]) * behindWeight
                    output[channel] = cast(u8, Math.min(255_u32, light / combined))
                }

                if targetHasAlpha
                {
                    output[3] = cast(u8, (combined + 127) / 255)
                }
            }
        }
    }
}
