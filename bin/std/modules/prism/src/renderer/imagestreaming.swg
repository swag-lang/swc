#global public

using Core, Core.Math

// Counters of the images a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferImageFiles]]).
struct ImageStreamingStats
{
    public
    {
        images:   u32                       // Images the renderer streams.
        drawable: u32                       // Of them, those with levels read from their file on the GPU.
        complete: u32                       // Those with every level on the GPU.
        failed:   u32                       // Those that stopped on an error; their resident levels stay.
        changes:  u64                       // Changes of resident levels since the upload.
        loader:   Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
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
    first:       u32                      // Largest level of the range.
    count:       u32                      // Levels of the range, down to the smallest.
    sampled:     u64                      // Bit of each texture format the device samples.
    compression: TextureCompression       // Block format universal textures are transcoded to.
    colorUse:    bool                     // Whether a material reads the image as color.
    greenUse:    bool                     // Whether a material reads more than its red channel.
}

// Head of the data a decode delivers, followed by the levels, largest first, as the device
// writes them.
internal struct StreamedLevels
{
    format: TextureFormat     // Format of the levels: linear, the sRGB variant is chosen at upload.
    width:  u32               // Width of the largest level.
    height: u32               // Height of the largest level.
    levels: u32               // Levels held; zero for one image whose chain the device builds.
}

// Where the levels of a streamed texture lie in what it is read from, largest first: a KTX2
// file, or the texture resource of a cooked pack.
internal struct LevelIndex
{
    width:      u32     // Width of level zero, in texels.
    height:     u32     // Height of level zero, in texels.
    levelCount: u32
    ranges:     Array!{Pixel.Ktx2LevelRange}
}

internal impl LevelIndex
{
    func fromKtx2(levels: Pixel.Ktx2Levels)->LevelIndex
    {
        var result = LevelIndex{levels.width, levels.height, levels.levelCount}
        for level in levels.levelCount
        {
            result.ranges.add(levels.range(level))
        }

        return result
    }

    mtd const range(level: u32)->Pixel.Ktx2LevelRange => .ranges[level]
    mtd const levelWidth(level: u32)->u32 => Math.max(.width >> level, 1)
    mtd const levelHeight(level: u32)->u32 => Math.max(.height >> level, 1)
}

// One image of the scene the renderer streams.
internal struct StreamedImage
{
    path:      String
    size:      u64                            // Bytes of the file.
    priority:  f32 = 1
    stage:     StreamedStage
    colorUse:  bool
    dataUse:   bool
    greenUse:  bool
    head:      Streaming.Request              // Header, level index and metadata, held while levels load.
    whole:     Streaming.Request              // The whole file, for images that do not stream by level.
    levels:    LevelIndex                     // Level index, once the header is read.
    tailFirst: u32                            // Largest level of the tail, read as one request.
    resident:  u32                            // First resident level; `levels.levelCount` before the tail.
    requests:  Array!{Streaming.Request}      // Request of each level not yet resident; the tail's at `tailFirst`.
    cook:      TextureCook                    // How an image without levels is cooked; no path for a KTX2 file.
    pack:      maybe *Streaming.PackSource    // The cooked pack its levels are read from.
}

// Reads the images of a scene that the importer left in their files, and holds them until the
// renderer raises their resident levels (std.prism.024).
internal struct ImageStreaming
{
    loader:      Streaming.Loader
    source:      Streaming.FileSource
    images:      Array!{StreamedImage}       // Indexed like the scene images; `Idle` for the others.
    delivered:   Array!{Streaming.Request}
    sampled:     u64
    compression: TextureCompression
    changes:     u64
    directory:   String                      // Where images without levels are cooked; empty for none.
}

internal impl ImageStreaming
{
    // Bytes read first from a KTX2 file: its header, level index and metadata, most of the time.
    const HeadBytes = 64 * 1024_u64

    // Largest side of the levels read together as the tail of a texture.
    const TailSize = 128_u32

    // Priority added to the tails and the headers, above every finer level.
    const TailPriority = 32_f32

