using Core, Core.Math

// How an image file without levels (PNG, JPEG) is cooked once into a pack, so that later runs
// stream it by level as they stream KTX2 (std.prism.024).
//
// The main pack holds the levels smallest first. Level zero has its own optional pack when
// there are smaller levels. Both store raw upload ranges,
// as GPU texture blocks or RGBA8 texels, rows top first. A cooked normal part holds
// BC5 XY followed by the BC4 plane of Z. For an image used as color and data, each
// reduced part starts with the data blocks and ends with the color blocks. Its
// descriptor gives the format and the size of level zero ([[CookedTextureDescriptor]]).
//
// Opaque color stored as floating point (EXR, Radiance HDR) cooks to BC6H blocks, so that radiance
// above one survives the cook, when the renderer samples BC6H. The GPU and the processor write
// the same blocks, and [[EncodeChooser]] takes the faster one.
//
// The packs are results of the texture cookers in the cook cache of the renderer
// ([[Prism.Cook.Cache]], std.assets.001): its key hashes the content of the file, the format, the
// filtering and the build. A cook is plain data, captured by the decode that cooks; the cache
// belongs to the renderer, which outlives the decodes.
struct TextureCook
{
    enabled:     bool              // Whether the image is cooked into a pack.
    cacheable:   bool              // Whether a load may look for its pack; `enabled` follows what the current load found.
    key:         Cook.Key          // Key of the pack, once the lookup computed it.
    cpuKey:      Cook.Key          // CPU pack key when the lookup also tried the GPU encoder.
    format:      TextureFormat     // Fallback when no candidate fits.
    candidate:   TextureFormat     // BC1 or BC5 to try first, RGBA8 when there is no candidate.
    linearLight: bool              // Whether finer levels average color in linear light: images only read as color.
    hdrBlocks:   bool              // Whether the renderer samples BC6H, so that color stored as floats may cook to it.
    hdrDevice:   maybe *TextureCookDevice  // Encodes BC6H when that saves time; owned by the image streaming.
    splitColor:  bool              // Whether reduced levels carry distinct color and data mips.
    maskCutoffs: MaskCutoffs       // Empty for ordinary alpha filtering.
    maxPixels:       u64               // Additional import limit, zero for the decoder's defaults.
    maxDecodedBytes: u64               // Additional import limit, zero for the decoder's defaults.
    decoder:         maybe *const ImageDecoder     // Source decoder owned by the image streaming, which outlives the decodes.
}

// The descriptor of a cooked texture in its pack.
struct CookedTextureDescriptor
{
    format: u32     // Linear TextureFormat; the sRGB variant is chosen at upload.
    width:  u32     // Width of level zero.
    height: u32     // Height of level zero.
    levels: u32     // Levels, down to one texel.
}

// The levels of an image cooked in memory, largest first.
struct CookedLevels
{
    format:    TextureFormat
    gpuBc7: bool
    width:     u32
    height:    u32
    levels:    Array!{Array!{u8}}
    colorFirst: u32 = Swag.U32.Max   // First level with distinct color blocks appended.
}

private const Bc1MaxChannelError = 32_u8

impl TextureCook
{
    // Raw packs keep each upload range contiguous so a cache hit can read straight into its upload buffer.
    const LayoutVersion = 6_u32

    // Name of the resource of a cooked texture in its pack.
    const Resource = "texture"

    func create(enabled: bool, format: TextureFormat, linearLight: bool)->TextureCook
    {
        return {enabled: enabled, cacheable: enabled, format: format, linearLight: linearLight}
    }

