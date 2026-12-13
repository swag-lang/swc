using Core, Core.Math, Assets

// How an image file without levels (PNG, JPEG) is cooked once into a pack, so that later runs
// stream it by level as they stream KTX2 (std.prism.024).
//
// The pack holds one resource of the texture section: its parts are the levels, smallest first,
// as BC4 or BC7 blocks when supported and RGBA8 texels otherwise, rows top first. Its
// descriptor gives the format and the size of level zero ([[CookedTextureDescriptor]]).
//
// The pack is a result of the cooker `prism-texture` in the cook cache of the renderer
// ([[Assets.Cook.Cache]], std.assets.001): its key hashes the content of the file, the format, the
// filtering and the build. A cook is plain data, captured by the decode that cooks; the cache
// belongs to the renderer, which outlives the decodes.
struct TextureCook
{
    enabled:     bool         // Whether the image is cooked into a pack.
    key:         Cook.Key     // Key of the pack, once the lookup computed it.
    cpuKey:      Cook.Key     // CPU pack key when the lookup also tried the Vulkan encoder.
    format:      TextureFormat
    linearLight: bool     // Whether finer levels average color in linear light: images only read as color.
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
    vulkanBc7: bool
    width:     u32
    height:    u32
    levels:    Array!{Array!{u8}}
}

impl TextureCook
{
    // Name of the resource of a cooked texture in its pack.
    const Resource = "texture"

    // Vulkan format numbers used by the streamed level index.
    const VkFormatRgba8 = 37_u32
    const VkFormatBc4   = 139_u32
    const VkFormatBc7   = 145_u32

    func create(enabled: bool, format: TextureFormat, linearLight: bool)->TextureCook
    {
        return {enabled: enabled, format: format, linearLight: linearLight}
    }

    // Returns the cooker of the texture packs.
    func cooker()->Cook.Cooker => cookerOf("prism-texture")

    // Returns the recipe for the encoded image's range in `path`.
    mtd const recipe(path: string, size, offset: u64, vulkanBc7 = false)->Cook.Recipe
    {
        var result = Cook.Recipe.create(cooker())
        result.addInput(path, offset, size)

        // Preserve the established CPU keys for BC7 and RGBA8.
        result.addNumber("blocks", .format == .Bc7 ? 1 : 0)
        result.addNumber("linearLight", .linearLight ? 1 : 0)
        if .format == .Bc4
        {
            result.addNumber("bc4", 1)
        }

        if vulkanBc7
        {
            result.addNumber("vulkanBc7", VulkanBc7Encoder.identity())
        }

        let build = buildIdentity()
        result.addParameter("build", build.toSlice())
        return result
    }