    func create(features: DeviceFeatures, directory: string)->*ImageStreaming
    {
        let result = Memory.new!{ImageStreaming}()
        result.directory = String.from(directory)
        result.source = Streaming.FileSource.create(2)
        result.loader = Streaming.Loader.create({maxReadsInFlight: 32})
        result.compression = features.preferredTextureCompression()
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

        // A cooking decode reads the directory until it ends.
        let loader = ref .loader
        Swag.helpUntil(func|loader|()->bool => loader.isIdle())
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
        .changes = 0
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
        image.size     = file.size
        image.colorUse = colorUse
        image.dataUse  = dataUse
        image.greenUse = greenUse
        if not isKtx2(image)
        {
            let bc7    = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7))) != 0
            let srgb   = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7Srgb))) != 0
            image.cook = TextureCook.create(.directory.count != 0, file, bc7 and (srgb or not colorUse), colorUse, dataUse)
        }

        .begin(image)
    }

    // Requests what an image reads first: the start of a KTX2 file, or the whole of another.
    mtd begin(image: *StreamedImage)
    {
        if isKtx2(image)
        {
            image.stage = .Header
            .requestHead(image, Math.min(image.size, HeadBytes))
            return
        }

        .beginCooked(image)
    }

    func isKtx2(image: *const StreamedImage)->bool => Utf8.endsWith(image.path, ".ktx2", .Latin1NoCase) and image.size > Pixel.Ktx2Levels.HeaderSize

    mtd requestHead(image: *StreamedImage, size: u64)
    {
        .loader.release(image.head)
        image.head = .loader.request({source: ref .source, resource: image.path.toString(), size: size, priority: image.priority + TailPriority})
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
            // The directory lives in the streaming state, which waits for every decode.
            let cook      = image.cook
            let directory = ref .directory
            decode = func|cook, directory|(context: *Streaming.DecodeContext) fail
            {
                try decodeCooked(context, cook, directory.toString())
            }
        }

        image.whole = .loader.request({source: ref .source, resource: image.path.toString(), size: image.size, priority: image.priority + TailPriority, decode: decode})
    }

    // Parses the header an image read, then requests its levels; reads more of the header when
    // the index or the metadata do not fit, and reads the whole file when it does not stream by
    // level.
    mtd readHeader(image: *StreamedImage)
    {
        if image.cook.enabled
        {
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

        image.resident = levels.levelCount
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

    // Requests every level an image does not hold and has not requested: the tail when it is not
    // resident, then each finer level.
    mtd requestLevels(image: *StreamedImage)
    {
        var after: [1] Streaming.Request = [image.head]
        if image.resident == image.levels.levelCount and not image.requests[image.tailFirst].isValid()
        {
            image.requests[image.tailFirst] = .requestRange(image, image.tailFirst, image.levels.levelCount - image.tailFirst, after)
        }

        for level in image.tailFirst where level < image.resident and not image.requests[level].isValid()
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

        let low  = image.levels.range(first + count - 1).offset
        let high = image.levels.range(first).offset + image.levels.range(first).size
        let job  = LevelDecode{first, count, .sampled, .compression, image.colorUse, image.greenUse}
        let decode = func|job|(context: *Streaming.DecodeContext) fail
        {
            try decodeLevels(context, job)
        }

        return .loader.request({source: ref .source,
                                resource: image.path.toString(),
                                offset: low,
                                size: high - low,
                                priority: .levelPriority(image, first, count),
                                after: after,
                                decode: decode})
    }

    // Urgency of the range of levels from `first`: the tails come first, then the finer levels
    // of every image by size, smallest first, each image's priority breaking ties.
    mtd const levelPriority(image: *const StreamedImage, first, count: u32)->f32
    {
        if first + count == image.levels.levelCount and first == image.tailFirst
        {
            return image.priority + TailPriority
        }

        var size  = Math.max(image.levels.levelWidth(first), image.levels.levelHeight(first))
        var steps = 0_u32
        while size > 1
        {
            size >>= 1
            steps += 1
        }

        return image.priority + cast(f32, TailPriority - steps)
    }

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

            if image.stage == .Levels
            {
                for request, level in image.requests where request.isValid()
                {
                    let count = level == image.tailFirst and image.resident == image.levels.levelCount ? image.levels.levelCount - image.tailFirst : 1
                    .loader.setPriority(request, .levelPriority(image, cast(u32, level), count))
                }
            }

        case .Paused:
            if priority <= 0
            {
                return
            }

            if image.levels.levelCount
            {
                image.requests.resize(image.levels.levelCount)
                image.stage = .Levels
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
        }

        result.changes = .changes
        result.loader  = .loader.stats()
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
        var source: Pixel.CompressedTextureSource
        var failure: Swag.Error
        catch
        {
            source = try levels.readCompressedLevel(metadata, level, bytes, options)
        } into failure
        if failure.isEmpty()
        {
            let format = blockFormatOf(source.format)
            let srgb   = format.srgbVariant() != format
            let usable = (job.sampled & (1_u64 << cast(u64, format))) != 0 and (srgb or not job.colorUse) and (format != .Bc4 or not job.greenUse)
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
    // Zero means the image is not needed: the reads of its finer levels are cancelled and the
    // levels it holds stay. A positive priority resumes them. Does nothing for an image the
    // renderer does not stream.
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
                .imageStreaming = ImageStreaming.create(.device.features(), .baker.cache.directory)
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
    }

    // Advances the images the renderer streams, at the start of a frame: each image whose next
    // levels are ready gains them in one change, within the upload budget of the frame.
    mtd pumpImages() fail
    {
        let streaming = .imageStreaming
        if not streaming
        {
            return
        }

        streaming.delivered.clear()
        streaming.loader.pump(ref streaming.delivered)
        var spent = 0_u64
        for index in streaming.images.count
        {
            let image = ref streaming.images[index]
            switch image.stage
            {
            case .Header:
                switch streaming.loader.state(image.head)
                {
                case .Ready:
                    streaming.readHeader(image)
                case .Failed, .Released:
                    streaming.headerFailed(image)
                default:
                    break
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
                        streaming.changes += 1
                    }
                case .Failed, .Released:
                    streaming.stop(image)
                    image.stage = .Failed
                default:
                    break
                }

            case .Levels:
                try .raiseLevels(streaming, cast(u32, index), image, ref spent)

            default:
                break
            }
        }
    }

    // Raises the resident levels of a streamed KTX2 image in one change: to its tail, then to each
    // finer level ready in a row, while the bytes written this frame, `spent`, stay within the
    // budget. The first change of a frame is made whatever its size.
    mtd raiseLevels(streaming: *ImageStreaming, index: u32, image: *StreamedImage, spent: *u64) fail
    {
        // The parts are the data of each request raised, smallest level first.
        var parts:  Array!{[..] const u8}
        var bytes   = 0_u64
        var first   = image.resident
        while first > 0
        {
            let next  = first == image.levels.levelCount ? image.tailFirst : first - 1
            let state = streaming.loader.state(image.requests[next])
            if state == .Failed or state == .Released
            {
                // The levels ready before the failure still go up; the image stops there.
                if parts.isEmpty()
                {
                    streaming.levelsFailed(image)
                    return
                }

                break
            }

            if state != .Ready
            {
                break
            }

            let data = streaming.loader.data(image.requests[next])
            if deref spent + bytes + data.count > .imageUploadBudget and (deref spent or parts.count)
            {
                break
            }

            parts.add(data)
            bytes += data.count
            first = next
        }

        if parts.isEmpty()
        {
            return
        }

        // Largest level first, as the texture holds them.
        for i in parts.count / 2
        {
            let swap = parts[i]
            parts[i] = parts[parts.count - 1 - i]
            parts[parts.count - 1 - i] = swap
        }

        try .raiseResidency(index, image, parts.toSlice())
        deref spent += bytes
        for level in first until image.levels.levelCount where image.requests[level].isValid()
        {
            streaming.loader.release(image.requests[level])
            image.requests[level] = {}
        }

        image.resident = first
        streaming.changes += 1
        if first == 0
        {
            streaming.stop(image)
            streaming.loader.release(image.head)
            image.head  = {}
            image.stage = .Complete
        }
    }

    // Replaces the textures of an image by ones that hold the levels `parts` deliver, largest
    // first, then the levels they held: the materials and the traced scene read the new textures
    // from the next frame on, and the old ones are destroyed once no frame reads them.
    mtd raiseResidency(index: u32, image: *const StreamedImage, parts: [..] [..] const u8) fail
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
                        level += 1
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
                .materialsChanged = true
            }
        }

        if .rayScene.uploaded
        {
            try .rayScene.retexture(.device, old, texture)
            .pathTracer.restart()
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
