#global public

using Core, Core.Math, Assets

// Counters of the images a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferImageFiles]]).
struct ImageStreamingStats
{
    public
    {
        images:         u32     // Images the renderer streams.
        drawable:       u32     // Of them, those with levels read from their file on the GPU.
        complete:       u32     // Those with every level on the GPU.
        failed:         u32     // Those that stopped on an error; their resident levels stay.
        settled:        u32     // Those that hold every level the memory budget gives them.
        visible:        u32     // Those the last frame drew.
        visibleSettled: u32     // Those the last frame drew that are settled.
        changes:        u64     // Changes of resident levels since the upload: raises and drops.
        evicted:        u64     // Levels dropped since the upload to stay within the memory budget.
        resident:       u64     // Bytes of GPU memory the textures of the streamed images hold.
        loader:         Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
    }
}

// Where a streamed image stands.
internal enum StreamedStage
{
    Idle         // Not streamed: decoded at import, or unused.
    Header       // Its header and level index are read.
    Levels       // Its levels are read, the tail first, then one finer level at a time.
    Whole        // Its whole file is read and decoded at once.
    Paused       // Its finer levels are not wanted: what is resident stays.
    Complete     // Every level is resident.
    Failed       // It could not be read or decoded: what is resident stays.
}

// What the decode of a range of KTX2 levels needs, captured by value by its closure.
internal struct LevelDecode
{
    first:       u32      // Largest level of the range.
    count:       u32      // Levels of the range, down to the smallest.
    sampled:     u64      // Bit of each texture format the device samples.
    compression: TextureCompression     // Block format universal textures are transcoded to.
    colorUse:    bool     // Whether a material reads the image as color.
    greenUse:    bool     // Whether a material reads more than its red channel.
}

// Head of the data a decode delivers, followed by the levels, largest first, as the device
// writes them.
internal struct StreamedLevels
{
    format: TextureFormat     // Format of the levels: linear, the sRGB variant is chosen at upload.
    width:  u32     // Width of the largest level.
    height: u32     // Height of the largest level.
    levels: u32     // Levels held; zero for one image whose chain the device builds.
}

// Where the levels of a streamed texture lie in what it is read from, largest first: a KTX2
// file, or the texture resource of a cooked pack.
internal struct LevelIndex
{
    width:      u32     // Width of level zero, in texels.
    height:     u32     // Height of level zero, in texels.
    levelCount: u32
    vkFormat:   u32     // Vulkan format of the stored levels; zero for universal texels.
    ranges:     Array!{Pixel.Ktx2LevelRange}
}

internal impl LevelIndex
{
    func fromKtx2(levels: Pixel.Ktx2Levels)->LevelIndex
    {
        var result = LevelIndex{levels.width, levels.height, levels.levelCount, levels.vkFormat}
        for level in levels.levelCount
        {
            result.ranges.add(levels.range(level))
        }

        return result
    }

    mtd const range(level: u32)->Pixel.Ktx2LevelRange => .ranges[level]
    mtd const levelWidth(level: u32)->u32  => Math.max(.width >> level, 1)
    mtd const levelHeight(level: u32)->u32 => Math.max(.height >> level, 1)
}

// One image of the scene the renderer streams.
internal struct StreamedImage
{
    path:      String
    offset:    u64     // Offset of the encoded image within the file.
    size:      u64     // Bytes of the file.
    ktx2:      bool
    priority:  f32 = 1     // Priority the caller gave, one by default; zero pauses.
    stage:     StreamedStage
    colorUse:  bool
    dataUse:   bool
    greenUse:  bool
    head:      Streaming.Request                // Header, level index and metadata, held while levels load.
    headSize:  u64                              // Bytes of the file the level decodes read, to read them again.
    whole:     Streaming.Request                // The whole file, for images that do not stream by level.
    levels:    LevelIndex                       // Level index, once the header is read.
    tailFirst: u32                              // Largest level of the tail, read as one request.
    resident:  u32                              // First resident level; `levels.levelCount` before the tail.
    requests:  Array!{Streaming.Request}        // Request of each level not yet resident; the tail's at `tailFirst`.
    cook:      TextureCook                      // How an image without levels is cooked; disabled for a KTX2 file.
    cookPath:  String                           // File of its cooked pack, once a lookup found it.
    looking:   bool                             // Whether `head` is the lookup of its cooked pack.
    pack:      maybe *Streaming.Pack.Source     // The cooked pack its levels are read from.