    mtd const vkFormat()->u32
    {
        switch .format
        {
        case .Bc4: return VkFormatBc4
        case .Bc7: return VkFormatBc7
        default:   return VkFormatRgba8
        }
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
        return head.format == cast(u32, .format) and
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
    mtd const cook(image: Pixel.Image, encoder: maybe *VulkanBc7Encoder = null)->CookedLevels fail
    {
        var result: #returntype
        result.format = .format
        result.width  = cast(u32, image.width)
        result.height = cast(u32, image.height)
        var level = image.convertedTo(.RGBA8)
        let count = levelCountOf(result.width, result.height)
        result.levels.reserve(count)
        let curve = SrgbCurve.create()
        for index in count
        {
            if .format.isCompressed()
            {
                var bytes: Array!{u8}
                if encoder and .format == .Bc7 and index == 0
                {
                    bytes = encoder.tryEncode(level)
                    result.vulkanBc7 = not bytes.isEmpty()
                }

                if bytes.isEmpty()
                {
                    let blocks = try Pixel.CompressedTextureSource.encode(level, .format == .Bc4 ? .BC4 : .BC7)
                    bytes.add(blocks.data())
                }

                result.levels.add(#move bytes)
            }
            else
            {
                var texels = level.flipped()
                result.levels.add(#move texels.pixels)
            }

            if index + 1 < count
            {
                level = halve(level, .linearLight ? ref curve : null)
            }
        }

        return result
    }

    // Publishes `cooked` as the pack of the cook in `cache`; failures are ignored, as the next run
    // cooks the image again.
    mtd const write(cooked: CookedLevels, cache: *Cook.Cache)
    {
        var parts: Array!{[..] const u8}
        for index in cooked.levels.count
        {
            parts.add(cooked.levels[cooked.levels.count - 1 - index].toSlice())
        }

        let descriptor = CookedTextureDescriptor{cast(u32, cooked.format), cooked.width, cooked.height, cast(u32, cooked.levels.count)}
        let key        = not cooked.vulkanBc7 and not .cpuKey.isEmpty() ? .cpuKey : .key
        var writer     = Streaming.Pack.Writer.create(cooker().producer(), key.value64())
        writer.add(cast(u32, CookedSection.Texture), Resource, parts.toSlice(), Swag.makeSlice(cast([*] const u8, ref descriptor), #sizeof(CookedTextureDescriptor)))
        let bytes = writer.finish()
        cache.publish(cooker(), key, bytes.toSlice())
    }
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
            let value = cast(f32, code) / 255
            result.toLinear[code] = value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
        }

        for step in 4097
        {
            let value   = cast(f32, step) / 4096
            let encoded = value <= 0.0031308 ? value * 12.92 : 1.055 * Math.pow(value, 1 / 2.4) - 0.055
            result.toCode[step] = cast(u8, Math.clamp(Math.round(encoded * 255), 0, 255))
        }

        return result
    }
}

// Returns an RGBA8 image of half the size of `image`, at least one texel, each texel the average
// of the two by two texels it covers, counted from the top row as the GPU counts them; an odd last
// row or column is repeated. Color averages in linear light when `curve` is given.
func halve(image: Pixel.Image, curve: maybe *const SrgbCurve)->Pixel.Image
{
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let targetW = Math.max(width >> 1, 1)
    let targetH = Math.max(height >> 1, 1)
    var result  = Pixel.Image.create(cast(s32, targetW), cast(s32, targetH), .RGBA8)
    let source  = image.pixels.toSlice()
    let target  = result.pixels.storage()
    for top in targetH
    {
        // Rows are stored bottom first.
        let row0 = (height - 1 - Math.min(top * 2, height - 1)) * width * 4
        let row1 = (height - 1 - Math.min(top * 2 + 1, height - 1)) * width * 4
        let out  = (targetH - 1 - top) * targetW * 4
        for x in targetW
        {
            let column0 = Math.min(x * 2, width - 1) * 4
            let column1 = Math.min(x * 2 + 1, width - 1) * 4
            let corners: [4] u64 = [row0 + column0, row0 + column1, row1 + column0, row1 + column1]
            for channel in 4
            {
                if curve and channel < 3
                {
                    var sum = 0_f32
                    for corner in corners
                    {
                        sum += curve.toLinear[source[corner + channel]]
                    }

                    target[out + x * 4 + channel] = curve.toCode[cast(u64, Math.round(sum * 1024))]
                }
                else
                {
                    var sum = 2_u32
                    for corner in corners
                    {
                        sum += source[corner + channel]
                    }

                    target[out + x * 4 + channel] = cast(u8, sum >> 2)
                }
            }
        }
    }

    return result
}

// Decodes a whole image file and cooks its levels, which it delivers largest first, as a
// streamed range of levels; publishes them as the pack of `cook` in `cache` when it has a key.
func decodeCooked(context: *Streaming.DecodeContext, cook: TextureCook, cache: *Cook.Cache, encoder: maybe *VulkanBc7Encoder) fail
{
    let image  = try Pixel.Image.decode(context.input)
    let cooked = try cook.cook(image, encoder)
    if cook.enabled and not cook.key.isEmpty() and not context.isCancelled()
    {
        cook.write(cooked, cache)
    }

    let head = StreamedLevels{cooked.format, cooked.width, cooked.height, cast(u32, cooked.levels.count)}
    context.output.resize(#sizeof(StreamedLevels))
    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
    for level in cooked.levels
    {
        context.output.add(level.toSlice())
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
}

// Turns a range of cooked levels, read smallest first, into a streamed range, largest first.
func decodeCookedLevels(context: *Streaming.DecodeContext, job: CookedLevelDecode) fail
{
    let head = StreamedLevels{job.format, Math.max(job.width >> job.first, 1), Math.max(job.height >> job.first, 1), job.count}
    context.output.resize(#sizeof(StreamedLevels))
    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))

    // The input holds the smallest level first: level `first` ends it.
    var end = context.input.count
    for level in job.first until job.first + job.count
    {
        let size = job.format.byteCount(Math.max(job.width >> level, 1), Math.max(job.height >> level, 1))
        if size > end
        {
            fail Errors.InvalidFormatError{"a cooked level lies outside the range read"}
        }

        context.output.add(context.input[end - size until end])
        end -= size
    }

    if end
    {
        fail Errors.InvalidFormatError{"the range read holds more than its cooked levels"}
    }
}

internal impl ImageStreaming
{
    // Requests what an image without levels reads first: the lookup of its cooked pack when it may
    // have one, its whole file otherwise.
    mtd beginCooked(image: *StreamedImage)
    {
        if not image.cook.enabled
        {
            .requestWhole(image)
            return
        }

        .requestCookLookup(image, false)
    }

    // Hashes the file unless the source index knows it, then looks for the selected pack.
    mtd requestCookLookup(image: *StreamedImage, vulkanBc7: bool)
    {
        image.stage   = .Header
        image.looking = true
        .loader.release(image.head)
        let recipe = image.cook.recipe(image.path, image.size, image.offset, vulkanBc7)
        image.head = (unwrap .cache).requestLookup(ref .loader, ref .source, recipe, .headPriority(image))
    }

    // A CPU pack can serve either mode. A Vulkan cook uses a separate key because its base
    // level uses a different fit. Keep the CPU key available for fallback.
    mtd readLookup(image: *StreamedImage)
    {
        image.looking = false
        let lookup = catch Cook.Lookup.decode(.loader.data(image.head)) orelse Cook.Lookup{}
        image.cook.key = lookup.key
        if lookup.isHit()
        {
            image.cookPath = lookup.path
            .requestCookedHead(image, Streaming.Pack.Alignment)
            return
        }

        if lookup.key.isEmpty()
        {
            .useCpuCookKey(image)
        }
        else if .vulkanBc7 and image.cook.format == .Bc7 and image.cook.cpuKey.isEmpty()
        {
            image.cook.cpuKey = lookup.key
            .requestCookLookup(image, true)
            return
        }

        if not .onDemand or image.cook.key.isEmpty()
        {
            image.cook.enabled = false
        }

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
    {
        .loader.release(image.head)
        image.head = .loader.request({source: ref .source, resource: image.cookPath.toString(), size: size, priority: .headPriority(image)})
    }

    // Reads the whole file of an image and cooks it again, when its pack is missing or is not the
    // one the image needs.
    mtd recook(image: *StreamedImage)
    {
        .loader.release(image.head)
        image.head = {}
        .requestWhole(image)
    }

    // Handles the failed read of the header of an image: a missing pack is cooked, a KTX2 file
    // that cannot be read fails.
    mtd headerFailed(image: *StreamedImage)
    {
        if image.cook.enabled
        {
            // A lookup that failed has no key to publish under.
            if image.looking
            {
                image.looking = false
                .useCpuCookKey(image)
                image.cook.enabled = .onDemand and not image.cook.key.isEmpty()
            }

            .recook(image)
            return
        }

        image.stage = .Failed
    }

    // Handles the failed read of levels of an image: a cooked pack that cannot be read, a damaged
    // one among them, is cooked again from the image file; a KTX2 image stops with the levels it
    // holds.
    mtd levelsFailed(image: *StreamedImage)
    {
        .stop(image)
        if not image.pack
        {
            image.stage = .Failed
            return
        }

        // The cook delivers every level: the resident ones are replaced, not kept.
        (unwrap .cache).remove(TextureCook.cooker(), image.cook.key)
        Memory.delete(image.pack)
        image.pack     = null
        image.levels   = {}
        image.resident = 0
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

        let resource = index.find(TextureCook.Resource)
        if index.producer != TextureCook.cooker().producer() or
           index.key != image.cook.key.value64() or
           resource == Streaming.Pack.NoResource or
           index.resourceKind(resource) != cast(u32, CookedSection.Texture) or
           not image.cook.accepts(index.descriptor(resource))
        {
            .recook(image)
            return
        }

        // The parts are the levels, smallest first, each of the size of its level.
        var descriptor: CookedTextureDescriptor
        Memory.copy(ref descriptor, index.descriptor(resource).buffer, #sizeof(CookedTextureDescriptor))
        let format = image.cook.format
        var levels = LevelIndex{descriptor.width, descriptor.height, descriptor.levels, image.cook.vkFormat()}
        if index.partCount(resource) != descriptor.levels
        {
            .recook(image)
            return
        }

        for level in descriptor.levels
        {
            let part = index.part(resource, descriptor.levels - 1 - level)
            if part.size != format.byteCount(levels.levelWidth(level), levels.levelHeight(level))
            {
                .recook(image)
                return
            }

            levels.ranges.add({part.offset, part.size})
        }

        image.pack = Memory.new!{Streaming.Pack.Source}()
        image.pack.open(index, image.cookPath, ref .source)
        .startLevels(image, levels)
    }

    // Requests `count` cooked levels of an image from `first` down, read as one range of its pack.
    mtd requestCookedRange(image: *StreamedImage, first, count: u32, after: [..] const Streaming.Request)->Streaming.Request
    {
        let low    = image.levels.range(first + count - 1).offset
        let high   = image.levels.range(first).offset + image.levels.range(first).size
        let job    = CookedLevelDecode{first, count, image.cook.format, image.levels.width, image.levels.height}
        let decode = func|job|(context: *Streaming.DecodeContext) fail
        {
            try decodeCookedLevels(context, job)
        }

        return .loader.request({source: unwrap image.pack,
                                resource: TextureCook.Resource,
                                offset: low,
                                size: high - low,
                                priority: .levelPriority(image, first, count),
                                after: after,
                                decode: decode})
    }
}