    // The loader copies this plain-data recipe into the request before it returns.
    mtd const decodeParameters()->[..] const u8
        where result from me
        => Swag.makeSlice(cast([*] const u8, me), #sizeof(TextureCook))

    func fromDecode(context: *const Streaming.DecodeContext)->TextureCook
    {
        var result: #returntype
        Swag.assert(context.parameters.count == #sizeof(result))
        Memory.copy(ref result, context.parameters.buffer, #sizeof(result))
        return result
    }

    // Whether the recipe cooks color stored as floats to BC6H blocks.
    mtd const mayCookHdr()->bool
    {
        return .hdrBlocks and .linearLight and .candidate != .Bc5 and not .splitColor and .maskCutoffs.isEmpty()
    }

    // Returns the cooker of the texture packs.
    func cooker()->Cook.Cooker => {name: Cook.TextureMipsCookerName, version: LayoutVersion}

    func mip0Cooker()->Cook.Cooker => {name: Cook.TextureMip0CookerName, version: LayoutVersion}

    mtd const decodeOptions()->Pixel.DecodeOptions
    {
        var result: #returntype
        if .maxPixels
        {
            result.maxPixels = Math.min(result.maxPixels, .maxPixels)
        }

        if .maxDecodedBytes
        {
            result.maxDecodedBytes = Math.min(result.maxDecodedBytes, .maxDecodedBytes)
        }

        return result
    }

    // Checks the upload footprint before conversion or admission of a streamed level chain.
    mtd const checkOutput(width, height: s32) fail
    {
        let options = Pixel.DecodeOptions{maxPixels: .maxPixels, maxDecodedBytes: .maxDecodedBytes}
        try options.checkImage(width, height, .RGBA8)
    }

    mtd const decodeSource(input: [..] const u8)->Pixel.Image fail
    {
        if let decoder = .decoder
        {
            return try decoder.decode(input, .decodeOptions())
        }

        return try Pixel.Image.decode(input, .decodeOptions())
    }

    // Returns the size of the source image without decoding its pixels.
    mtd const sourceExtent(input: [..] const u8)->(s32, s32) fail
    {
        if let decoder = .decoder
        {
            if not decoder.width or not decoder.height or
               decoder.width > cast(u32, Swag.S32.Max) or decoder.height > cast(u32, Swag.S32.Max)
            {
                fail Errors.InvalidFormatError{"the texture has an invalid image extent"}
            }

            return (cast(s32, decoder.width), cast(s32, decoder.height))
        }

        return try textureSourceExtent(input)
    }

    // Complete two-channel normals before any mip averages their slopes. Blue zero
    // also tells the shader that a normal texel only stores XY.
    mtd const decodePixels(input: [..] const u8, previewSide = 0_s32)->Pixel.Image fail
    {
        var image = previewSide and .decoder ? try .decoder.preview(input, previewSide, .decodeOptions()) : try .decodeSource(input)
        try .checkOutput(image.width, image.height)
        if .candidate == .Bc5 and image.pixelFormat == .RGBA8
        {
            let pixels = image.pixels.toSlice()
            for i in pixels.count / 4 where pixels[i * 4 + 2] == 0
            {
                let x = cast(f32, pixels[i * 4]) * (2.0_f32 / 255) - 1
                let y = cast(f32, pixels[i * 4 + 1]) * (2.0_f32 / 255) - 1
                let z = Math.sqrt(Math.max(1 - x * x - y * y, 0))
                pixels[i * 4 + 2] = cast(u8, 128 + z * 127.5)
            }
        }

        return #move image
    }

    // Returns the recipe for the encoded image's range in `path`.
    mtd const recipe(path: string, size, offset: u64, gpuBc7 = false)->Cook.Recipe
    {
        var result = Cook.Recipe.create(cooker())
        result.addInput(path, offset, size)

        // A normal-only cook always writes BC5 and BC4 planes. Keep the existing
        // BC7-fallback key so devices that can sample the planes share the pack.
        let normalPlanes = .candidate == .Bc5 and not .splitColor and .maskCutoffs.isEmpty()
        let format = normalPlanes ? TextureFormat.Bc7 : .format
        result.addNumber("blocks", format == .Bc7 ? 1 : 0)
        result.addNumber("linearLight", .linearLight ? 1 : 0)
        if .splitColor
        {
            result.addNumber("splitColorMips", 1)
        }

        if let decoder = .decoder
        {
            decoder.addTo(ref result)
        }

        if .maxPixels
        {
            result.addNumber("maxPixels", .maxPixels)
        }

        if .maxDecodedBytes
        {
            result.addNumber("maxDecodedBytes", .maxDecodedBytes)
        }

        if not .maskCutoffs.isEmpty()
        {
            .maskCutoffs.addToRecipe(ref result)
        }

        if .mayCookHdr()
        {
            result.addNumber("hdrBlocks", 1)
        }

        if format == .Bc4
        {
            result.addNumber("bc4", 1)
        }

        switch .candidate
        {
        case .Bc1: result.addNumber("bc1Opaque", 1)
        case .Bc5: result.addNumber("bc5NormalPlanes", 2)
        default:   break
        }

        if gpuBc7
        {
            result.addNumber("gpuBc7Opaque", Pixel.GpuTextureEncoder.identity())
        }

        let build = buildIdentity()
        result.addParameter("build", build.toSlice())
        return result
    }

    // Returns whether `descriptor` describes a cooked texture this cook could have written.
    mtd const accepts(descriptor: [..] const u8)->bool
    {
        if descriptor.count != #sizeof(CookedTextureDescriptor)
        {
            return false
        }

        var head: CookedTextureDescriptor
        Memory.copy(ref head, descriptor.buffer, #sizeof(CookedTextureDescriptor))
        let format = head.format == cast(u32, .format) or
                     (.candidate != .Rgba8 and head.format == cast(u32, .candidate)) or
                     (not .maskCutoffs.isEmpty() and .format == .Bc7 and head.format == cast(u32, TextureFormat.Rgba8))
        let hdr = .mayCookHdr() and (head.format == cast(u32, TextureFormat.Bc6hUfloat) or head.format == cast(u32, TextureFormat.Bc6hSfloat))
        return (format or hdr) and
               head.width and
               head.height and
               head.levels == levelCountOf(head.width, head.height)
    }

    // Returns the levels of a full chain for level zero of `width` by `height`.
    func levelCountOf(width, height: u32)->u32
    {
        var size   = Math.max(width, height)
        var result = 1_u32
        while size > 1
        {
            size   >>= 1
            result += 1
        }

        return result
    }

    // Cooks the levels of `image`: halved down to one texel, then encoded.
    //
    // `blocks` holds level zero as the file of `image` stores it, for a file of GPU blocks: a cook
    // to their format keeps them, which adds no error, and filters the smaller levels from the
    // decoded texels. A cook whose `context` is cancelled stops before its next level and returns
    // none.
    mtd const cook(image: Pixel.Image, encoder: maybe *TextureCookDevice = null, context: maybe *const Streaming.DecodeContext = null, blocks: maybe *const Pixel.CompressedTextureSource = null, baseFormat: maybe *const TextureFormat = null, reducedMask: maybe *const MaskCoverage = null, reducedColor: maybe *const Pixel.Image = null)->CookedLevels fail
    {
        if context and context.isCancelled()
        {
            return {}
        }

        var converted: Pixel.Image
        var level:     *const Pixel.Image = ref image
        if let format = baseFormat where deref format == .Bc6hUfloat or deref format == .Bc6hSfloat
        {
            if image.pixelFormat != .RGBAF16
            {
                converted = image.convertedSamplesTo(.RGBAF16)
                level     = ref converted
            }

            return try .cookHdrLevels(level, deref format, context, baseOnly: true)
        }

        if not baseFormat and .mayCookHdr() and holdsFloats(image.pixelFormat)
        {
            if image.pixelFormat != .RGBAF16
            {
                converted = image.convertedSamplesTo(.RGBAF16)
                level     = ref converted
            }

            if opaqueHalves(level)
            {
                return try .cookHdrLevels(level, hdrBlockFormatOf(level), context)
            }
        }

        if level.pixelFormat != .RGBA8
        {
            converted = level.convertedSamplesTo(.RGBA8)
            level     = ref converted
        }

        // The validated tail already records the format selected for the whole chain.
        if let format = baseFormat
        {
            // Reproduce the original base representation from the validated tail.
            return try .cookLevels(level, deref format, encoder, context, blocks, baseOnly: true)
        }

        if .splitColor
        {
            var data = try .cookLevels(level, .format, encoder, context, blocks)
            let first = reducedColor ? 0_u32 : 1_u32
            if data.levels.count <= first
            {
                return #move data
            }

            var filtered: Pixel.Image
            if not reducedColor
            {
                filtered = halve(level, ref g_SrgbTransfer)
            }

            var recipe = deref me
            recipe.linearLight = true
            let color = try recipe.cookLevels(reducedColor orelse ref filtered, .format, null, context, null)
            if color.levels.isEmpty()
            {
                return {}
            }

            for bytes, index in color.levels
            {
                data.levels[first + index].add(bytes.toSlice())
            }

            data.colorFirst = first
            return #move data
        }

        if not .maskCutoffs.isEmpty()
        {
            var authoredMask: MaskCoverage
            if not reducedMask
            {
                authoredMask = MaskCoverage.from(level, .maskCutoffs)
            }

            let mask = reducedMask orelse ref authoredMask
            let reduced = reducedMask != null
            if .format == .Bc7
            {
                var compressed = try .cookLevels(level, .Bc7, null, context, blocks, mask: mask, reduced: reduced)
                if compressed.levels.count or (context and context.isCancelled())
                {
                    return #move compressed
                }
            }

            return try .cookLevels(level, .Rgba8, null, context, null, mask: mask, reduced: reduced)
        }

        if .candidate == .Bc1 and
           opaqueRgba(level) and
           (storedLevel(blocks, .Bc1) or (try previewBc1(level)))
        {
            var bc1 = try .cookLevels(level, .Bc1, null, context, blocks)
            if bc1.levels.count
            {
                return #move bc1
            }
        }

        let format = .candidate == .Bc5 ? TextureFormat.Bc5 : .format
        return try .cookLevels(level, format, encoder, context, blocks)
    }

    // Cooks the BC6H chain of an RGBAF16 image. The device and the processor write the same blocks,
    // so the pack does not depend on which one encoded it.
    private mtd const cookHdrLevels(source: *const Pixel.Image, format: TextureFormat, context: maybe *const Streaming.DecodeContext, baseOnly = false)->CookedLevels fail
    {
        var result: #returntype
        result.format = format
        result.width  = cast(u32, source.width)
        result.height = cast(u32, source.height)
        let count = baseOnly ? 1 : levelCountOf(result.width, result.height)
        result.levels.reserve(count)

        var filtered: Pixel.Image
        var level = source
        for index in count
        {
            if context and context.isCancelled()
            {
                return {}
            }

            var bytes: Array!{u8}
            var measured = false
            if let device = .hdrDevice where index == 0
            {
                bytes = device.tryEncode(deref level, format)
                measured = bytes.isEmpty()
            }

            if bytes.isEmpty()
            {
                var watch: Time.Stopwatch
                watch.start()
                let blocks = format == .Bc6hSfloat ? Pixel.CompressedTextureFormat.BC6HSigned : .BC6HUnsigned
                let encoded = try Pixel.CompressedTextureSource.encode(deref level, blocks)
                watch.stop()
                if measured
                {
                    (unwrap .hdrDevice).reportCpu(deref level, format, watch.elapsedMicroseconds())
                }

                bytes.add(encoded.data())
            }

            result.levels.add(#move bytes)
            if index + 1 < count
            {
                filtered = halveHdr(level)
                level    = ref filtered
            }
        }

        return result
    }

    // Cooks one format for the entire chain. A BC1 attempt that exceeds the error limit
    // returns no levels, so even the coarsest level uses the fallback. A cancelled cook returns none
    // either.
    private mtd const cookLevels(source: *const Pixel.Image, format: TextureFormat, encoder: maybe *TextureCookDevice, context: maybe *const Streaming.DecodeContext, blocks: maybe *const Pixel.CompressedTextureSource, baseOnly = false, mask: maybe *const MaskCoverage = null, reduced = false)->CookedLevels fail
    {
        var result: #returntype
        result.format = format
        result.width  = cast(u32, source.width)
        result.height = cast(u32, source.height)
        let count = baseOnly ? 1 : levelCountOf(result.width, result.height)
        result.levels.reserve(count)

        let curve = .linearLight ? ref g_SrgbTransfer : null
        if not format.isCompressed()
        {
            // The pack stores rows top first. Flip once, then filter in that order
            // and transfer each finished buffer directly to the pack.
            var top = source.flipped()
            for index in count - 1
            {
                if context and context.isCancelled()
                {
                    return {}
                }

                var next = halve(ref top, curve, topDown: true)
                if mask and (index != 0 or reduced)
                {
                    mask.preserve(ref top, topDown: true)
                }

                result.levels.add(#move top.pixels)
                top = #move next
            }

            if mask and (count > 1 or reduced)
            {
                mask.preserve(ref top, topDown: true)
            }

            result.levels.add(#move top.pixels)
            return result
        }

        var filtered: Pixel.Image
        var level = source
        for index in count
        {
            if context and context.isCancelled()
            {
                return {}
            }

            var next: Pixel.Image
            let adjust = mask != null and (index != 0 or reduced)
            if adjust
            {
                // The next mip always filters the original alpha of this level.
                if index + 1 < count
                {
                    next = halve(level, curve)
                }

                if index == 0
                {
                    filtered = deref level
                    level = ref filtered
                }

                (unwrap mask).preserve(ref filtered)
            }

            var bytes: Array!{u8}
            let stored = index == 0 and storedLevel(blocks, format)
            if stored and format != .Bc5
            {
                bytes.add(blocks!.data())
            }

            // The fast encoder shares endpoint parity across RGBA and can cross a mask cutoff.
            var measured = false
            if encoder and format == .Bc7 and index == 0 and bytes.isEmpty() and opaqueRgba(level)
            {
                bytes = encoder.tryEncode(deref level, .Bc7, required: baseOnly)
                result.gpuBc7 = not bytes.isEmpty()
                measured = bytes.isEmpty()
            }

            if not bytes.isEmpty()
            {
                // Stored by the file, or encoded on the GPU.
            }
            else if format == .Bc5
            {
                if stored
                {
                    // Keep the source XY blocks and encode only the missing plane.
                    let source = level.pixels.toSlice()
                    let xy     = blocks!.data()
                    var blue   = Pixel.Image.create(level.width, level.height, .RGBA8)
                    let red    = blue.pixels.toSlice()
                    for i in source.count / 4
                    {
                        red[i * 4] = source[i * 4 + 2]
                    }

                    let z = try Pixel.CompressedTextureSource.encode(blue, .BC4)
                    bytes.reserve(xy.count + z.data().count)
                    bytes.add(xy)
                    bytes.add(z.data())
                }
                else
                {
                    bytes = try Pixel.CompressedTextureSource.encodeNormalPlanes(deref level)
                }
            }
            else if format == .Bc1
            {
                let encoded = try Pixel.CompressedTextureSource.encodeBc1(deref level)
                let pixels  = cast(u64, level.width) * cast(u64, level.height)

                // Ordinary mips must reach 38 dB. The smallest ones allow more RGB565 rounding.
                if encoded.maxChannelError > Bc1MaxChannelError or encoded.squaredError > pixels * 3 * (pixels < 16 ? 12 : 10)
                {
                    return {}
                }

                bytes.add(encoded.texture.data())
            }
            else
            {
                var watch: Time.Stopwatch
                watch.start()
                let encoded = try encodeCookedBlocks(level, format)
                watch.stop()
                if measured
                {
                    (unwrap encoder).reportCpu(deref level, .Bc7, watch.elapsedMicroseconds())
                }

                if mask
                {
                    let decoded = try encoded.decode()
                    if not mask.matches(level, ref decoded)
                    {
                        return {}
                    }
                }

                bytes.add(encoded.data())
            }

            result.levels.add(#move bytes)

            if index + 1 < count
            {
                if adjust
                {
                    filtered = #move next
                }
                else
                {
                    filtered = halve(level, curve)
                }

                level = ref filtered
            }
        }

        return result
    }

    // Publishes `cooked` as the pack of the cook in `cache`; failures are ignored, as the next run
    // cooks the image again.
    mtd const write(cooked: CookedLevels, cache: *Cook.Cache)
    {
        let key   = .keyOf(cooked)
        let bytes = pack(cooked, key)
        cache.publish(cooker(), key, bytes.toSlice())
        if cooked.levels.count > 1
        {
            var writer = packWriter(cooked, key, mip0: true)
            let detail = writer.finish()
            cache.publish(mip0Cooker(), key, detail.toSlice())
        }
    }

    mtd const keyOf(cooked: CookedLevels)->Cook.Key => not cooked.gpuBc7 and not .cpuKey.isEmpty() ? .cpuKey : .key

    func pack(cooked: CookedLevels, key: Cook.Key)->Array!{u8}
    {
        var writer = packWriter(cooked, key)
        return writer.finish()
    }

    func packWriter(cooked: CookedLevels, key: Cook.Key, mip0 = false)->Streaming.Pack.Writer
    {
        var parts: Array!{#type [..] const u8}
        let levelCount = levelCountOf(cooked.width, cooked.height)
        let first = levelCount > 1 ? 1_u32 : 0_u32
        if mip0
        {
            parts.add(cooked.levels[0].toSlice())
        }
        else
        {
            for index in reversed(levelCount - first)
            {
                parts.add(cooked.levels[first + index].toSlice())
            }
        }

        let group = mip0 ? 1 : levelCount - Math.max(first, ImageStreaming.tailLevel(cooked.width, cooked.height, levelCount))
        let producer = mip0 ? mip0Cooker().producer() : cooker().producer()

        let descriptor = CookedTextureDescriptor{cast(u32, cooked.format), cooked.width, cooked.height, levelCount}
        var writer     = Streaming.Pack.Writer.create(producer, key.value64())
        writer.addRawBorrowed(cast(u32, CookedSection.Texture), Resource, parts.toSlice(), Swag.makeSlice(cast([*] const u8, ref descriptor), #sizeof(CookedTextureDescriptor)), prefixParts: group)
        return #move writer
    }
}

// Returns whether `blocks` holds a level in `format`, its top row of blocks first.
private func storedLevel(blocks: maybe *const Pixel.CompressedTextureSource, format: TextureFormat)->bool
    => blocks != null and blockFormatOf(blocks.format) == format and blocks.isTopDown()

// Returns the blocks of level zero of an image file that stores GPU blocks.
func readStoredBlocks(file: [..] const u8)->Pixel.CompressedTextureSource fail
{
    let reader = try Pixel.ImageReader.decode("", file, {decodePixels: false, decodeMetadata: false})
    var result = try reader.readCompressedTexture(0)
    discard result.turnTopDown()
    return #move result
}

private const CookRgbMask = cast(Simd.U8x16, [255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0])

// BC1 is only tried on images with fully opaque source pixels.
private func opaqueRgba(image: *const Pixel.Image)->bool
{
    let bytes   = image.pixels.toSlice()
    let count   = cast(u64, image.width) * cast(u64, image.height)
    let aligned = count - count % 16

    // Reduce the alpha lanes once per KiB. Keep four independent
    // accumulators so the loads do not form one dependency chain.
    const Groups = 16_u64
    for batch in (aligned / 16 + Groups - 1) / Groups
    {
        var a     = Simd.splat(255_u8)
        var b     = a
        var c     = a
        var d     = a
        let begin = batch * Groups
        for group in begin until Math.min(begin + Groups, aligned / 16)
        {
            let start = bytes.buffer + group * 64
            a &= Simd.load(start)
            b &= Simd.load(start + 16)
            c &= Simd.load(start + 32)
            d &= Simd.load(start + 48)
        }

        if Simd.bitwiseAnd((a & b & c & d) | CookRgbMask) != 255
        {
            return false
        }
    }

    for pixel in aligned until count where bytes[pixel * 4 + 3] != 255
    {
        return false
    }

    return true
}

private func encodeCookedBlocks(level: *const Pixel.Image, format: TextureFormat)->Pixel.CompressedTextureSource fail
{
    switch format
    {
    case .Bc4: return try Pixel.CompressedTextureSource.encode(deref level, .BC4)
    default:   return try Pixel.CompressedTextureSource.encode(deref level, .BC7)
    }
}

// Samples complete, aligned blocks across a large image. A sample that violates the
// per-channel limit also fails the full cook, since the encoder fits each block independently.
private func previewBc1(source: *const Pixel.Image)->bool fail
{
    const Samples = 8_u64
    const Side    = Samples * 4
    let width  = cast(u64, source.width)
    let height = cast(u64, source.height)
    if width < Side * 2 or height < Side * 2
    {
        return true
    }

    var sample       = Pixel.Image.create(cast(s32, Side), cast(s32, Side), .RGBA8)
    let sourcePixels = source.pixels.toSlice().buffer
    let samplePixels = sample.pixels.storage()
    let lastX        = width / 4 - 1
    let lastY        = height / 4 - 1
    for blockY in Samples
    {
        let first = blockY * lastY / (Samples - 1) * 4
        for row in 4_u64
        {
            let fromRow = sourcePixels + (height - 1 - first - row) * cast(u64, source.rowStride)
            let toRow   = samplePixels + (Side - 1 - blockY * 4 - row) * Side * 4
            for blockX in Samples
            {
                let x = blockX * lastX / (Samples - 1) * 4
                Memory.copy(toRow + blockX * 16, fromRow + x * 4, 16)
            }
        }
    }

    let encoded = try Pixel.CompressedTextureSource.encodeBc1(sample)
    return encoded.maxChannelError <= Bc1MaxChannelError
}

// The sRGB transfer function as tables: decoding a code, encoding a linear value in 4096 steps.
struct SrgbCurve
{
    toLinear: [256] f32
    toCode:   [4097] u8
}

impl SrgbCurve
{
    func create()->SrgbCurve
    {
        var result: #returntype
        for code in 256
        {
            result.toLinear[code] = Shading.decodeSrgb(cast(f32, code) / 255)
        }

        for step in 4097
        {
            let encoded = Shading.encodeSrgb(cast(f32, step) / 4096)
            result.toCode[step] = cast(u8, Math.clamp(Math.round(encoded * 255), 0, 255))
        }

        return result
    }
}

private var g_SrgbTransfer = #run SrgbCurve.create()

// The page cooker uses the same mip filter as the resident texture cooker.
internal func halveTextureLevel(image: *const Pixel.Image, linearLight: bool)->Pixel.Image
{
    return halve(image, linearLight ? ref g_SrgbTransfer : null)
}

// Returns half the size of an RGBA8 image, at least one texel. Each box covers its full
// normalized area, including fractional edge texels on odd levels.
// Both buffers use the same row order, top first for raw packs and bottom first for encoders.
func halve(image: *const Pixel.Image, curve: maybe *const SrgbCurve, topDown = false)->Pixel.Image
{
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let targetW = Math.max(width >> 1, 1)
    let targetH = Math.max(height >> 1, 1)
    var result  = Pixel.Image.create(cast(s32, targetW), cast(s32, targetH), .RGBA8)
    let target  = cast([*] u32, result.pixels.storage())

    // Keep the mip tail on the caller. Larger levels split into independent strips.
    let rows = Math.max(16384_u64 / targetW, 1)
    if targetH <= rows
    {
        filterRows(image, curve, topDown, target, targetW, targetH, 0, targetH)
    }
    else
    {
        parallel for |image, curve, topDown, target, targetW, targetH, rows| strip in (targetH + rows - 1) / rows
        {
            filterRows(image, curve, topDown, target, targetW, targetH, strip * rows, Math.min((strip + 1) * rows, targetH))
        }
    }

    return result
}

#[Swag.Inline]
private func filteredChannel(curve: *const SrgbCurve, a, b, c, d, shift: u32)->u32
{
    let sum = curve.toLinear[(a >> shift) & 255] + curve.toLinear[(b >> shift) & 255] +
              curve.toLinear[(c >> shift) & 255] + curve.toLinear[(d >> shift) & 255]

    // The table index is nonnegative and at most 4096. Adding half
    // before truncation rounds halfway cases away from zero.
    return cast(u32, curve.toCode[cast(u32, sum * 1024 + 0.5)]) << shift
}

// Measure overlaps in integer units of the destination extent. Each box has
// width * height units of area and intersects at most three rows and columns.
private func filterOddRows(image: *const Pixel.Image, curve: maybe *const SrgbCurve, target: [*] u32, targetW, targetH, begin, end: u64)
{
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let area   = width * height
    let source = image.pixels.toSlice().buffer
    for y in begin until end
    {
        let top    = y * height
        let bottom = top + height
        for x in targetW
        {
            let left  = x * width
            let right = left + width
            var codes: [4] u64
            var light: [3] f64
            for row in top / targetH until (bottom + targetH - 1) / targetH
            {
                let pixels = source + row * cast(u64, image.rowStride)
                let dy     = Math.min(bottom, (row + 1) * targetH) - Math.max(top, row * targetH)
                for col in left / targetW until (right + targetW - 1) / targetW
                {
                    let dx     = Math.min(right, (col + 1) * targetW) - Math.max(left, col * targetW)
                    let weight = dx * dy
                    for channel in 3_u32
                    {
                        let code = pixels[col * 4 + channel]
                        if curve
                        {
                            light[channel] += cast(f64, curve.toLinear[code]) * cast(f64, weight)
                        }
                        else
                        {
                            codes[channel] += cast(u64, code) * weight
                        }
                    }

                    codes[3] += cast(u64, pixels[col * 4 + 3]) * weight
                }
            }

            var pixel = cast(u32, (codes[3] + area / 2) / area) << 24
            for channel in 3
            {
                let code = curve ? cast(u32, curve.toCode[cast(u64, light[channel] * 4096 / cast(f64, area) + 0.5)]) :
                           cast(u32, (codes[channel] + area / 2) / area)
                pixel |= code << cast(u32, channel * 8)
            }

            target[y * targetW + x] = pixel
        }
    }
}

private func filterRows(image: *const Pixel.Image, curve: maybe *const SrgbCurve, topDown: bool, target: [*] u32, targetW, targetH, begin, end: u64)
{
    if (image.width > 1 and image.width & 1) or (image.height > 1 and image.height & 1)
    {
        filterOddRows(image, curve, target, targetW, targetH, begin, end)
        return
    }

    const EvenBytes = 0x00FF_00FF_u32
    const Rounding  = 0x0002_0002_u32
    let height  = cast(u64, image.height)
    let stride  = cast(u64, image.rowStride)
    let source  = image.pixels.toSlice().buffer
    let nextRow = height > 1 ? stride : 0
    let nextCol = image.width > 1 ? 1_u64 : 0
    for top in begin until end
    {
        let row0   = source + (topDown ? top * 2 : height - 1 - top * 2) * stride
        let first  = cast([*] const u32, row0)
        let second = cast([*] const u32, topDown ? row0 + nextRow : row0 - nextRow)
        let out    = target + (topDown ? top : targetH - 1 - top) * targetW
        for x in targetW
        {
            let a = first[x * 2]
            let b = first[x * 2 + nextCol]
            let c = second[x * 2]
            let d = second[x * 2 + nextCol]
            if curve
            {
                // RGB averages in linear light. Alpha is already linear.
                var pixel = ((a >> 24) + (b >> 24) + (c >> 24) + (d >> 24) + 2) >> 2
                pixel  <<= 24
                pixel  |= filteredChannel(curve, a, b, c, d, 0)
                pixel  |= filteredChannel(curve, a, b, c, d, 8)
                pixel  |= filteredChannel(curve, a, b, c, d, 16)
                out[x] = pixel
            }
            else
            {
                // Widen two byte pairs into separate accumulators, so additions never carry
                // into a neighbouring channel.
                let even = (a & EvenBytes) + (b & EvenBytes) + (c & EvenBytes) + (d & EvenBytes)
                let odd  = ((a >> 8) & EvenBytes) + ((b >> 8) & EvenBytes) + ((c >> 8) & EvenBytes) + ((d >> 8) & EvenBytes)
                out[x] = (((even + Rounding) >> 2) & EvenBytes) | ((((odd + Rounding) >> 2) & EvenBytes) << 8)
            }
        }
    }
}

// Tells why the cook of a texture failed.
internal func reportTextureCookError(context: *Streaming.DecodeContext, activity: maybe *ViewActivityLog, error: any, generation: u64)
{
    if context.isCancelled()
    {
        return
    }

    var name: String = "Texture"
    if let entry = context.entry
    {
        name = String.from(Path.fileName(entry.read.resource) orelse "Texture")
    }

    noteViewCookFailure(activity, name, Errors.message(error), generation)
}

// A failed header belongs to the queue. It must not decrement another
// texture's running count.
internal func reportTextureCookFailure(context: *Streaming.DecodeContext, activity: maybe *ViewActivityLog, generation: u64)
{
    if context.cookMemory.hasValue()
    {
        reportViewCook(activity, .Textures, context.isCancelled() ? .Cancelled : .Failed, generation: generation)
        return
    }

    reportViewCook(activity, .Textures, .Dropped, generation: generation)
    if not context.isCancelled()
    {
        reportViewCook(activity, .Textures, .Unavailable, generation: generation)
    }
}

// Publish the full chain when possible. A temporary tail never enters the full pack.
//
// `early` asks for that tail first even when the memory is there, as others wait behind this cook.
func decodeCooked(context: *Streaming.DecodeContext, cook: TextureCook, cache: *Cook.Cache, encoder: maybe *TextureCookDevice,
                  verifiedDigest: maybe *const Hash.Md5.Digest = null, activity: maybe *ViewActivityLog = null,
                  generation = Swag.U64.Max, early = false)->struct {format: TextureFormat, partial: bool} fail
    where ends cache
{
    // Compile-time work has no workers and would execute this cook on its caller.
    if Swag.jit()
    {
        fail Errors.UnsupportedFormatError{"asynchronous texture cooking is unavailable during compile-time execution"}
    }

    var admission: TextureAdmission
    if cook.enabled and not try reserveTextureCook(context, cache, ref cook, ref admission, early)
    {
        if admission.retryBytes
        {
            // The decoder itself did not fit. Tell the planner when another
            // read can succeed without claiming that any pixels arrived.
            let wait = StreamedLevels{retryBytes: admission.retryBytes}
            context.output.resize(#sizeof(wait))
            Memory.copy(unwrap context.output.buffer, ref wait, #sizeof(wait))
        }

        reportViewCook(activity, .Textures, .Dropped, generation: generation)
        return {cook.format, false}
    }

    // Reading the header or returning a retry receipt is not a running cook.
    reportViewActivity(activity, .Textures, generation: generation)
    reportViewCook(activity, .Textures, .Started, generation: generation)
    var image = try cook.decodePixels(context.input, admission.previewSide)
    let limit = cook.enabled and not cook.key.isEmpty() ? cache.localPackLimit() : 0
    let adjustsMask = not cook.maskCutoffs.isEmpty()

    // Float color stays in halves down to its blocks.
    var hdr = false
    if cook.mayCookHdr() and holdsFloats(image.pixelFormat)
    {
        var halves = image.convertedSamplesTo(.RGBAF16)
        if opaqueHalves(ref halves)
        {
            image = #move halves
            hdr   = true
        }
    }

    var partial = false
    var reducedMask: MaskCoverage
    var reducedColor: Pixel.Image
    if limit or admission.reduce
    {
        let smallest = hdr ? TextureFormat.Bc6hUfloat :
                       adjustsMask ? TextureFormat.Rgba8 :
                       cook.candidate == .Bc1 ? TextureFormat.Bc1 :
                       cook.candidate == .Bc5 ? TextureFormat.Bc5 : cook.format
        let curve = cook.linearLight ? ref g_SrgbTransfer : null

        // Level zero may be omitted on disk. Fall back to a temporary chain only when
        // even the first required mip and the pack index cannot fit.
        while image.width > 1 or image.height > 1
        {
            let shift = partial ? 0_u32 : 1_u32
            let width = Math.max(cast(u32, image.width) >> shift, 1)
            let height = Math.max(cast(u32, image.height) >> shift, 1)
            let required = streamedLevelBytes(smallest, width, height, smallest == .Bc5) * (cook.splitColor ? 2 : 1)
            let fitsDisk = not limit or (required <= limit and (partial or Streaming.Pack.Alignment < limit - required))
            if fitsDisk and not admission.reduce
            {
                break
            }

            if context.isCancelled()
            {
                return {cook.format, partial}
            }

            if not hdr and image.pixelFormat != .RGBA8
            {
                image = image.convertedSamplesTo(.RGBA8)
            }

            if not partial and adjustsMask
            {
                reducedMask = MaskCoverage.from(ref image, cook.maskCutoffs)
            }

            if cook.splitColor
            {
                let color = partial ? ref reducedColor : ref image
                reducedColor = halve(color, ref g_SrgbTransfer)
            }

            admission.reduce -= Math.min(admission.reduce, 1)
            image = hdr ? halveHdr(ref image) : halve(ref image, curve)
            partial = true
        }
    }

    if partial and not admission.retryBytes
    {
        cache.noteLimitedTextureCook(cacheSpace: true)
    }

    var stored: Pixel.CompressedTextureSource
    var blocks: maybe *const Pixel.CompressedTextureSource
    if not partial and not cook.decoder and Utf8.startsWith(context.input, "DDS ")
    {
        // A file of plain texels, or of a block format Pixel does not expose, is encoded from its image.
        catch
        {
            stored = try readStoredBlocks(context.input)
            blocks = ref stored
        }
    }

    if verifiedDigest
    {
        // The pixels and any stored blocks now own their data. The digest already
        // covers the exact bytes borrowed by this cook.
        context.input = []
        context.releaseSourceRanges()
    }

    // Converted here, the decoded samples are released before the cook rather than held beside their copy.
    if not hdr and image.pixelFormat != .RGBA8
    {
        image = image.convertedSamplesTo(.RGBA8)
    }

    let cooked = try cook.cook(image, partial or admission.previewSide ? null : encoder, context, blocks, reducedMask: partial and adjustsMask ? ref reducedMask : null,
                               reducedColor: partial and cook.splitColor ? ref reducedColor : null)
    // The levels own their bytes: the publication below, which may wait for the writer, holds
    // no decoded pixels.
    releaseSourcePixels(ref image, ref reducedColor, ref stored)
    partial = partial or admission.previewSide != 0
    if context.isCancelled()
    {
        return {cooked.format, partial}
    }

    if not partial and cook.enabled and not cook.key.isEmpty() and not context.isCancelled()
    {
        // A source replaced after lookup can still be displayed from the decoded bytes.
        let key     = cook.keyOf(cooked)
        let digests = [verifiedDigest ? deref verifiedDigest : Hash.Md5.compute(context.input)]
        let recipe  = cook.recipe("", 0, 0, gpuBc7: cooked.gpuBc7)
        context.sourceChanged = recipe.sourceKey(digests, []) != key
        if not context.sourceChanged and not context.isCancelled()
        {
            if not context.isCancelled()
            {
                // The first writer holds a copy of the chain: it goes before the second one.
                scope
                {
                    var writer = TextureCook.packWriter(cooked, key)
                    context.publication = cache.enqueuePublication(TextureCook.cooker(), key, ref writer, context)
                }

                if cooked.levels.count > 1 and not context.isCancelled()
                {
                    var detail = TextureCook.packWriter(cooked, key, mip0: true)
                    discard cache.enqueuePublication(TextureCook.mip0Cooker(), key, ref detail, context)
                }
            }
        }
    }

    // The writer owns the complete chain. Stage only the tail, then mount
    // the same pack for demand-driven detail, as on a warm cache hit.
    let tail = cooked.levels.count > 1 and context.publication.state() != .Unqueued ?
               ImageStreaming.tailLevel(cooked.width, cooked.height, cast(u32, cooked.levels.count)) : 0
    deliverCookedTexture(ref context.output, cooked, tail, admission.retryBytes)
    return {cooked.format, partial}
}

// Releases the decoded pixels of a texture cook once its levels are built.
private func releaseSourcePixels(image: *Pixel.Image, reducedColor: maybe *Pixel.Image, stored: *Pixel.CompressedTextureSource)
{
    image.pixels.free()
    if reducedColor
    {
        reducedColor.pixels.free()
    }

    deref stored = {}
}

// Rebuild only the missing optional mip. The tail stays resident and keeps its original pack.
private func rebuildTextureMip0(context: *Streaming.DecodeContext, cook: TextureCook, cache: *Cook.Cache, format: TextureFormat, encoder: maybe *TextureCookDevice,
                                activity: maybe *ViewActivityLog, generation: u64) fail
    where ends cache
{
    let recipe = cook.recipe("", 0, 0, gpuBc7: encoder != null)
    let digests = [Hash.Md5.compute(context.input)]
    if recipe.sourceKey(digests, []) != cook.key or context.isCancelled()
    {
        reportViewCook(activity, .Textures, .Dropped, generation: generation)
        return
    }

    if not try reserveTextureCook(context, cache, ref cook)
    {
        // The loader parks this same request. Its queued count stays live.
        return
    }

    reportViewActivity(activity, .Textures, generation: generation)
    reportViewCook(activity, .Textures, .Started, generation: generation)
    var image = try cook.decodePixels(context.input)
    var stored: Pixel.CompressedTextureSource
    var blocks: maybe *const Pixel.CompressedTextureSource
    if not cook.decoder and Utf8.startsWith(context.input, "DDS ")
    {
        catch
        {
            stored = try readStoredBlocks(context.input)
            blocks = ref stored
        }
    }

    let cooked = try cook.cook(image, encoder, context, blocks, baseFormat: ref format)
    releaseSourcePixels(ref image, null, ref stored)
    if cooked.levels.count and cooked.gpuBc7 == (encoder != null) and not context.isCancelled()
    {
        var writer = TextureCook.packWriter(cooked, cook.key, mip0: true)
        context.publication = cache.enqueuePublication(TextureCook.mip0Cooker(), cook.key, ref writer, context)
    }
    reportViewCook(activity, .Textures, context.isCancelled() ? .Cancelled : .Finished, format, generation: generation)
}

// Reads the representative extent and its canvas without allocating decoded pixels.
internal func textureSourceExtent(input: [..] const u8)->(s32, s32) fail
{
    let header = try Pixel.ImageReader.probe("", input)
    if header.representativeIndex >= header.frames.count
    {
        fail Errors.InvalidFormatError{"the texture has no representative image"}
    }

    let frame  = ref header.frames[header.representativeIndex]
    let width  = Math.max(frame.width, header.canvasWidth)
    let height = Math.max(frame.height, header.canvasHeight)
    if width <= 0 or height <= 0
    {
        fail Errors.InvalidFormatError{"the texture has an invalid image extent"}
    }

    return (width, height)
}

// A header read precedes the full pixel decode. The bound covers conversion,
// mip filtering and copies held by publication. This worker never blocks on a cook: when others
// hold the memory, it returns false and the request waits for one of them to end.
private struct TextureAdmission
{
    reduce: u32
    previewSide: s32
    retryBytes: u64
}

private func reserveTextureCook(context: *Streaming.DecodeContext, cache: *Cook.Cache, cook: *const TextureCook, admission: maybe *TextureAdmission = null, early = false)->bool fail
{
    let budget = cache.options.cookMemoryBudget
    if not budget or context.input.count > budget / 2
    {
        cache.noteLimitedTextureCook(cacheSpace: false)
        fail Errors.BadParameterError{"texture input exceeds the CPU cook memory budget"}
    }

    let (width, height) = try cook.sourceExtent(context.input)
    try cook.checkOutput(width, height)
    let pixels = cast(u64, width) * cast(u64, height)
    let input  = context.input.count * 2
    let workspacePerPixel = cook.splitColor ? 48_u64 : 32_u64
    let full = Cook.addWorkingBytes(input, pixels, workspacePerPixel)
    let revision = Cook.processCookMemoryVersion()

    // A small image takes less time to encode whole than to read twice.
    const EarlyPixels = 1024 * 1024_u64
    let tailFirst = early and admission and pixels >= EarlyPixels
    if not tailFirst
    {
        context.cookMemory = cache.reserveCookMemory(full, .Textures)
        if context.cookMemory.hasValue()
        {
            return true
        }
    }

    // A streamed image can return its source staging before the next
    // admission. Keeping that input while waiting for a cook charge can
    // block the very mesh reads that must complete to release the charge.
    if not admission and not cache.options.devicePrerequisite and Cook.holdsProcessCookMemory()
    {
        context.retryAfterCookMemory(revision)
        return false
    }

    if not tailFirst
    {
        cache.noteLimitedTextureCook(cacheSpace: false)
    }

    if admission
    {
        // Decode and filter before encoding. The source and conversion scratch
        // overlap the first reduction, but not the encoder or publication.
        let w = cast(u32, width)
        let h = cast(u32, height)
        let tail = ImageStreaming.tailLevel(w, h, TextureCook.levelCountOf(w, h))
        let shift = Math.max(tail, 1_u32)
        let reduced = cast(u64, Math.max(w >> shift, 1)) * Math.max(h >> shift, 1)
        let decode = Cook.addWorkingBytes(input, pixels, cook.splitColor ? 32 : 24)
        let preview = Math.max(decode, Cook.addWorkingBytes(input, reduced, workspacePerPixel))
        if let decoder = cook.decoder where decoder.previewBytes and tail
        {
            let side = Math.max(w, h) >> shift
            let workspace = Cook.addWorkingBytes(input, decoder.previewBytes, 1)
            let native = Cook.addWorkingBytes(workspace, cast(u64, side) * side, workspacePerPixel)
            if native < preview
            {
                context.cookMemory = cache.reserveCookMemory(native, .Textures)
                if context.cookMemory.hasValue()
                {
                    admission.previewSide = cast(s32, side)
                    admission.retryBytes = full
                    return true
                }

                admission.retryBytes = native
                return false
            }
        }

        if preview < full
        {
            context.cookMemory = cache.reserveCookMemory(preview, .Textures)
            if context.cookMemory.hasValue()
            {
                admission.reduce = shift
                admission.retryBytes = full
                return true
            }

            admission.retryBytes = preview
            return false
        }

        admission.retryBytes = full
        return false
    }

    fail Errors.BadParameterError{"the host has too little free memory to cook the texture"}
}

// Reserve the entire chain before adding level zero. Even a tiny second
// level can otherwise force the largest one to be copied again.
func deliverCookedTexture(output: *Array!{u8}, cooked: CookedLevels, first = 0_u32, retryBytes = 0_u64)
{
    let levels = cooked.levels.toSlice()[first to]
    var size = cast(u64, #sizeof(StreamedLevels))
    for level in levels
    {
        size += level.count
    }

    output.reserve(size)
    let color = cooked.colorFirst == Swag.U32.Max ? cooked.colorFirst : cooked.colorFirst - Math.min(first, cooked.colorFirst)
    let head = StreamedLevels{cooked.format, Math.max(cooked.width >> first, 1), Math.max(cooked.height >> first, 1),
                              cast(u32, levels.count), cooked.format == .Bc5, color, first, retryBytes}
    output.resize(#sizeof(StreamedLevels))
    Memory.copy(unwrap output.buffer, ref head, #sizeof(StreamedLevels))
    for level in levels
    {
        appendCookedBytes(output, level.toSlice())
    }
}

// What the decode of a range of cooked levels needs, captured by value by its closure.
struct CookedLevelDecode
{
    first:  u32     // Largest level of the range.
    count:  u32     // Levels of the range, down to the smallest.
    format: TextureFormat
    width:  u32     // Width of level zero.
    height: u32     // Height of level zero.
    splitColor: bool
}

// Turns a range of cooked levels, read smallest first, into a streamed range, largest first.
func decodeCookedLevels(context: *Streaming.DecodeContext, job: CookedLevelDecode) fail
{
    let head = StreamedLevels{job.format, Math.max(job.width >> job.first, 1), Math.max(job.height >> job.first, 1), job.count, job.format == .Bc5, colorMipFirst(job.splitColor, job.first)}

    // The packed range changes level order but keeps every byte.
    context.output.reserve(#sizeof(StreamedLevels) + context.input.count)
    context.output.resize(#sizeof(StreamedLevels))
    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))

    // The input holds the smallest level first: level `first` ends it.
    var end = context.input.count
    for level in job.first until job.first + job.count
    {
        let bytes = streamedLevelBytes(job.format, Math.max(job.width >> level, 1), Math.max(job.height >> level, 1), head.normalZ)
        let size  = bytes * (job.splitColor and level != 0 ? 2 : 1)
        if size > end
        {
            fail Errors.InvalidFormatError{"a cooked level lies outside the range read"}
        }

        appendCookedBytes(ref context.output, context.input[end - size until end])
        end -= size
    }

    if end
    {
        fail Errors.InvalidFormatError{"the range read holds more than its cooked levels"}
    }
}

private func cookedTextureLevels(index: *const Streaming.Pack.Index, cook: *const TextureCook, key: Cook.Key)->LevelIndex fail
{
    let resource = index.find(TextureCook.Resource)
    if index.producer != TextureCook.cooker().producer() or
       index.key != key.value64() or
       resource == Streaming.Pack.NoResource or
       index.resourceKind(resource) != cast(u32, CookedSection.Texture) or
       not cook.accepts(index.descriptor(resource))
    {
        fail Errors.InvalidFormatError{"the cooked image pack has an incompatible index"}
    }

    // The parts are the levels, smallest first, each of the size of its level.
    var descriptor: CookedTextureDescriptor
    Memory.copy(ref descriptor, index.descriptor(resource).buffer, #sizeof(CookedTextureDescriptor))
    var format = descriptor.format == cast(u32, cook.format) ? cook.format : cook.candidate
    if descriptor.format == cast(u32, TextureFormat.Bc6hUfloat)
    {
        format = .Bc6hUfloat
    }
    else if descriptor.format == cast(u32, TextureFormat.Bc6hSfloat)
    {
        format = .Bc6hSfloat
    }
    var levels = LevelIndex{descriptor.width, descriptor.height, descriptor.levels, format, normalZ: format == .Bc5}
    let first = descriptor.levels > 1 ? 1_u32 : 0_u32
    if index.partCount(resource) != descriptor.levels - first
    {
        fail Errors.InvalidFormatError{"the cooked image pack has an incompatible index"}
    }

    levels.ranges.resize(descriptor.levels)
    for level in first until descriptor.levels
    {
        let part = index.part(resource, descriptor.levels - 1 - level)
        let bytes = streamedLevelBytes(format, levels.levelWidth(level), levels.levelHeight(level), levels.normalZ)
        if part.size != bytes * (cook.splitColor and level != 0 ? 2 : 1)
        {
            fail Errors.InvalidFormatError{"a packed level has the wrong size"}
        }

        levels.ranges[level] = {part.offset, part.size}
    }

    return levels
}

// Gives the renderer both the pack index and its source from a worker read.
private func lookupTexturePack(context: *Streaming.DecodeContext, cache: *Cook.Cache, cooker: Cook.Cooker, key: Cook.Key, limit = Swag.U64.Max) fail
{
    let lookup = cache.lookup(cooker, key, null, coalesceTouch: true, copyShared: false, allowEncodedShared: true)
    if not lookup.isHit()
    {
        return
    }

    let prefix = try cache.readPackPrefix(lookup.path, limit)
    Cook.appendValue(ref context.output, prefix.count)
    context.output.add(prefix.toSlice())
    let metadata = lookup.encode()
    context.output.add(metadata.toSlice())
}

internal impl ImageStreaming
{
    // Requests what an image without levels reads first: the lookup of its cooked pack when it may
    // have one, its whole file otherwise.
    mtd beginCooked(image: *StreamedImage, stamps: maybe *Cook.SourceStampRequests = null)
        where ends .loader
    {
        .releaseLookupRead(image)
        if not image.cook.enabled
        {
            .requestWhole(image)
            return
        }

        image.cook.cpuKey = {}
        image.stage       = .Header
        image.looking     = true
        .loader.release(image.head)
        let recipe = image.cook.recipe(image.path, image.size, image.offset)
        let cache  = unwrap .cache
        let variant = .hasGpuCookVariant(image)
        let bytes = Cook.VerifiedFileRead.byteCount(image.path.count, image.size)
        let keep = .onDemand and not image.backing and not variant and not cache.options.verifySources and
                   image.size and bytes <= .loader.lookupStagingRoom(.lookupBytes)
        if keep
        {
            image.lookupBytes = bytes
            .lookupBytes += bytes
        }

        image.head = cache.requestLookup(ref .loader, .source, recipe, .headPriority(image), image.profileName, .Texture,
                                         includeDigests: variant, stamps: stamps, fileRanges: true, allowEncodedShared: true,
                                         fileRead: keep ? ref image.lookupRead : null)
    }

    mtd releaseLookupRead(image: *StreamedImage)
        where ends .loader
    {
        if image.lookupRead.isValid()
        {
            .loader.release(image.lookupRead)
            image.lookupRead = {}
        }

        .lookupBytes -= image.lookupBytes
        image.lookupBytes = 0
    }

    mtd const hasGpuCookVariant(image: *const StreamedImage)->bool
    {
        return .cookDevice != null and image.cook.format == .Bc7 and image.cook.candidate != .Bc5 and image.cook.maskCutoffs.isEmpty()
    }

    // Both keys describe the same verified file range. A CPU miss supplies its digest.
    mtd requestGpuCookLookup(image: *StreamedImage, digest: Hash.Md5.Digest)
        where ends .loader
    {
        let recipe = image.cook.recipe(image.path, image.size, image.offset, gpuBc7: true)
        let key = recipe.sourceKey([digest], [])
        let cache = unwrap .cache
        let find = func|cache, key|(context: *Streaming.DecodeContext) fail
        {
            let cancelled = context.cancellationFlag()
            let lookup = cache.lookup(TextureCook.cooker(), key, ref context.profile, coalesceTouch: true,
                                      allowEncodedShared: true, cancelled: cancelled)
            if not context.isCancelled()
            {
                context.output = lookup.encode()
            }
        }

        image.looking = true
        .loader.release(image.head)
        image.head = .loader.request({priority: .headPriority(image), decode: find, profileAsset: image.profileName,
                                      profileStage: "Look up cooked asset", profileType: .Texture})
    }

    // A CPU pack can serve either mode. A GPU cook uses a separate key because its base
    // level uses a different fit. Keep the CPU key available for fallback.
    mtd readLookup(image: *StreamedImage)
        where ends .loader
    {
        image.looking = false
        let data = .loader.data(image.head)
        var result: Cook.StreamedLookup
        if image.cook.cpuKey.isEmpty() and .hasGpuCookVariant(image)
        {
            result = catch Cook.StreamedLookup.decode(data) orelse Cook.StreamedLookup{}
        }
        else
        {
            result.lookup = catch Cook.Lookup.decode(data) orelse Cook.Lookup{}
        }

        let lookup = ref result.lookup
        image.cook.key = lookup.key
        if lookup.isHit()
        {
            // A cook may have published the pack over a file the source still holds open.
            image.cookPath  = lookup.path
            image.localCook = (unwrap .cache).lookupUsesLocalFile(lookup)
            .source.reopen(image.cookPath)
            .requestCookedHead(image, Streaming.Pack.Alignment)
            return
        }

        if lookup.key.isEmpty()
        {
            .useCpuCookKey(image)
        }
        else if result.digests.count == 1
        {
            image.cook.cpuKey = lookup.key
            .requestGpuCookLookup(image, result.digests[0])
            return
        }

        image.cook.enabled = not image.cook.key.isEmpty()
        .recook(image)
    }

    mtd useCpuCookKey(image: *StreamedImage)
    {
        image.cook.key    = image.cook.cpuKey
        image.cook.cpuKey = {}
    }

    // Requests the first `size` bytes of the cooked pack of an image; the index of a texture pack
    // fits in the first chunk boundary.
    mtd requestCookedHead(image: *StreamedImage, size: u64)
        where ends .loader
    {
        .releaseLookupRead(image)
        .loader.release(image.head)

        // Taken before the read opens the file, so that a pack that replaces it never passes for the one read.
        image.cookFile = catch File.info(image.cookPath) orelse File.FileInfo{}
        let files = (unwrap .cache).packFiles(image.cookPath, .source)
        image.head = .loader.request({source: files, resource: image.cookPath.toString(), size: size, priority: .headPriority(image), profileAsset: image.profileName, profileType: .Texture})
    }

    // Reads the whole file of an image and cooks it again, when its pack is missing or is not the
    // one the image needs. The file is used as it is when nothing is cooked on demand.
    mtd recook(image: *StreamedImage)
        where ends .loader
    {
        image.cook.enabled = image.cook.enabled and .onDemand
        let retained = image.lookupRead
        image.lookupRead = {}
        defer if retained.isValid()
        {
            .loader.release(retained)
        }

        .releaseLookupRead(image)
        .loader.release(image.head)
        image.head = {}
        .requestWhole(image, retained: retained)
    }

    // Handles the failed read of the header of an image: a missing pack is cooked, a KTX2 file
    // that cannot be read fails.
    mtd headerFailed(image: *StreamedImage)
        where ends .loader
    {
        if image.localCook and not image.looking
        {
            let promoted = Cook.promotedPackPath(image.cookPath)
            if not promoted.isEmpty()
            {
                image.cookPath = promoted
                .source.reopen(image.cookPath)
                .requestCookedHead(image, Streaming.Pack.Alignment)
                return
            }
        }

        if image.cook.enabled
        {
            // A lookup that failed has no key to publish under.
            if image.looking
            {
                image.looking = false
                .useCpuCookKey(image)
                image.cook.enabled = not image.cook.key.isEmpty()
            }

            .recook(image)
            return
        }

        image.stage = .Failed
    }

    // Handles the failed read of levels of an image: a cooked pack that cannot be read, a damaged
    // one among them, is cooked again from the image file; a KTX2 image keeps the levels it holds,
    // and reads the others again a few times when the read itself failed.
    mtd levelsFailed(image: *StreamedImage, first: u32)
    {
        if first == 0 and image.mip0Pack
        {
            // The cache can reclaim this file between its lookup and its upload.
            .loader.release(image.requests[0])
            image.requests[0] = {}
            if image.mapped.count
            {
                image.mapped[0] = null
            }

            .retireMip0(image)
            image.mip0Retried = true
            .reportMissingMip0()
            return
        }

        let kind = .loader.requestFailure(image.requests[first]).kind
        .stop(image)
        if not image.pack
        {
            if kind != .Read or image.readFailures >= ReadRetries
            {
            image.stage = .Failed
                return
            }

            // The file may answer again: wait longer after each failure, then read the levels once more.
            image.readRetry    = .frame + (ReadRetryFrames << image.readFailures)
            image.readFailures += 1
            image.failedLevel  = first
            image.requests.resize(image.levels.levelCount)
            if not image.backing
            {
                .source.reopen(image.path.toString())
            }

            return
        }

        // The cook delivers every level: the resident ones are replaced, not kept.
        (unwrap .cache).removeSeen(TextureCook.cooker(), image.cook.key, image.cookFile)
        .retirePack(image)
        image.levels    = {}
        image.resident  = 0
        image.repairing = image.cook.enabled and image.residentBytes != 0
        .recook(image)
    }

    // Opens the cooked pack whose index an image read, then requests its levels; reads more of
    // the index when it does not fit, and cooks the image again when the pack is not one this
    // image, this device and this build would write.
    mtd readCookedHeader(image: *StreamedImage)
    {
        let data   = .loader.data(image.head)
        let needed = catch Streaming.Pack.Index.indexSize(data) orelse 0
        if needed > data.count
        {
            .requestCookedHead(image, needed)
            return
        }

        var failure: Swag.Error
        let index = catch Streaming.Pack.Index.parse(data) into failure orelse Streaming.Pack.Index{}
        if not failure.isEmpty()
        {
            .recook(image)
            return
        }

        let levels = catch cookedTextureLevels(ref index, ref image.cook, image.cook.key)
        {
            .recook(image)
            return
        }

        image.packFormat = levels.format
        image.pack       = Memory.new!{Streaming.Pack.Source}()
        image.pack.open(index, image.cookPath, (unwrap .cache).packFiles(image.cookPath, .source), localCook: image.localCook)
        .startLevels(image, levels)
        .loader.release(image.head)
        image.head = {}
        if image.levels.levelCount > 1
        {
            .lookupMip0(image)
        }
    }

    mtd finishPackRepair(image: *StreamedImage)
        where ends .loader
    {
        if not image.repairing
        {
            return
        }

        .loader.release(image.repairRequest)
        image.repairRequest     = {}
        image.repairPublication = {}
        image.repairing         = false
    }

    // The full repaired chain is already drawable. Wait for its own published pack before
    // reattaching a level index to it, keeping the replacement usable even if the write failed.
    mtd advancePackRepair(image: *StreamedImage)
    {
        if not image.repairing
        {
            return
        }

        if image.repairRequest.isValid()
        {
            let state = .loader.state(image.repairRequest)
            if state == .Ready or state == .Failed or state == .Released
            {
                defer .finishPackRepair(image)
                if state == .Ready
                {
                    catch .mountRepairedPack(image, .loader.data(image.repairRequest)) {}
                }
            }

            return
        }

        let state = image.repairPublication.state()
        if state == .Pending
        {
            return
        }

        if state != .Committed
        {
            .finishPackRepair(image)
            return
        }

        let cache = unwrap .cache
        let key   = image.repairPublication.key
        image.repairRequest = .loader.request({priority: .headPriority(image), profileAsset: image.profileName,
                                               profileType: .Texture, profileStage: "Reopen repaired texture pack",
                                               decode: func|cache, key|(context: *Streaming.DecodeContext) fail
                                               {
                                                   try lookupTexturePack(context, cache, TextureCook.cooker(), key)
                                               }})
    }

    private mtd mountRepairedPack(image: *StreamedImage, data: [..] const u8) fail
    {
        var reader = Cook.ByteReader{bytes: data}
        let size   = try reader.value!{u64}()
        let prefix = try reader.take(size)
        let lookup = try Cook.Lookup.decode(data[reader.offset to])
        let index  = try Streaming.Pack.Index.parse(prefix)
        let key    = image.repairPublication.key
        let levels = try cookedTextureLevels(ref index, ref image.cook, key)
        let resident = image.publishedTail
        if not lookup.isHit() or resident >= levels.levelCount or
           Math.max(levels.width >> resident, 1) != image.wholeWidth or Math.max(levels.height >> resident, 1) != image.wholeHeight or
           levels.format != image.format or levels.normalZ != image.normalZ.texture.isValid() or
           levels.levelCount != TextureCook.levelCountOf(levels.width, levels.height)
        {
            fail Errors.InvalidFormatError{"the repaired pack does not match the resident image"}
        }

        let cache = unwrap .cache
        image.cookPath   = lookup.path
        image.cookFile   = catch File.info(image.cookPath) orelse File.FileInfo{}
        image.localCook  = cache.lookupUsesLocalFile(ref lookup)
        image.packFormat = levels.format
        image.pack       = Memory.new!{Streaming.Pack.Source}()
        .source.reopen(image.cookPath)
        image.pack.open(index, image.cookPath, cache.packFiles(image.cookPath, .source), localCook: image.localCook)
        if key == image.cook.cpuKey
        {
            .useCpuCookKey(image)
        }
        else
        {
            image.cook.key = key
        }

        let first = levels.levelCount > 1 ? 1_u32 : 0_u32
        image.tailFirst   = Math.max(first, tailLevel(levels.width, levels.height, levels.levelCount))
        image.levels      = levels
        image.resident    = resident
        image.target      = resident
        image.publishedTail = 0
        if resident
        {
            .openLevelRequests(image)
            image.stage = .Levels
        }
        image.mip0Retried = false
        .account(image)
        if first
        {
            .lookupMip0(image)
        }
    }

    // Load only the optional index here. The payload follows the ordinary packed range path.
    mtd lookupMip0(image: *StreamedImage)
        where ends .loader
    {
        let cache = unwrap .cache
        let key   = image.cook.key
        let bytes = streamedLevelBytes(image.packFormat, image.levels.width, image.levels.height, image.levels.normalZ)
        let chunks = bytes / Streaming.Pack.ChunkSize + 1
        let indexLimit = Streaming.Pack.Alignment + chunks * #sizeof(Streaming.Pack.ChunkEntry)
        image.mip0State = .Lookup
        image.mip0Request = .loader.request({priority: .levelPriority(image, 0, 1),
                                             profileAsset: image.profileName, profileType: .Texture,
                                             profileStage: "Look up texture mip zero",
                                             decode: func|cache, key, indexLimit|(context: *Streaming.DecodeContext) fail
                                             {
                                                 try lookupTexturePack(context, cache, TextureCook.mip0Cooker(), key, indexLimit)
                                             }})
    }

    mtd openMip0(image: *StreamedImage, data: [..] const u8) fail
    {
        var reader = Cook.ByteReader{bytes: data}
        let size   = try reader.value!{u64}()
        let prefix = try reader.take(size)
        let lookup = try Cook.Lookup.decode(data[reader.offset to])
        let index  = try Streaming.Pack.Index.parse(prefix)
        let resource = index.find(TextureCook.Resource)
        if not lookup.isHit() or
           index.producer != TextureCook.mip0Cooker().producer() or
           index.key != image.cook.key.value64() or
           resource == Streaming.Pack.NoResource or
           index.resourceKind(resource) != cast(u32, CookedSection.Texture) or
           index.partCount(resource) != 1 or
           not image.cook.accepts(index.descriptor(resource))
        {
            fail Errors.InvalidFormatError{"the optional texture mip has an invalid index"}
        }

        var descriptor: CookedTextureDescriptor
        Memory.copy(ref descriptor, index.descriptor(resource).buffer, #sizeof(CookedTextureDescriptor))
        let part = index.part(resource, 0)
        let bytes = streamedLevelBytes(image.packFormat, image.levels.width, image.levels.height, image.levels.normalZ)
        if descriptor.width != image.levels.width or
           descriptor.height != image.levels.height or
           descriptor.format != cast(u32, image.packFormat) or
           part.size != bytes
        {
            fail Errors.InvalidFormatError{"the optional texture mip does not match its mip chain"}
        }

        image.levels.ranges[0] = {part.offset, part.size}
        image.mip0Pack = Memory.new!{Streaming.Pack.Source}()
        image.mip0Pack.transientFile = true
        let cache = unwrap .cache
        image.mip0Pack.open(index, lookup.path, cache.packFiles(lookup.path, .source), localCook: cache.lookupUsesLocalFile(ref lookup))
    }

    mtd finishMip0Request(image: *StreamedImage)
        where ends .loader
    {
        .loader.release(image.mip0Request)
        image.mip0Request = {}
        image.mip0State   = .Idle
    }

    mtd advanceMip0(image: *StreamedImage)
    {
        switch image.mip0State
        {
        case .Idle:
            break

        case .Lookup:
            let state = .loader.state(image.mip0Request)
            if state == .Ready
            {
                let data = .loader.data(image.mip0Request)
                if data.count
                {
                    catch .openMip0(image, data) {}
                }
            }
            else if state != .Failed and state != .Released
            {
                return
            }

            .finishMip0Request(image)
            if not image.mip0Pack
            {
                if .onDemand and not image.mip0Retried
                {
                    image.mip0State = .Missing
                }
                else
                {
                    .reportMissingMip0()
                }
            }

        case .Missing:
            if image.resident < image.levels.levelCount
            {
                .requestMip0Repair(image)
            }

        case .Rebuild:
            let state = .loader.state(image.mip0Request)
            if state != .Ready and state != .Failed and state != .Released
            {
                return
            }

            let publication = .loader.publication(image.mip0Request).state()
            if publication == .Pending
            {
                return
            }

            .finishMip0Request(image)
            if publication == .Committed
            {
                .lookupMip0(image)
            }
            else
            {
                .reportMissingMip0(cacheSpace: publication == .CacheFull)
            }
        }
    }

    mtd requestMip0Repair(image: *StreamedImage)
        where ends .loader
    {
        let cook = image.cook
        let format = image.packFormat
        let streaming = me
        var desc = .fileRead(image)
        desc.priority = .levelPriority(image, 0, 1)
        desc.profileStage = "Rebuild optional texture mip"
        desc.parameters = cook.decodeParameters()
        let activity   = .activity
        let generation = .cookGeneration
        trackViewCook(ref desc, activity, .Textures, false, generation)
        desc.decode = func|format, streaming, activity, generation|(context: *Streaming.DecodeContext) fail
        {
            let cook = TextureCook.fromDecode(context)
            let encoder = cook.cpuKey.isEmpty() ? null : streaming.cookDevice
            defer #fail reportTextureCookFailure(context, activity, generation)
            catch rebuildTextureMip0(context, cook, unwrap streaming.cache, format, encoder, activity, generation) as error
            {
                reportTextureCookError(context, activity, error, generation)
                fail error
            }
        }

        image.mip0Retried = true
        image.mip0State   = .Rebuild
        var identity = Cook.KeyBuilder.create(TextureCook.mip0Cooker())
        identity.addContent("texture", cook.key.digest)
        image.mip0Request = .loader.requestContent(desc, identity.finish().digest)
    }

    mtd reportMissingMip0(cacheSpace = false)
    {
        if cacheSpace
        {
            (unwrap .cache).noteLimitedTextureCook(cacheSpace: true)
        }

        reportViewCook(.activity, .Textures, .Unavailable, generation: .cookGeneration)
        reportViewCookProblem(.activity, .Textures, "Textures", "Low mips until next load", generation: .cookGeneration)
    }

    // Requests `count` cooked levels of an image from `first` down, read as one range of its pack.
    mtd requestCookedRange(image: *StreamedImage, first, count: u32)->Streaming.Request
        where image.mapped keeps me
        where ends .uploads
    {
        let low  = image.levels.range(first + count - 1).offset
        let high = image.levels.range(first).offset + image.levels.range(first).size
        let source = first == 0 and image.levels.levelCount > 1 ? image.mip0Pack : image.pack
        if not source
        {
            return {}
        }

        var desc = Streaming.RequestDesc{source: source,
                                         resource: TextureCook.Resource,
                                         offset: low,
                                         size: high - low,
                                         priority: .levelPriority(image, first, count),
                                         profileAsset: image.profileName,
                                         profileStage: "Stage cooked texture",
                                         profileType: .Texture}
        if image.mapped.count
        {
            image.mapped[first] = null
            var failure: Swag.Error
            let upload = catch .uploads.acquire(desc.size) into failure orelse null
            if failure.isEmpty()
            {
                if not upload
                {
                    return {}
                }

                let mapped: *MappedUpload = upload
                image.mapped[first] = mapped
                if not source.localCook
                {
                    desc.profileStage = "Verify cooked texture"
                }

                return .loader.requestInto(desc, mapped.bytes[0 until desc.size], func|mapped|()
                {
                    discard mapped.released.raise()
                })
            }
        }

        let job = CookedLevelDecode{first, count, image.packFormat, image.levels.width, image.levels.height, image.cook.splitColor}
        desc.decode = func|job|(context: *Streaming.DecodeContext) fail
        {
            try decodeCookedLevels(context, job)
        }

        return .loader.request(desc)
    }
}