    // Residency within the memory budget (imageresidency.swg).
    format:        TextureFormat     // Format of the resident levels, linear; meaningful once `formatKnown`.
    formatKnown:   bool
    wholeWidth:    u32     // Size of an image read whole, once resident.
    wholeHeight:   u32
    demand:        f32 = UnseenDemand     // Log2 of the most screen pixels one texture unit covered in the last frame.
    coverage:      f32                    // Fraction of the screen its draws covered in the last frame, at most one.
    urgency:       f32 = UnseenDemand     // `need` its requests were last given priorities from.
    target:        u32                    // Finest level the plan keeps resident.
    dropTo:        u32                    // First level kept by the evictions of the current frame.
    residentBytes: u64                    // GPU bytes its textures hold.
    raisedFrame:   u64                    // Frame of its last raise: among equal priorities, the oldest drops first.
}

// Reads the images of a scene that the importer left in their files, and holds them until the
// renderer raises their resident levels (std.prism.024).
internal struct ImageStreaming
{
    activity:    maybe *ViewActivityLog
    loader:      Streaming.Loader
    source:      Streaming.FileSource
    images:      Array!{StreamedImage}     // Indexed like the scene images; `Idle` for the others.
    delivered:   Array!{Streaming.Request}
    sampled:     u64
    compression: TextureCompression
    changes:     u64
    cache:       maybe *Cook.Cache     // Where images without levels are cooked; null for none. Borrowed from the renderer.
    onDemand:    bool     // Whether an image missing from the cache is cooked, or read whole without cooking.
    vulkanBc7:   maybe *VulkanBc7Encoder
    evicted:     u64

    // Residency (imageresidency.swg), kept between frames to allocate nothing in a steady state.
    viewDemandOnly: bool                      // A view batch requests finer mips only for its measured demand.
    frame:          u64                       // Frames pumped since creation.
    residentBytes:  u64                       // GPU bytes the textures of every image hold.
    evictable:      u64                       // Of them, those of levels finer than their image's target.
    uses:           Array!{ImageUse}          // Streamed images each scene material reads, material by material.
    useFirst:       Array!{u32}               // First of `uses` of each scene material, then their count.
    texelScales:    Array!{[2] f32}           // Texture units per local unit of each primitive, by coordinate set.
    steps:          Array!{PlanStep}          // Finer levels the plan weighs.
    keys:           Array!{u64}               // Order of `steps`, or of the raises of a frame.
    raises:         Array!{PlannedRaise}      // Raises of the current frame.
    parts:          Array!{[..] const u8}     // Data of the levels `raises` gain, largest first per raise.
}

internal impl ImageStreaming
{
    // Bytes read first from a KTX2 file: its header, level index and metadata, most of the time.
    const HeadBytes = 64 * 1024_u64

    // Largest side of the levels read together as the tail of a texture.
    const TailSize = 128_u32

    // Priority added to the tails and the headers, above every finer level.
    const TailPriority = 1000_f32

    func create(features: DeviceFeatures, cache: maybe *Cook.Cache, onDemand: bool, vulkanBc7 = false)->*ImageStreaming
    {
        let result = Memory.new!{ImageStreaming}()
        result.cache       = cache
        result.onDemand    = onDemand
        result.source      = Streaming.FileSource.create()
        result.loader      = Streaming.Loader.create({maxReadsInFlight: 32})
        result.compression = features.preferredTextureCompression()
        if cache and vulkanBc7 and features.samplesFormat(.Bc7)
        {
            result.vulkanBc7 = Memory.new!{VulkanBc7Encoder}()
        }

        for format in TextureFormat where features.samplesFormat(format)
        {
            result.sampled |= 1_u64 << cast(u64, format)
        }

        return result
    }

    // Either order of destruction works: the source completes the reads it was given before its
    // threads stop, and the loader waits for the reads in flight.
    mtd opDrop()
    {
        .clear()

        // A cooking decode publishes to the cache until it ends.
        let loader = ref .loader
        Swag.helpUntil(func|loader|()->bool => loader.isIdle())
        Memory.delete(.vulkanBc7)
    }

    // Releases every request; the images stop where they are.
    mtd clear()
    {
        for ref image in .images
        {
            .stop(image)
            .loader.release(image.head)
            image.head = {}
            Memory.delete(image.pack)
        }

        .images.clear()
        .uses.clear()
        .useFirst.clear()
        .texelScales.clear()
        .changes       = 0
        .evicted       = 0
        .residentBytes = 0
        .evictable     = 0
    }

    // Releases the requests of the levels an image does not hold yet.
    mtd stop(image: *StreamedImage)
    {
        for request in image.requests
        {
            .loader.release(request)
        }

        image.requests.clear()
        .loader.release(image.whole)
        image.whole = {}
    }

    // Starts streaming `file` as image `index`.
    mtd add(index: u32, file: ImageFile, colorUse, dataUse, greenUse: bool)
    {
        if .images.count <= index
        {
            .images.resize(index + 1)
        }

        let image = ref .images[index]
        image.path     = file.path
        image.offset   = file.offset
        image.size     = file.size
        image.ktx2     = (file.ktx2 or Utf8.endsWith(file.path, ".ktx2", .Latin1NoCase)) and file.size > Pixel.Ktx2Levels.HeaderSize
        image.colorUse = colorUse
        image.dataUse  = dataUse
        image.greenUse = greenUse
        if not image.ktx2
        {
            let bc7    = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7))) != 0
            let srgb   = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7Srgb))) != 0
            let bc4    = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc4))) != 0
            var format = TextureFormat.Rgba8
            if bc4 and dataUse and not colorUse and not greenUse
            {
                format = .Bc4
            }
            else if bc7 and (srgb or not colorUse)
            {
                format = .Bc7
            }

            image.cook = TextureCook.create(.cache != null, format, linearLight: colorUse and not dataUse)
        }

        .begin(image)
    }

    // Requests what an image reads first: the start of a KTX2 file, or the whole of another.
    mtd begin(image: *StreamedImage)
    {
        if image.ktx2
        {
            image.stage = .Header
            .requestHead(image, Math.min(image.size, HeadBytes))
            return
        }

        .beginCooked(image)
    }

    mtd requestHead(image: *StreamedImage, size: u64)
    {
        .loader.release(image.head)
        image.head = .loader.request({source: ref .source, resource: image.path.toString(), offset: image.offset, size: size, priority: .headPriority(image)})
    }

    mtd requestWhole(image: *StreamedImage)
    {
        image.stage = .Whole
        var decode: func||(*Streaming.DecodeContext) fail = func(context: *Streaming.DecodeContext) fail
        {
            try decodeWhole(context)
        }

        if image.cook.enabled
        {
            // ImageStreaming waits for its decodes before releasing their shared encoder.
            let cook      = image.cook
            let streaming = me
            decode = func|cook, streaming|(context: *Streaming.DecodeContext) fail
            {
                let activity = streaming.activity
                let encoder  = cook.cpuKey.isEmpty() ? null : streaming.vulkanBc7
                reportViewActivity(activity, .Textures)
                reportViewCook(activity, .Textures, .Started)
                defer #fail reportViewCook(activity, .Textures, .Failed)
                defer #nofail reportViewCook(activity, .Textures, .Finished)
                try decodeCooked(context, cook, unwrap streaming.cache, encoder)
            }
        }

        image.whole = .loader.request({source: ref .source, resource: image.path.toString(), offset: image.offset, size: image.size, priority: .headPriority(image), decode: decode})
    }

    // Parses the header an image read, then requests its levels; reads more of the header when
    // the index or the metadata do not fit, and reads the whole file when it does not stream by
    // level.
    mtd readHeader(image: *StreamedImage)
    {
        if image.cook.enabled
        {
            if image.looking
            {
                .readLookup(image)
                return
            }

            .readCookedHeader(image)
            return
        }

        var levels: Pixel.Ktx2Levels
        let needed = parseHeader(.loader.data(image.head), image.size, ref levels)
        if needed == Swag.U64.Max
        {
            .loader.release(image.head)
            image.head = {}
            .requestWhole(image)
            return
        }

        if needed
        {
            .requestHead(image, needed)
            return
        }

        .startLevels(image, LevelIndex.fromKtx2(levels))
    }

    // Requests the levels of an image whose level index is read.
    mtd startLevels(image: *StreamedImage, levels: LevelIndex)
    {
        // The tail is every level no larger than `TailSize`, or the smallest level alone.
        image.tailFirst = levels.levelCount - 1
        for level in levels.levelCount
        {
            if Math.max(levels.levelWidth(level), levels.levelHeight(level)) <= TailSize
            {
                image.tailFirst = level
                break
            }
        }

        // Finer levels wait for the plan, made later in the same pump.
        image.headSize = .loader.data(image.head).count
        image.resident = levels.levelCount
        image.target   = image.tailFirst
        image.levels   = levels
        image.requests.resize(image.levels.levelCount)
        image.stage = .Levels
        .requestLevels(image)
    }

    // Parses the level index of a KTX2 file of `size` bytes from the start of the file in `data`.
    // Returns zero when `levels` holds it, the bytes of the start of the file to read when `data`
    // holds too few, and `Swag.U64.Max` when the file does not stream by level: it is not a 2D
    // KTX2 texture, or its levels do not lie smallest first, as KTX2 writers store them.
    func parseHeader(data: [..] const u8, size: u64, levels: *Pixel.Ktx2Levels)->u64
    {
        let needed = catch Pixel.Ktx2Levels.indexSize(data) { return Swag.U64.Max; }
        if needed > data.count
        {
            return needed <= size ? needed : Swag.U64.Max
        }

        deref levels = catch Pixel.Ktx2Levels.parse(data) { return Swag.U64.Max; }
        if levels.metadataSize > data.count
        {
            return levels.metadataSize <= size ? levels.metadataSize : Swag.U64.Max
        }

        for level in levels.levelCount
        {
            let range = levels.range(level)
            if range.offset + range.size > size or (level + 1 < levels.levelCount and levels.range(level + 1).offset >= range.offset)
            {
                return Swag.U64.Max
            }
        }

        return 0
    }

    // Requests every level down to its target that an image does not hold and has not requested:
    // the tail when it is not resident, then each finer level. Reads the header again when the
    // image released it.
    mtd requestLevels(image: *StreamedImage)
    {
        let tail    = image.resident == image.levels.levelCount and not image.requests[image.tailFirst].isValid()
        var missing = tail
        for level in image.target until image.tailFirst where level < image.resident and not image.requests[level].isValid()
        {
            missing = true
        }

        if not missing
        {
            return
        }

        if not image.head.isValid()
        {
            .requestHead(image, image.headSize)
        }

        var after: [1] Streaming.Request = [image.head]
        if tail
        {
            image.requests[image.tailFirst] = .requestRange(image, image.tailFirst, image.levels.levelCount - image.tailFirst, after)
        }

        for level in image.target until image.tailFirst where level < image.resident and not image.requests[level].isValid()
        {
            image.requests[level] = .requestRange(image, level, 1, after)
        }
    }

    // Requests `count` levels of an image from `first` down, read as one range.
    mtd requestRange(image: *StreamedImage, first, count: u32, after: [..] const Streaming.Request)->Streaming.Request
    {
        if image.pack
        {
            return .requestCookedRange(image, first, count, after)
        }

        let low    = image.levels.range(first + count - 1).offset
        let high   = image.levels.range(first).offset + image.levels.range(first).size
        let job    = LevelDecode{first, count, .sampled, .compression, image.colorUse, image.greenUse}
        let decode = func|job|(context: *Streaming.DecodeContext) fail
        {
            try decodeLevels(context, job)
        }

        return .loader.request({source: ref .source,
                                resource: image.path.toString(),
                                offset: image.offset + low,
                                size: high - low,
                                priority: .levelPriority(image, first, count),
                                after: after,
                                decode: decode})
    }

    // Urgency of the range of levels from `first`: the tails come first, then the finer levels of
    // every image by how much the screen needs them (see `need`), so a level the frame shows
    // magnified comes before one it shows minified, and the levels of an image the frame did not
    // draw come last.
    mtd const levelPriority(image: *const StreamedImage, first, count: u32)->f32
    {
        let side   = Math.max(image.levels.levelWidth(first), image.levels.levelHeight(first))
        let result = .need(image) - Math.log2(cast(f32, side))
        return first + count == image.levels.levelCount and first == image.tailFirst ? TailPriority + result : result
    }

    // Urgency of the header of an image, or of its whole file: with its tail.
    mtd const headPriority(image: *const StreamedImage)->f32 => TailPriority + .need(image)

    // Changes the priority of an image: zero stops its finer levels, a positive one resumes them.
    mtd setPriority(index: u32, priority: f32)
    {
        if index >= .images.count or .images[index].stage == .Idle
        {
            return
        }

        let image = ref .images[index]
        image.priority = priority
        switch image.stage
        {
        case .Header, .Levels, .Whole:
            if priority <= 0
            {
                .stop(image)
                image.stage = .Paused
                return
            }

            .refreshPriorities(image)

        case .Paused:
            if priority <= 0
            {
                return
            }

            if image.levels.levelCount
            {
                image.requests.resize(image.levels.levelCount)
                image.stage   = .Levels
                image.urgency = .need(image)
                .requestLevels(image)
            }
            else
            {
                .loader.release(image.head)
                image.head = {}
                .begin(image)
            }

        default:
            break
        }
    }

    mtd stats()->ImageStreamingStats
    {
        var result: #returntype
        for image in .images where image.stage != .Idle
        {
            result.images += 1
            if image.stage == .Complete or (image.levels.levelCount and image.resident < image.levels.levelCount)
            {
                result.drawable += 1
            }

            if image.stage == .Complete
            {
                result.complete += 1
            }

            if image.stage == .Failed
            {
                result.failed += 1
            }

            let settled = .isSettled(image)
            if settled
            {
                result.settled += 1
            }

            if image.demand != UnseenDemand
            {
                result.visible += 1
                if settled
                {
                    result.visibleSettled += 1
                }
            }
        }

        result.changes  = .changes
        result.evicted  = .evicted
        result.resident = .residentBytes
        result.loader   = .loader.stats()
        return result
    }
}

// Decodes a range of KTX2 levels, largest first, as GPU blocks the device samples when it can,
// as RGBA8 texels otherwise.
internal func decodeLevels(context: *Streaming.DecodeContext, job: LevelDecode) fail
{
    let metadata = context.dependency(0)
    let levels   = try Pixel.Ktx2Levels.parse(metadata)
    let base     = levels.range(job.first + job.count - 1).offset
    var head     = StreamedLevels{width: levels.levelWidth(job.first), height: levels.levelHeight(job.first), levels: job.count}
    context.output.resize(#sizeof(StreamedLevels))
    for i in job.count
    {
        let level = job.first + i
        let range = levels.range(level)
        if range.offset < base or range.offset - base + range.size > context.input.count
        {
            fail Errors.InvalidFormatError{"a KTX2 level lies outside the range read"}
        }

        let bytes  = Swag.makeSlice(context.input.buffer + (range.offset - base), range.size)
        let format = try appendLevel(ref context.output, levels, metadata, level, bytes, job)
        if i == 0
        {
            head.format = format
        }
        else if head.format != format
        {
            fail Errors.InvalidFormatError{"the KTX2 levels of one texture decode to different formats"}
        }
    }

    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
}

// Appends one level to `output` and returns its format: blocks of the transcode target or of
// the file where the device samples them as the image is read, RGBA8 otherwise. The rules are
// those of [[Prism.Renderer.upload]] for the blocks the importer keeps.
internal func appendLevel(output: *Array!{u8}, levels: Pixel.Ktx2Levels, metadata: [..] const u8, level: u32, bytes: [..] const u8, job: LevelDecode)->TextureFormat fail
{
    if job.compression != .None
    {
        var options: Pixel.DecodeOptions
        options.transcodeTarget = transcodeTargetOf(job.compression)
        var source:  Pixel.CompressedTextureSource
        var failure: Swag.Error
        catch
        {
            source = try levels.readCompressedLevel(metadata, level, bytes, options)
        } into failure
        if failure.isEmpty()
        {
            let format = blockFormatOf(source.format)
            let srgb   = format.srgbVariant() != format
            let usable = (job.sampled & (1_u64 << cast(u64, format))) != 0 and
                         (srgb or not job.colorUse) and
                         (format != .Bc4 or not job.greenUse)
            if usable and source.turnTopDown()
            {
                output.add(source.data())
                return format
            }
        }
    }

    let image  = try levels.decodeLevel(metadata, level, bytes)
    var pixels = image.convertedTo(.RGBA8)
    pixels.flip()
    output.add(pixels.pixels.toSlice())
    return .Rgba8
}

// Decodes a whole image file into RGBA8 texels, as [[Prism.Renderer.upload]] uploads a decoded
// image: the device builds its levels.
internal func decodeWhole(context: *Streaming.DecodeContext) fail
{
    let image  = try Pixel.Image.decode(context.input)
    var pixels = image.convertedTo(.RGBA8)
    pixels.flip()
    let head = StreamedLevels{TextureFormat.Rgba8, cast(u32, pixels.width), cast(u32, pixels.height), 0}
    context.output.resize(#sizeof(StreamedLevels))
    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
    context.output.add(pixels.pixels.toSlice())
}

// Returns the transcode target of universal textures for `compression`.
internal func transcodeTargetOf(compression: TextureCompression)->Pixel.CompressedTextureTarget
{
    switch compression
    {
    case .Bc7:     return .BC7
    case .Astc4x4: return .ASTC4x4
    default:       return .ETC2
    }
}

// Returns the device format of GPU blocks read by Pixel.
internal func blockFormatOf(format: Pixel.CompressedTextureFormat)->TextureFormat
{
    switch #complete format
    {
    case .BC1:          return .Bc1
    case .BC2:          return .Bc2
    case .BC3:          return .Bc3
    case .BC4:          return .Bc4
    case .BC5:          return .Bc5
    case .BC6HUnsigned: return .Bc6hUfloat
    case .BC6HSigned:   return .Bc6hSfloat
    case .BC7:          return .Bc7
    case .ASTC4x4:      return .Astc4x4
    case .ETC2RGB:      return .Etc2Rgb
    case .ETC2RGBA:     return .Etc2Rgba
    }
}

impl Renderer
{
    // Returns the counters of the images the renderer streams from their files.
    mtd imageStreamingStats()->ImageStreamingStats
    {
        if let streaming = .imageStreaming
        {
            return streaming.stats()
        }

        return {}
    }

    // Sets the bytes of streamed image levels the renderer writes to the GPU per frame, at most,
    // which bounds the time a frame spends on them: an image whose ready levels do not fit gains
    // them over the following frames. The first change of a frame is made whatever its size, so
    // that a budget of one byte raises one image by one step per frame. The default is 64 MiB.
    mtd setImageUploadBudget(bytes: u64)
    {
        .imageUploadBudget = bytes
    }

    // Changes how urgently image `image` of the uploaded scene streams in, among the images the
    // renderer streams: the default is one.
    //
    // Each frame ranks the levels of the streamed images by how magnified the screen shows them:
    // near, large images get their finer levels first, and images no draw reads come last. The
    // priority scales that measure: two streams the image as if the frame showed it twice as
    // large. Zero means the image is not needed: the reads of its finer levels are cancelled, the
    // levels it holds stay until the memory budget needs them
    // ([[Prism.Renderer.setImageMemoryBudget]]), and a positive priority resumes them. Does
    // nothing for an image the renderer does not stream.
    mtd setImagePriority(image: u32, priority: f32)
    {
        if let streaming = .imageStreaming
        {
            streaming.setPriority(image, priority)
        }
    }
}

internal impl Renderer
{
    // Gives each image the importer left in its file a one-texel neutral texture, then starts
    // streaming it: called by `upload` before the materials are built, so that they read the
    // texture from the start and never change their shader key.
    mtd startStreaming(scene: *const Scene, colorUse, dataUse, greenUse: [..] const bool) fail
    {
        for file, index in scene.imageFiles where not file.path.isEmpty() and (colorUse[index] or dataUse[index])
        {
            if not .imageStreaming
            {
                .imageStreaming = ImageStreaming.create(.device.features(), .cooking.textures ? .cookCache : null, .cooking.onDemand, .cooking.vulkanBc7)
                .imageStreaming.activity = .activity
            }

            for pass in 2
            {
                let color = pass == 0
                if (color and not colorUse[index]) or (not color and not dataUse[index])
                {
                    continue
                }

                let neutral = neutralTexel(scene, cast(u32, index), color)
                let texture = try .device.createTexture({width: 1, height: 1, format: color ? .Rgba8Srgb : .Rgba8}, neutral)
                let entry   = try .device.createTextureDescriptor(texture)
                if color
                {
                    .colorTextures[index] = texture
                    .colorEntries[index]  = entry
                }
                else
                {
                    .dataTextures[index] = texture
                    .dataEntries[index]  = entry
                }
            }

            .imageStreaming.add(cast(u32, index), file, colorUse[index], dataUse[index], greenUse[index])
        }

        if .imageStreaming
        {
            .imageStreaming.describeScene(scene)
        }
    }

    // Advances the images the renderer streams, at the start of a frame. Parses the headers that
    // arrived, plans the levels each image keeps within the memory budget from the demand the
    // previous frame measured, requests the levels the plan wants and cancels the others, then
    // changes the resident levels: the images whose next levels are ready gain them in one change
    // each, the most urgent first, within the upload budget of the frame, once the levels beyond
    // their plan that other images hold made room for them where the memory budget asks for it.
    mtd pumpImages() fail
    {
        let streaming = .imageStreaming
        if not streaming
        {
            return
        }

        streaming.frame += 1
        streaming.delivered.clear()
        streaming.loader.pump(ref streaming.delivered)

        // Headers and whole files: neither waits for the plan.
        var spent = 0_u64
        for index in streaming.images.count
        {
            let image = ref streaming.images[index]
            switch image.stage
            {
            case .Header:
                switch streaming.loader.state(image.head)
                {
                case .Ready: streaming.readHeader(image)
                case .Failed, .Released: streaming.headerFailed(image)
                default:     break
                }

            case .Whole:
                switch streaming.loader.state(image.whole)
                {
                case .Ready:
                    var parts: [1] [..] const u8 = [streaming.loader.data(image.whole)]
                    if not spent or spent + parts[0].count <= .imageUploadBudget
                    {
                        try .raiseResidency(cast(u32, index), image, parts)
                        spent += parts[0].count
                        streaming.stop(image)
                        image.stage = .Complete
                        streaming.account(image)
                        streaming.changes += 1
                    }

                case .Failed, .Released:
                    streaming.stop(image)
                    image.stage = .Failed

                default:
                    break
                }

            default:
                break
            }
        }

        streaming.plan(.imageMemoryBudget)
        for ref image in streaming.images
        {
            switch image.stage
            {
            case .Levels:         streaming.updateRequests(image)
            case .Header, .Whole: streaming.followDemand(image)
            default:              break
            }
        }

        let needed = streaming.planRaises(.imageUploadBudget, .imageMemoryBudget, spent)
        try .dropLevels(streaming, needed)
        for raise in streaming.raises
        {
            try .raiseLevels(streaming, raise)
        }

        // An image that waits for no level lets its header go; a later level reads it again.
        for ref image in streaming.images where image.stage != .Header and image.head.isValid() and not streaming.isLoading(image)
        {
            streaming.loader.release(image.head)
            image.head = {}
        }

        if .rayScene.uploaded
        {
            try .rayScene.writeMaterials(.device)
        }
    }

    // Raises the resident levels of a streamed KTX2 image as `raise` plans: to its tail, then to
    // each finer level ready in a row, down to its target.
    mtd raiseLevels(streaming: *ImageStreaming, raise: PlannedRaise) fail
    {
        let image = ref streaming.images[raise.image]
        let parts = Swag.makeSlice(streaming.parts.buffer + raise.partFirst, raise.partCount)
        try .raiseResidency(raise.image, image, parts)
        for level in raise.first until image.levels.levelCount where image.requests[level].isValid()
        {
            streaming.loader.release(image.requests[level])
            image.requests[level] = {}
        }

        image.resident    = raise.first
        image.raisedFrame = streaming.frame
        streaming.account(image)
        streaming.changes += 1
        if raise.first == 0
        {
            streaming.stop(image)
            streaming.loader.release(image.head)
            image.head  = {}
            image.stage = .Complete
        }
    }

    // Replaces the textures of an image by ones that hold the levels `parts` deliver, largest
    // first, then the levels they held: the materials and the traced scene read the new textures
    // from the next frame on, and the old ones are destroyed once no frame reads them. Records
    // the format of the levels, and the size of an image read whole.
    mtd raiseResidency(index: u32, image: *StreamedImage, parts: [..] [..] const u8) fail
    {
        var heads: Array!{StreamedLevels}
        var delivered = 0_u32
        for part in parts
        {
            if part.count < #sizeof(StreamedLevels)
            {
                fail Errors.InvalidFormatError{"a streamed image delivered no levels"}
            }

            var head: StreamedLevels
            Memory.copy(ref head, part.buffer, #sizeof(StreamedLevels))
            if heads.count and head.format != heads[0].format
            {
                fail Errors.InvalidFormatError{"the levels of a streamed image decoded to different formats"}
            }

            heads.add(head)
            delivered += head.levels
        }

        let top = heads[0]
        image.format      = top.format
        image.formatKnown = true
        if not image.levels.levelCount
        {
            // Its full chain, built by the device or delivered whole by a cook.
            image.wholeWidth  = top.width
            image.wholeHeight = top.height
        }

        for pass in 2
        {
            let color = pass == 0
            if (color and not image.colorUse) or (not color and not image.dataUse)
            {
                continue
            }

            let format = color ? top.format.srgbVariant() : top.format
            let old    = color ? .colorTextures[index] : .dataTextures[index]
            var texture: TextureHandle
            if not top.levels
            {
                let payload = Swag.makeSlice(parts[0].buffer + #sizeof(StreamedLevels), parts[0].count - #sizeof(StreamedLevels))
                texture = try .device.createTexture({width: top.width, height: top.height, format: format}, payload)
            }
            else
            {
                // The new texture holds the delivered levels, then those the old one held.
                let held = image.resident < image.levels.levelCount ? image.levels.levelCount - image.resident : 0
                texture = try .device.createTexture({width: top.width, height: top.height, format: format, levels: delivered + held}, [])
                defer #fail .device.destroyTexture(texture)
                var level = 0_u32
                for part, i in parts
                {
                    let head   = heads[i]
                    var offset = cast(u64, #sizeof(StreamedLevels))
                    for local in head.levels
                    {
                        let size = format.byteCount(Math.max(head.width >> local, 1), Math.max(head.height >> local, 1))
                        if offset + size > part.count or Math.max(top.width >> level, 1) != Math.max(head.width >> local, 1)
                        {
                            fail Errors.InvalidFormatError{"a streamed image delivered levels that do not match its texture"}
                        }

                        try .device.writeTexture({texture, level, 0, 0}, Swag.makeSlice(part.buffer + offset, size))
                        offset += size
                        level  += 1
                    }
                }

                if held
                {
                    try .device.copyTextureLevels(old, 0, texture, delivered, held)
                }
            }

            defer #fail .device.destroyTexture(texture)
            let entry = try .device.createTextureDescriptor(texture)
            try .swapTexture(index, color, texture, entry)
        }
    }

    // Makes every material that reads the color or data texture of image `index` read `texture`
    // through `entry` instead, then destroys the old texture and its entry.
    mtd swapTexture(index: u32, color: bool, texture: TextureHandle, entry: Descriptor) fail
    {
        let old      = color ? .colorTextures[index] : .dataTextures[index]
        let oldEntry = color ? .colorEntries[index] : .dataEntries[index]
        if color
        {
            .colorTextures[index] = texture
            .colorEntries[index]  = entry
        }
        else
        {
            .dataTextures[index] = texture
            .dataEntries[index]  = entry
        }

        // Each frame reads the material table written in queue order: frames already recorded
        // keep the old entry, which is destroyed once they complete.
        for material in .materials.count
        {
            let gpu = ref .materials[material]
            for slot in TextureSlotCount where gpu.textures[slot].id == old.id
            {
                gpu.textures[slot]     = texture
                gpu.maps[slot].texture = entry.index
                .materialTable[material].maps[slot].texture = entry.index
                .materialsDirty.mark(material)
            }
        }

        if .rayScene.uploaded
        {
            try .rayScene.retexture(.device, old, texture)
        }

        .device.destroyDescriptor(oldEntry)
        .device.destroyTexture(old)
    }
}

// Returns the texel that stands for image `image` until its levels are resident: what a material
// reads where it has no texture. Black for an image only emissive slots read as color, the flat
// normal for one normal slots read as data, white otherwise.
private func neutralTexel(scene: *const Scene, image: u32, color: bool)->[..] const u8
{
    const White:  [4] u8 = [255, 255, 255, 255]
    const Black:  [4] u8 = [0, 0, 0, 255]
    const Normal: [4] u8 = [128, 128, 255, 255]
    var special = false
    var other   = false
    for material in scene.materials
    {
        for reference, slot in material.textures where scene.imageOf(reference) == image
        {
            let textureSlot = slot
            if color and textureSlot == cast(u64, TextureSlot.Emissive)
            {
                special = true
            }
            else if not color and (textureSlot == cast(u64, TextureSlot.Normal) or textureSlot == cast(u64, TextureSlot.ClearcoatNormal))
            {
                special = true
            }
            else if isColorSlot(textureSlot) == color
            {
                other = true
            }
        }
    }

    if special and not other
    {
        return color ? Black : Normal
    }

    return White
}
