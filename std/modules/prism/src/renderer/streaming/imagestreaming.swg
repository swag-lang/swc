#global public

using Core, Core.Math, Swag

// Counters of the images a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferImageFiles]]).
struct ImageStreamingStats
{
    public
    {
        images:            u32     // Images the renderer streams.
        active:            u32     // Images currently allowed to load and reside.
        drawable:          u32     // Of them, those with levels read from their file on the GPU.
        complete:          u32     // Those with every level on the GPU.
        failed:            u32     // Those that stopped on an error; their resident levels stay.
        settled:           u32     // Those that hold every level the memory budget gives them.
        visible:           u32     // Those the last frame drew.
        visibleSettled:    u32     // Those the last frame drew that are settled.
        visibleMissing:    u32     // Visible images with no drawable level.
        visibleFailed:     u32     // Of those, images that could not be loaded.
        visibleCoarse:     u32     // Visible drawable images that need a finer mip for filtering before applying the memory budget.
        waitingCook:       u32     // Visible images waiting for CPU memory to cook their full chain.
        changes:           u64     // Changes of resident levels since the upload: raises and drops.
        evicted:           u64     // Levels dropped since the upload to stay within the memory budget.
        resident:          u64     // Bytes of GPU memory the textures of the streamed images hold.
        tailBytes:         u64     // Bytes of the active mip tails, in their selected delivery formats, in the last plan.
        minimumResidentBytes: u64  // Bytes reserved for tails and whole images in the last plan, before device alignment.
        budgetDeficit:     u64     // Bytes by which the last plan's minimum exceeds the current image budget.
        mappedUploadBytes: u64     // Bytes of prepared levels uploaded from mapped reads since the scene upload.
        bc1:               u32     // Streamed images resident as BC1.
        bc5:               u32     // Streamed images resident as BC5.
        bc7:               u32     // Streamed images resident as BC7.
        loader:            Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
    }
}

// How the scene's materials use one source image.
internal struct ImageUsage
{
    color:     bool
    data:      bool
    nonRed:    bool
    alpha:     bool     // A color read can contribute to surface coverage.
    nonNormal: bool     // A data read needs something other than a tangent-space normal.
    varyingMask: bool    // Some use needs opacity as authored or multiplies it by a spatial mask.
    linearMask:  bool    // Some mask use blends texels within reduced levels.
    pointMipBlendMask: bool // Some mask use blends reduced levels with nearest texels.
    maskCutoffs: MaskCutoffs
}

internal impl ImageUsage
{
    mtd noteMask(cutoff: u32, animated = false)
    {
        if animated
        {
            .maskCutoffs = MaskCutoffs.all()
        }
        else if cutoff
        {
            .maskCutoffs.add(cutoff)
        }
        else
        {
            .varyingMask = true
        }
    }

    mtd const cookMaskCutoffs()->MaskCutoffs
    {
        var result = .color and not .data and not .varyingMask ? .maskCutoffs : MaskCutoffs{}
        result.pointMipBlend = .pointMipBlendMask and not .linearMask and not result.isEmpty()
        return result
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
    WaitingCook  // A temporary tail, if available, remains drawable until the next admission.
    Dormant      // The engine released its loads and resident levels.
    Complete     // Every level is resident.
    Failed       // It could not be read or decoded: what is resident stays.
}

internal enum ImageReadPhase
{
    All
    Tails
    Detail
}

// What the decode of a range of KTX2 levels reads from the request parameters.
internal struct LevelDecode
{
    first:       u32                    // Largest level of the range.
    count:       u32                    // Levels of the range, down to the smallest.
    format:      TextureFormat          // Representation selected for the whole chain.
    compression: TextureCompression    // Block format universal textures are transcoded to.
    options:      Pixel.DecodeOptions     // Limits inherited from the import.
    decodeBudget: u64 = Cook.DefaultMemoryBudget
}

// Head of the data a decode delivers, followed by the levels, largest first, as the device
// writes them.
internal struct StreamedLevels
{
    format:  TextureFormat     // Format of the levels: linear, the sRGB variant is chosen at upload.
    width:   u32      // Width of the largest level.
    height:  u32      // Height of the largest level.
    levels:  u32      // Levels held; zero for one image whose chain the device builds.
    normalZ: bool     // Each BC5 level is followed by the BC4 plane of its filtered Z.
    colorFirst: u32 = Swag.U32.Max     // First local level followed by a distinct color mip.
    sourceFirst: u32                   // Original mip of a freshly cooked tail awaiting its pack.
    retryBytes: u64                    // Memory to retry a deferred cook, zero for a final delivery.
}

// A packed range shares source level zero between both roles. Reduced mips have a color payload.
internal func colorMipFirst(splitColor: bool, rangeFirst: u32)->u32
    => splitColor ? (rangeFirst == 0 ? 1_u32 : 0_u32) : Swag.U32.Max

// One texture and its descriptor, staged before replacing an image's current copies.
internal struct ImageReplacement
{
    texture: TextureHandle
    entry:   Descriptor
    normalZ: NormalZBinding
}

// The neutral texel an image reads before its first level is resident.
internal enum TexturePlaceholder: u32
{
    ColorWhite
    ColorBlack
    DataWhite
    DataNormal
    DataClear
}

// Packs an image publication revision without requiring 64-bit shader arithmetic.
internal func imagePublicationWords(revision: u64)->Shading.U32x2
    => [cast(u32, revision & 0xFFFF_FFFF_u64), cast(u32, revision >> 32)]

// Where the levels of a streamed texture lie in what it is read from, largest first: a KTX2
// file, or the texture resource of a cooked pack.
internal struct LevelIndex
{
    width:      u32     // Width of level zero, in texels.
    height:     u32     // Height of level zero, in texels.
    levelCount: u32
    format:     TextureFormat = .Rgba8    // Delivery format selected for the whole chain.
    normalZ:    bool     // The stored mip payload includes a BC4 plane of Z.
    ranges:     Array!{Pixel.Ktx2LevelRange}
}

internal impl LevelIndex
{
    func fromKtx2(levels: Pixel.Ktx2Levels, format: TextureFormat)->LevelIndex
    {
        var result = LevelIndex{levels.width, levels.height, levels.levelCount, format}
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

// The second GPU plane and its descriptor for a cooked BC5 normal.
internal struct NormalZBinding
{
    texture: TextureHandle
    entry:   Descriptor
}

internal enum TextureMip0State
{
    Idle
    Lookup
    Missing
    Rebuild
}

// One image of the scene the renderer streams.
internal struct StreamedImage
{
    profileName:  String
    path:         String
    backing:      maybe Streaming.ISource     // Mounted world pack, when the range is in its GLB.
    offset:       u64     // Offset of the encoded image within the file.
    size:         u64     // Bytes of the file.
    ktx2:         bool
    decodedImage: bool     // Temporary cook of an authored image, not a reloadable file stream.
    decodedReady: bool     // Its authored image was published as fixed scene storage.
    pendingImage: maybe *DecodedImageCook     // Source retained while cook memory is unavailable.
    priority:     f32 = 1     // Priority the caller gave, one by default; zero pauses.
    stage:        StreamedStage
    opacityUse:   bool     // A dedicated mask determines which surfaces are visible behind this one.
    colorUse:     bool
    dataUse:      bool
    greenUse:     bool
    placeholders: [2] TexturePlaceholder           // Neutral color and data textures shared by the renderer.
    lookupRead:   Streaming.Request                // Digest request that may hold verified source bytes.
    lookupBytes:  u64
    head:         Streaming.Request                // Header, level index and metadata, held while levels load.
    headSize:     u64                              // Bytes of the file the level decodes read, to read them again.
    whole:        Streaming.Request                // The whole file, for images that do not stream by level.
    retriedRead:  bool                             // The current whole load already retried a source failure.
    readFailures: u32                              // Failed reads of levels since `failedLevel` last arrived.
    failedLevel:  u32                              // First level of the last range whose read failed.
    readRetry:    u64                              // Frame before which no level is read after a failure.
    levels:       LevelIndex                       // Level index, once the header is read.
    tailFirst:    u32                              // Largest level of the tail, read as one request.
    resident:     u32                              // First resident level; `levels.levelCount` before the tail.
    recovering:   bool                             // Whether it is paused but reads its tail again, which a refused allocation took.
    requests:     Array!{Streaming.Request}        // Request of each level not yet resident; the tail's at `tailFirst`.
    mapped:       Array!{maybe *MappedUpload}       // Buffers of the live requests that read directly into upload memory.
    cook:         TextureCook                      // How an image without levels is cooked; disabled for a KTX2 file.
    cookPath:     String                           // File of its cooked pack, once a lookup found it.
    cookFile:     File.FileInfo                    // What the file at `cookPath` was when its header was requested.
    localCook:    bool                             // The cooked pack is read from the local cache.
    looking:      bool                             // Whether `head` is the lookup of its cooked pack.
    packFormat:   TextureFormat                    // Format recorded in the validated pack descriptor.
    pack:         maybe *Streaming.Pack.Source     // The cooked pack its levels are read from.
    mip0Pack:     maybe *Streaming.Pack.Source     // The optional source for level zero of a cooked chain.
    mip0Request:  Streaming.Request                // Lookup or repair of the optional pack.
    mip0State:    TextureMip0State
    mip0Retried:  bool                             // Repairs happen at most once per activation.
    repairing:   bool                             // A failed range read is being repaired or its new pack mounted.
    repairPublication: Cook.Publication            // The repaired chain's write can outlive decoded upload data.
    retryBytes: u64                         // Next workspace needed before reading the source again.
    publishedTail: u32                             // First mip held while reopening the new pack.
    repairRequest:     Streaming.Request           // Lookup and verified index of that publication.

    // Residency within the memory budget (imageresidency.swg).
    format:         TextureFormat     // Format of the resident levels, linear; meaningful once `formatKnown`.
    formatKnown:    bool
    normalZ:        NormalZBinding
    preparation:    maybe *Gpu.VulkanImagePreparation
    preparingFirst: u32
    preparingFrom:  u32
    preparingDrop:  bool
    preparingFrame: u64
    baseUploadRetryFrame: u64  // Next attempt for a missing base that could not allocate.
    transfer:       ImageTransfer
    wholeWidth:     u32     // Size of an image read whole, once resident.
    wholeHeight:    u32
    demand:         f32 = UnseenDemand     // Log2 of the most screen pixels one texture unit covered in the last frame.
    coverage:       f32                    // Fraction of the screen its draws covered in the last frame, at most one.
    urgency:        f32 = UnseenDemand     // `need` its requests were last given priorities from.
    target:         u32                    // Finest level the plan keeps resident.
    dropTo:         u32                    // First level kept by the evictions of the current frame.
    handoffRefs:    u32                    // Hidden cells waiting for the first drawable data.
    residentBytes:  u64                    // GPU bytes its textures hold.
    residentWhole:  bool                   // Whether its last accounting counted the whole chain as fixed.
    raisedFrame:    u64                    // Frame of its last raise: among equal priorities, the oldest drops first.
}

internal impl StreamedImage
{
    mtd const hasMip0Work()->bool => .mip0State != .Idle and (.mip0State != .Missing or .resident < .levels.levelCount)
}

// Reads the images of a scene that the importer left in their files, and holds them until the
// renderer raises their resident levels (std.prism.024).
internal struct ImageStreaming
{
    activity:     maybe *ViewActivityLog
    cookGeneration: u64
    loader:       Streaming.Loader
    localFiles:   Streaming.FileSource
    late source:  *Streaming.FileSource
    retiredPacks: Array!{*Streaming.Pack.Source}     // Kept through reads awaiting source submission.
    decoders:     Array!{*ImageDecoder}             // Source decoders the decodes borrow, freed with the streaming.
    lookupBytes:  u64                              // Upper bound on file bytes held by pending lookups.
    images:       Array!{StreamedImage}     // Indexed like the scene images; `Idle` for the others.
    active:       StreamingIndices
    imageCount:   u32
    planner:      maybe *ImagePlanner
    delivered:    Array!{Streaming.Request}
    sampled:      u64
    compression:  TextureCompression
    changes:      u64
    cache:        maybe *Cook.Cache     // Where images without levels are cooked; null for none. Borrowed from the renderer.
    decodeBudget: u64
    onDemand:     bool     // Whether an image missing from the cache is cooked, or read whole without cooking.
    cookDevice:    maybe *TextureCookDevice
    evicted:      u64

    // Residency (imageresidency.swg), kept between frames to allocate nothing in a steady state.
    maxSamplerAnisotropy: f32 = 1                   // Anisotropy of the device and of the scene's samplers, used when estimating the filtered footprint.
    viewDemandOnly:    bool                        // A view batch requests finer mips only for its measured demand.
    frame:             u64                         // Frames pumped since creation.
    residentBytes:     u64                         // GPU bytes the textures of every image hold.
    wholeResidentBytes: u64                         // Bytes of the images delivered as whole chains.
    evictable:         u64                         // Of them, those of levels finer than their image's target.
    uses:              Array!{ImageUse}            // Streamed images each scene material reads, material by material.
    useFirst:          Array!{u32}                 // First of `uses` of each scene material, then their count.
    bindings:          Array!{ImageBinding}        // Material slots that read streamed images, image by image.
    bindingFirst:      Array!{u32}                 // First of `bindings` of each image, then their count.
    projections:       Array!{Decal}               // Projected materials have no draw of their own to request their maps.
    texelScales:       Array!{#type [4] f32}             // Texture units per local unit of each primitive, by coordinate set.
    steps:             Array!{PlanStep}            // Finer levels the plan weighs.
    cookRetries:       Array!{u64}                 // Images that wait for memory to cook, as sortable keys.
    keys:              Array!{u64}                 // Reused for header, residency and level request ordering.
    raises:            Array!{PlannedRaise}        // Raises of the current frame.
    parts:             Array!{ImageUploadPart}     // Data of the levels `raises` gain, largest first per raise.
    uploads:           MappedUploadPool
    untimed:           bool     // Count and byte limits alone bound a frame (FramePacing.Fixed).
    pace:              f64 = 1     // How much a slow frame stretches the bytes it writes ([[StreamingFrameBudget.paceOf]]), set like the next one.
    copyBytes:         u64     // Bytes that the device copies in the share of this frame, zero when unknown.
    sliceMicros:       u64     // Time per admission stage, set before handing the plan to a worker.
    updateMicros:      u64
    headerMicros:      u64
    requestMicros:     u64
    headersRead:       u32
    requestsMade:      u32
    requestAttempts:   u32
    updates:           u32
    dropsPending:      bool
    tailBytes:         u64
    minimumResidentBytes: u64
    mappedUploadBytes: u64
    drops:             PriorityQueue!{PlannedDrop}       // Finest resident levels beyond their plan, least needed first.
    ready:             PriorityQueue!{ImageDelivery}     // Next available upload per image, most urgent first.
}

internal impl ImageStreaming
{
    // Whether every image that streams is a decoded one that is published, whose textures then only change
    // with `changes`.
    mtd const holdsPublishedDecodedImages()->bool
    {
        for index in .active.items
        {
            let image = ref .images[index]
            if not image.decodedImage or image.stage != .Complete
            {
                return false
            }
        }

        return true
    }

    // Background decode lanes follow the processors available to this process.
    func decodeWorkerCount()->u32 => Hardware.processorShare(1)

    // Bytes read first from a KTX2 file: its header, level index and metadata, most of the time.
    const HeadBytes = 64 * 1024_u64

    // Largest side of the levels read together as the tail of a texture.
    const TailSize = 128_u32

    // Priority added to the tails and the headers, above every finer level.
    const TailPriority = 1000_f32

    // Times the levels of a file are read again after a failed read, and frames before the first of them, doubled each time.
    const ReadRetries     = 3_u32
    const ReadRetryFrames = 32_u64

    // Leave intervening plans for other images after a base cannot allocate.
    const BaseUploadRetryFrames = 4_u64

    func create(features: DeviceFeatures, cache: maybe *Cook.Cache, onDemand: bool, device: maybe *VulkanDevice = null, scheduler: maybe *StreamingScheduler = null, decodeBudget = Cook.DefaultMemoryBudget)->*ImageStreaming
        where result from nothing
    {
        let result = Memory.new!{ImageStreaming}()
        result.cache        = cache
        result.decodeBudget = decodeBudget
        result.onDemand     = onDemand
        if not scheduler
        {
            result.localFiles = Streaming.FileSource.create()
        }

        result.source                = scheduler ? ref scheduler.files : ref result.localFiles
        if cache
        {
            result.source.readsCookPacks()
        }

        // Dedicated background lanes can use every processor; cook-memory admission
        // decides how many jobs can run together without crowding the renderer.
        let dedicated = Swag.jit() ? 0_u32 : decodeWorkerCount()
        result.uploads.device = device
        result.loader = Streaming.Loader.create({maxReadsInFlight: StreamingScheduler.readsInFlight(), decodePriority: .Normal, submitOnWorker: not Swag.jit()},
                                                "Texture Loader", decodeWorkers: dedicated)
        result.loader.profileCapture = scheduler?.profileCapture
        if scheduler
        {
            result.loader.shareStagingBudget(ref scheduler.stagingBudget)
            result.planner = Memory.new!{ImagePlanner}()
            result.planner.scheduler = scheduler
        }

        result.compression          = features.preferredTextureCompression()
        result.maxSamplerAnisotropy = features.maxSamplerAnisotropy
        // Cooks encode on a GPU of the machine when that saves time, whatever the renderer draws with.
        if cache != null and (features.samplesFormat(.Bc7) or features.samplesFormat(.Bc6hUfloat))
        {
            result.cookDevice = Memory.new!{TextureCookDevice}()
        }

        for format in TextureFormat where features.samplesFormat(format)
        {
            result.sampled |= 1_u64 << cast(u64, format)
        }

        return result
    }

    // Waits for the loads in flight, then frees `streaming`.
    func close(streaming: *ImageStreaming)
        where ends streaming
    {
        streaming.clear()
        streaming.loader.stop()
        Memory.delete(streaming)
    }

    // Either order of destruction works: the source completes the reads it was given before its
    // threads stop, and the loader waits for the reads in flight.
    mtd opDrop()
    {
        .clear()

        // A cooking decode publishes to the cache until it ends.
        let loader = ref .loader
        Swag.helpUntil(func|loader|()->bool => loader.isIdle())
        for pack in .retiredPacks
        {
            Memory.delete(pack)
        }

        for decoder in .decoders
        {
            Memory.delete(decoder)
        }

        Memory.delete(.cookDevice)
        Memory.delete(.planner)
    }

    // Releases every request; the images stop where they are.
    mtd clear()
    {
        .invalidatePlan()
        if let planner = .planner
        {
            planner.demand.clear()
            planner.sample.clear()
            planner.demanded.clear()
            planner.cameraDemand.clear()
            planner.edits.clear()
            planner.demandFrame = 0
            planner.sampleFrame = 0
            planner.sampleCount = 0
            planner.nextMapped = 0
            planner.priorityChanged = false
            planner.stats = {}
        }

        for ref image in .images
        {
            .stop(image)
            .loader.release(image.head)
            image.head = {}
            .retirePack(image)
        }

        .images.clear()
        .active.clear()
        .loader.setStagingReuse(false)
        .imageCount = 0
        .uses.clear()
        .useFirst.clear()
        .bindings.clear()
        .bindingFirst.clear()
        .texelScales.clear()
        .projections.clear()
        .changes           = 0
        .evicted           = 0
        .residentBytes     = 0
        .wholeResidentBytes = 0
        .evictable         = 0
        .tailBytes         = 0
        .minimumResidentBytes = 0
        .mappedUploadBytes = 0
    }

    mtd retirePack(image: *StreamedImage)
        where .retiredPacks keeps image
        where ends .retiredPacks
    {
        if let pack = image.pack
        {
            .retiredPacks.add(pack)
            image.pack = null
        }

        .retireMip0(image)
    }

    mtd retireMip0(image: *StreamedImage)
        where .retiredPacks keeps image
        where ends .retiredPacks
    {
        if let pack = image.mip0Pack
        {
            .retiredPacks.add(pack)
            image.mip0Pack = null
        }
    }

    mtd collectPacks()
    {
        if .retiredPacks.isEmpty()
        {
            return
        }

        var kept = 0_u64
        for pack in .retiredPacks
        {
            if pack.isIdle()
            {
                Memory.delete(pack)
            }
            else
            {
                .retiredPacks[kept] = pack
                kept += 1
            }
        }

        .retiredPacks.removeAtOrdered(kept, .retiredPacks.count - kept)
    }

    // Releases the requests of the levels an image does not hold yet.
    mtd stop(image: *StreamedImage)
        where ends .loader
        where ends any ImagePlanner.cancelled
    {
        image.baseUploadRetryFrame = 0
        if let source = image.pendingImage
        {
            image.pendingImage = null
            let cooking = source.cook
            Memory.delete(source)
            if cooking
            {
                reportViewCook(.activity, .Textures, .Dropped, generation: .cookGeneration)
            }
        }
        .cancelPreparation(image)
        if image.lookupRead.isValid() and image.looking
        {
            .loader.release(image.head)
            image.head = {}
        }

        .releaseLookupRead(image)
        for request in image.requests
        {
            .loader.release(request)
        }

        image.requests.clear()
        image.mapped.clear()
        .loader.release(image.whole)
        image.whole = {}
        .finishMip0Request(image)
        .finishPackRepair(image)
    }

    // The source is owned by the request after admission. The workspace remains
    // charged through delivery, while a shared scene needs no pixel snapshot.
    mtd queueDecodedImage(image: *StreamedImage, owned: *DecodedImageCook, memory: Shared!{Cook.MemoryCharge})
    {
        let activity = .activity
        let generation = .cookGeneration
        owned.memory.getMutable()?.setIdle(false)
        image.pendingImage = null
        image.stage = .Whole
        image.whole = .loader.request({priority: ImageStreaming.TailPriority, cookMemory: memory,
            profileAsset: image.profileName, profileType: .Texture,
            profileStage: owned.cook ? "Cook decoded texture" : "Prepare decoded texture",
            skipped: func|owned, activity, generation|(failure: Streaming.RequestFailureKind)
            {
                let cooking = owned.cook
                Memory.delete(owned)
                if cooking
                {
                    reportViewCook(activity, .Textures, .Dropped, generation: generation)
                    if failure != .None
                    {
                        reportViewCook(activity, .Textures, .Unavailable, generation: generation)
                    }
                }
            },
            decode: func|owned, activity, generation|(context: *Streaming.DecodeContext) fail
            {
                defer Memory.delete(owned)
                reportViewActivity(activity, .Textures, generation: generation)
                let source = owned.scene.hasValue() ? ref owned.scene.get()!.images[owned.index] : ref owned.image
                if not owned.cook
                {
                    var pixels = source.convertedSamplesTo(.RGBA8)
                    pixels.flip()
                    let head = StreamedLevels{format: .Rgba8, width: cast(u32, pixels.width), height: cast(u32, pixels.height)}
                    context.output.resize(#sizeof(StreamedLevels))
                    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
                    context.output.add(pixels.pixels.toSlice())
                    return
                }

                reportViewCook(activity, .Textures, .Started, generation: generation)
                defer #fail reportTextureCookFailure(context, activity, generation)
                var cook = TextureCook.create(false, .Rgba8, linearLight: owned.color and not owned.data)
                cook.splitColor = owned.color and owned.data
                cook.maskCutoffs = owned.cutoffs
                var cooked = catch cook.cook(deref source, context: context) as error
                {
                    reportTextureCookError(context, activity, error, generation)
                    fail error
                }
                if context.isCancelled()
                {
                    reportViewCook(activity, .Textures, .Cancelled, generation: generation)
                    return
                }

                let head = StreamedLevels{format: cooked.format, width: cooked.width, height: cooked.height,
                                          levels: cast(u32, cooked.levels.count), colorFirst: cooked.colorFirst}
                var bytes = cast(u64, #sizeof(StreamedLevels))
                for level in cooked.levels
                {
                    bytes = Cook.addWorkingBytes(bytes, level.count, 1)
                }
                context.output.reserve(bytes)
                context.output.resize(#sizeof(StreamedLevels))
                Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
                for ref level in cooked.levels
                {
                    context.output.add(level.toSlice())
                    level.free()
                }
                reportViewCook(activity, .Textures, .Finished, cooked.format, generation: generation)
            }})
    }

    // Starts streaming `file` as image `index`.
    mtd add(index: u32, file: ImageFile, usage: ImageUsage, active: bool = true, backing: maybe Streaming.ISource = null, stamps: maybe *Cook.SourceStampRequests = null)
    {
        if .images.count <= index
        {
            .images.resize(index + 1)
        }

        if let planner = .planner
        {
            planner.demand.resize(.images.count)
        }

        let image = ref .images[index]
        .imageCount       += 1
        image.path        = file.path
        image.profileName = not file.name.isEmpty() ? file.name : Format.toString("Texture % (%)", index, Path.fileName(file.path) orelse file.path.toString())
        image.backing     = backing
        image.offset      = file.offset
        image.size        = file.size
        image.ktx2        = (file.ktx2 or Utf8.endsWith(file.path, ".ktx2", .Latin1NoCase)) and file.size > Pixel.Ktx2Levels.HeaderSize
        image.colorUse    = usage.color
        image.dataUse     = usage.data
        image.greenUse    = usage.nonRed
        if not image.ktx2 and not backing
        {
            let bc7    = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7))) != 0
            let srgb   = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc7Srgb))) != 0
            let bc4    = (.sampled & (1_u64 << cast(u64, TextureFormat.Bc4))) != 0
            var format = TextureFormat.Rgba8
            if bc4 and usage.data and not usage.color and not usage.nonRed
            {
                format = .Bc4
            }
            else if bc7 and (srgb or not usage.color)
            {
                format = .Bc7
            }

            var candidate = TextureFormat.Rgba8
            if usage.color and not usage.data and not usage.alpha
            {
                candidate = .Bc1
            }
            else if usage.data and not usage.color and not usage.nonNormal
            {
                candidate = .Bc5
            }

            let sampled = usage.color ? candidate.srgbVariant() : candidate
            image.cook = TextureCook.create(.cache != null, format, linearLight: usage.color and not usage.data)
            image.cook.splitColor  = usage.color and usage.data
            image.cook.maskCutoffs = usage.cookMaskCutoffs()
            let hdr = (1_u64 << cast(u64, TextureFormat.Bc6hUfloat)) | (1_u64 << cast(u64, TextureFormat.Bc6hSfloat))
            image.cook.hdrBlocks = (.sampled & hdr) == hdr
            image.cook.hdrDevice = .cookDevice
            let canSample = (.sampled & (1_u64 << cast(u64, sampled))) != 0
            if canSample and (candidate != .Bc5 or bc4)
            {
                image.cook.candidate = candidate
            }
        }

        image.cook.maxPixels       = file.maxPixels
        image.cook.maxDecodedBytes = file.maxDecodedBytes
        if not file.decoder.isEmpty()
        {
            // Decodes can outlive the image, but not this streaming.
            let decoder = Memory.new!{ImageDecoder}()
            deref decoder = file.decoder
            .decoders.add(decoder)
            image.cook.decoder = decoder
        }

        if active
        {
            if .active.items.isEmpty()
            {
                .loader.setStagingReuse(true)
            }

            .active.add(index)
            .begin(image, stamps)
        }
        else
        {
            image.stage = .Dormant
        }
    }

    // Requests what an image reads first: the start of a KTX2 file, or the whole of another.
    mtd begin(image: *StreamedImage, stamps: maybe *Cook.SourceStampRequests = null)
        where ends .loader
    {
        if image.ktx2
        {
            image.stage = .Header
            .requestHead(image, Math.min(image.size, HeadBytes))
            return
        }

        .beginCooked(image, stamps)
    }

    mtd requestHead(image: *StreamedImage, size: u64)
        where ends .loader
    {
        .loader.release(image.head)
        var desc = .fileRead(image)
        desc.size     = size
        desc.priority = .headPriority(image)
        image.head    = .loader.request(desc)
    }

    mtd fileRead(image: *const StreamedImage)->Streaming.RequestDesc
        where result from me or image
    {
        let files: Streaming.ISource = .source
        return {source: image.backing orelse files, resource: image.backing ? WorldPack.Resource : image.path.toString(), offset: image.offset, size: image.size, profileAsset: image.profileName, profileType: .Texture}
    }

    mtd requestWhole(image: *StreamedImage, retry = false, retained: Streaming.Request = {})
    {
        image.stage       = .Whole
        image.retriedRead = retry
        if retry and not image.backing
        {
            .source.reopen(image.path.toString())
        }

        var dependency: [1] Streaming.Request
        var desc = .fileRead(image)
        desc.priority = .headPriority(image)
        desc.parameters = image.cook.decodeParameters()
        let budget = .decodeBudget
        desc.decode = func|budget|(context: *Streaming.DecodeContext) fail
        {
            try decodeWhole(context, TextureCook.fromDecode(context), budget)
        }

        if image.cook.enabled
        {
            // ImageStreaming waits for its decodes before releasing their shared encoder.
            let streaming  = me
            let activity   = .activity
            let generation = .cookGeneration
            trackViewCook(ref desc, activity, .Textures, retry, generation)
            // The key describes the current path, which can have replaced a file
            // whose handle the streaming source still holds open.
            desc.transientFile = not image.backing
            let firstPixels = not retry and not image.repairing and not image.residentBytes
            let reuse = retained.isValid() and .loader.data(retained).count > #sizeof(Cook.VerifiedFileRead)
            if reuse
            {
                dependency[0] = retained
                desc.size     = 0
                desc.after    = dependency
            }

            desc.decode = func|streaming, activity, generation, reuse, firstPixels|(context: *Streaming.DecodeContext) fail
            {
                let cook     = TextureCook.fromDecode(context)
                let encoder  = cook.cpuKey.isEmpty() ? null : streaming.cookDevice
                defer #fail reportTextureCookFailure(context, activity, generation)
                var digest: Hash.Md5.Digest
                if reuse
                {
                    digest = try Cook.VerifiedFileRead.setInput(context)
                }

                // An image shows its small levels at once while others have nothing to show; its full chain follows them.
                let queue  = streaming.loader.stats()
                let early  = firstPixels and queue.queued + queue.waiting > queue.decoding
                let cooked = catch decodeCooked(context, cook, unwrap streaming.cache, encoder, reuse ? ref digest : null, activity, generation, early) as error
                {
                    reportTextureCookError(context, activity, error, generation)
                    fail error
                }
                if not context.cookMemory.hasValue()
                {
                    return
                }

                let waiting = context.output.count >= #sizeof(StreamedLevels) and readLevelsHeader(context.output.toSlice()).retryBytes != 0
                reportViewCook(activity, .Textures, context.isCancelled() or context.retryMemory or waiting ? .Cancelled : cooked.partial ? .Failed : .Finished, cooked.format, generation: generation)
                if cooked.partial and not waiting and not context.isCancelled()
                {
                    reportViewCookProblem(activity, .Textures, "Textures", "Cache full: low mips until reload", generation: generation)
                }
            }

            // A repair needs a fresh publication of the pack whose ranges failed.
            if not retry and not image.repairing and not image.backing and not image.cook.key.isEmpty()
            {
                image.whole = .loader.requestContent(desc, image.cook.key.digest)
                return
            }
        }

        image.whole = retry ? .loader.retryRead(desc) : .loader.request(desc)
    }

    // Parses the header an image read, then requests its levels; reads more of the header when
    // the index or the metadata do not fit, and reads the whole file when it does not stream by
    // level.
    mtd readHeader(image: *StreamedImage)
        where ends .loader
        where ends image.mapped
        where ends image.requests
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
        let metadata = .loader.data(image.head)
        let needed   = parseHeader(metadata, image.size, ref levels)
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

        catch image.cook.checkOutput(cast(s32, levels.levelWidth(0)), cast(s32, levels.levelHeight(0)))
        {
            .loader.release(image.head)
            image.head  = {}
            image.stage = .Failed
            return
        }

        .startLevels(image, LevelIndex.fromKtx2(levels, .ktx2Format(image, levels, metadata)))
    }

    private mtd const ktx2Format(image: *const StreamedImage, levels: Pixel.Ktx2Levels, metadata: [..] const u8)->TextureFormat
    {
        let layout = catch levels.topDownBlockFormat(metadata, transcodeTargetOf(.compression))
        {
            return .Rgba8
        }

        if not layout.available
        {
            return .Rgba8
        }

        let format = blockFormatOf(layout.format)
        let srgb   = format.srgbVariant() != format
        let usable = (.sampled & (1_u64 << cast(u64, format))) != 0 and
                     (srgb or not image.colorUse) and
                     (format != .Bc4 or not image.greenUse)
        return usable ? format : .Rgba8
    }

    // The tail is every level no larger than `TailSize`, or the smallest level alone.
    func tailLevel(width, height, levelCount: u32)->u32
    {
        let side = Math.max(width, height)
        for level in levelCount where (side >> level) <= TailSize
        {
            return level
        }

        return levelCount - 1
    }

    // Records the level index and the first level the plan can request.
    mtd startLevels(image: *StreamedImage, levels: LevelIndex)
        where ends image.mapped
        where ends image.requests
    {
        let first = image.pack and levels.levelCount > 1 ? 1_u32 : 0_u32
        image.tailFirst = Math.max(first, tailLevel(levels.width, levels.height, levels.levelCount))

        // Finer levels wait for the plan, made later in the same pump.
        image.headSize = .loader.data(image.head).count
        image.resident = levels.levelCount
        image.target   = image.tailFirst
        image.levels   = levels
        .openLevelRequests(image)
        image.stage = .Levels
    }

    // Reopens requests after a complete load or a pause. Cooked ranges keep the mapped
    // path on Vulkan even when the previous requests and their upload slots were released.
    mtd const openLevelRequests(image: *StreamedImage)
        where ends image.mapped
        where ends image.requests
    {
        image.requests.resize(image.levels.levelCount)
        if .uploads.device and image.pack
        {
            image.mapped.resize(image.levels.levelCount)
        }
    }

    // Parses the level index of a KTX2 file of `size` bytes from the start of the file in `data`.
    // Returns zero when `levels` holds it, the bytes of the start of the file to read when `data`
    // holds too few, and `Swag.U64.Max` when the file does not stream by level: it is not a 2D
    // KTX2 texture, or its levels do not lie smallest first, as KTX2 writers store them.
    func parseHeader(data: [..] const u8, size: u64, levels: *Pixel.Ktx2Levels)->u64
    {
        let needed = catch Pixel.Ktx2Levels.indexSize(data) { return Swag.U64.Max }
        if needed > data.count
        {
            return needed <= size ? needed : Swag.U64.Max
        }

        deref levels = catch Pixel.Ktx2Levels.parse(data) { return Swag.U64.Max }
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

    // The coarsest missing prerequisite ranks the read. A visible tail already in
    // flight must reach the screen before its detail competes for admission.
    mtd const missingLevel(image: *const StreamedImage)->u32
    {
        if .frame < image.readRetry
        {
            return NoLevel
        }

        if image.resident == image.levels.levelCount
        {
            if not image.requests[image.tailFirst].isValid()
            {
                return image.tailFirst
            }

            return NoLevel
        }

        let end = Math.min(image.tailFirst, image.resident)
        if end > image.target
        {
            for offset in reversed(end - image.target)
            {
                let level = image.target + cast(u32, offset)
                if not image.requests[level].isValid()
                {
                    return level
                }
            }
        }

        return NoLevel
    }

    // Requests every level down to its target that an image does not hold and has not requested:
    // the tail when it is not resident, then each finer level. Prefetch can admit tails and
    // detail in separate passes. Reads the header again when the image released it.
    mtd requestLevels(image: *StreamedImage, index = Swag.U32.Max, phase = ImageReadPhase.All)
    {
        let first = .missingLevel(image)
        if first == NoLevel or (phase == .Tails and first != image.tailFirst) or
           (phase == .Detail and first == image.tailFirst)
        {
            return
        }

        if let planner = .planner where planner.planning and image.mapped.count
        {
            if phase == .Tails
            {
                planner.mappedTails.add(index)
            }

            planner.mapped.add(index)
            return
        }

        if not image.pack and not image.head.isValid()
        {
            .requestHead(image, image.headSize)
        }

        var after: [1] Streaming.Request = [image.head]
        if first == image.tailFirst
        {
            image.requests[image.tailFirst] = .requestRange(image, image.tailFirst, image.levels.levelCount - image.tailFirst, after)
            if not image.requests[image.tailFirst].isValid() or phase == .Tails
            {
                return
            }
        }

        let end = Math.min(image.tailFirst, image.resident)
        if image.target >= end
        {
            return
        }

        // A tail in flight cannot cover the material yet. Keep staging
        // available for other tails until this one has been published.
        if image.resident == image.levels.levelCount
        {
            return
        }

        // A request can start reading immediately; give the coarser levels that unlock the
        // others the first available slots.
        for offset in reversed(end - image.target)
        {
            let level = image.target + cast(u32, offset)
            if not image.requests[level].isValid()
            {
                image.requests[level] = .requestRange(image, level, 1, after)
                if not image.requests[level].isValid()
                {
                    break
                }
            }
        }
    }

    // Requests `count` levels of an image from `first` down, read as one range.
    mtd requestRange(image: *StreamedImage, first, count: u32, after: [..] const Streaming.Request)->Streaming.Request
        where ends .uploads
    {
        if not .canRequestImages()
        {
            return {}
        }

        let capped = .uploads.device != null
        var timer: Time.Stopwatch
        if capped
        {
            .requestAttempts += 1
            if not .untimed
            {
                timer.start()
            }
        }

        var request: Streaming.Request
        defer
        {
            .requestMicros += timer.elapsedMicroseconds()
            if capped and request.isValid()
            {
                .requestsMade += 1
            }
        }

        if image.pack
        {
            request = .requestCookedRange(image, first, count)
            return request
        }

        let low    = image.levels.range(first + count - 1).offset
        let high   = image.levels.range(first).offset + image.levels.range(first).size
        let job    = LevelDecode{first, count, image.levels.format, .compression, image.cook.decodeOptions(), .decodeBudget}
        let decode = func(context: *Streaming.DecodeContext) fail
        {
            var parameters: LevelDecode
            Swag.assert(context.parameters.count == #sizeof(LevelDecode))
            Memory.copy(ref parameters, context.parameters.buffer, #sizeof(LevelDecode))
            try decodeLevels(context, parameters)
        }

        var desc = .fileRead(image)
        desc.offset   += low
        desc.size     = high - low
        desc.priority = .levelPriority(image, first, count)
        desc.after    = after
        desc.parameters = Swag.makeSlice(cast([*] const u8, ref job), #sizeof(LevelDecode))
        desc.decode   = decode
        request = .loader.request(desc)
        return request
    }

    // Urgency of the range of levels from `first`: the tails come first, then the finer levels of
    // every image by how much the screen needs them (see `need`), so a level the frame shows
    // magnified comes before one it shows minified, and the levels of an image the frame did not
    // draw come last.
    mtd const levelPriority(image: *const StreamedImage, first, count: u32)->f32
    {
        let side   = Math.max(image.levels.levelWidth(first), image.levels.levelHeight(first))
        let result = .need(image) - Math.log2(cast(f32, side))
        return first + count == image.levels.levelCount and first == image.tailFirst ? TailPriority + .baseBoost(image) + result : result
    }

    // A whole-file retry with a drawable preview requests detail. Leave the
    // tail queue to the images still waiting for their first pixels.
    mtd const headPriority(image: *const StreamedImage)->f32
        => image.retryBytes and image.residentBytes ? .need(image) : TailPriority + .baseBoost(image) + .need(image) - .cookCost(image)

    // The first pixels of an image that is not cooked wait for its whole chain. An 8K source takes as long as sixty-four 1K
    // ones and shows no more of the screen, so the need counts per side of the source: the light images come first.
    mtd const cookCost(image: *const StreamedImage)->f32
        => image.cook.enabled and not image.residentBytes ? 0.5 * Math.log2(cast(f32, Math.max(image.size, 1))) : 0

    // Coverage is needed to reveal the scene behind translucent and cutout surfaces.
    // Once the first mask is resident, detail competes at its normal projected size.
    mtd const baseBoost(image: *const StreamedImage)->f32
        => not image.residentBytes and (image.handoffRefs or (image.opacityUse and image.demand != UnseenDemand)) ?
           StreamingUpload.HandoffReadBoost : 0

    // Changes the priority of an image: zero stops its finer levels, a positive one resumes them.
    mtd setPriority(index: u32, priority: f32, stamps: maybe *Cook.SourceStampRequests = null)
    {
        if index >= .images.count or .images[index].stage == .Idle
        {
            return
        }

        let image = ref .images[index]
        if let planner = .planner where image.stage != .Dormant and image.priority != priority
        {
            planner.priorityChanged = true
        }

        image.priority = priority
        if image.recovering
        {
            // Still paused: only its tail comes back. Resumed, it starts again from a pause.
            if priority <= 0
            {
                return
            }

            .stop(image)
            image.recovering = false
            image.stage      = .Paused
        }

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
                .openLevelRequests(image)

                image.stage   = .Levels
                image.urgency = .need(image)
                if image.pack and
                   image.levels.levelCount > 1 and
                   not image.mip0Pack and
                   not image.mip0Retried
                {
                    .lookupMip0(image)
                }

                .requestLevels(image)
            }
            else
            {
                .loader.release(image.head)
                image.head = {}
                .begin(image, stamps)
            }

        default:
            break
        }
    }

    mtd stats()->ImageStreamingStats
    {
        if let planner = .planner where planner.work.isPending()
        {
            var result = planner.stats
            result.images   = .imageCount
            result.active   = cast(u32, .active.items.count)
            result.resident = .residentBytes
            result.changes  = .changes
            result.evicted  = .evicted
            result.mappedUploadBytes = .mappedUploadBytes
            result.loader   = .loader.stats()
            return result
        }

        return .readStats()
    }

    mtd readStats()->ImageStreamingStats
    {
        var result: #returntype
        result.images  = .imageCount
        result.mappedUploadBytes = .mappedUploadBytes
        result.active  = cast(u32, .active.items.count)
        result.settled = result.images - result.active
        for index in .active.items
        {
            let image = ref .images[index]
            if .imageStatus(image).drawable
            {
                result.drawable += 1
            }

            if image.stage == .Complete and not image.retryBytes
            {
                result.complete += 1
            }

            if image.residentBytes
            {
                switch image.format
                {
                case .Bc1: result.bc1 += 1
                case .Bc5: result.bc5 += 1
                case .Bc7: result.bc7 += 1
                default:   break
                }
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
                if image.stage == .WaitingCook
                {
                    result.waitingCook += 1
                }
                let status = .imageStatus(image)
                if not status.drawable
                {
                    result.visibleMissing += 1
                    result.visibleFailed  += status.failed ? 1 : 0
                }
                else if status.coarse
                {
                    result.visibleCoarse += 1
                }

                if settled
                {
                    result.visibleSettled += 1
                }
            }
        }

        result.changes  = .changes
        result.evicted  = .evicted
        result.resident = .residentBytes
        if result.active
        {
            result.tailBytes = .tailBytes
            result.minimumResidentBytes = .minimumResidentBytes
        }

        result.loader   = .loader.stats()
        return result
    }
}

// Reserves the raw input, output construction and pixel conversion or transcode workspace.
// The completed data belongs to the loader's staging budget as soon as the worker delivers it.
private func reserveImageDecode(context: *Streaming.DecodeContext, bytes, budget: u64)->Shared!{Cook.MemoryCharge} fail
{
    if bytes > Cook.cookHeadroom(budget)
    {
        fail Errors.BadParameterError{"the image exceeds the CPU decode memory budget"}
    }

    let revision = Cook.processCookMemoryVersion()
    let workspace = Cook.reserveProcessCookMemory(bytes, budget, .Textures)
    if not workspace.hasValue()
    {
        context.retryAfterCookMemory(revision)
    }

    return workspace
}

// Decodes a range of KTX2 levels, largest first, as GPU blocks the device samples when it can,
// as RGBA8 texels otherwise.
internal func decodeLevels(context: *Streaming.DecodeContext, job: LevelDecode) fail
{
    let metadata = context.dependency(0)
    let levels   = try Pixel.Ktx2Levels.parse(metadata)
    if not job.count or job.first >= levels.levelCount or job.count > levels.levelCount - job.first
    {
        fail Errors.InvalidFormatError{"the requested KTX2 levels lie outside the image"}
    }

    var bytes = Cook.addWorkingBytes(#sizeof(StreamedLevels), context.input.count, 2)
    for level in job.first until job.first + job.count
    {
        let pixels = cast(u64, levels.levelWidth(level)) * levels.levelHeight(level)
        bytes = Cook.addWorkingBytes(bytes, pixels, 32)
    }

    let workspace = try reserveImageDecode(context, bytes, job.decodeBudget)
    if not workspace.hasValue() or context.isCancelled()
    {
        return
    }

    let base = levels.range(job.first + job.count - 1).offset
    let head     = StreamedLevels{format: job.format, width: levels.levelWidth(job.first), height: levels.levelHeight(job.first), levels: job.count}
    context.output.resize(#sizeof(StreamedLevels))
    for i in job.count
    {
        let level = job.first + i
        let range = levels.range(level)
        if range.offset < base or range.offset - base + range.size > context.input.count
        {
            fail Errors.InvalidFormatError{"a KTX2 level lies outside the range read"}
        }

        let bytes = Swag.makeSlice(context.input.buffer + (range.offset - base), range.size)
        if job.format != .Rgba8
        {
            var options = job.options
            options.transcodeTarget = transcodeTargetOf(job.compression)
            var source = try levels.readCompressedLevel(metadata, level, bytes, options)
            if blockFormatOf(source.format) != job.format or not source.turnTopDown()
            {
                fail Errors.InvalidFormatError{"the KTX2 level disagrees with the planned block format"}
            }

            context.output.add(source.data())
        }
        else
        {
            let image  = try levels.decodeLevel(metadata, level, bytes, job.options)
            var pixels = image.convertedSamplesTo(.RGBA8)
            pixels.flip()
            context.output.add(pixels.pixels.toSlice())
        }
    }

    Memory.copy(unwrap context.output.buffer, ref head, #sizeof(StreamedLevels))
}

// Decodes a whole image file into RGBA8 texels, as [[Prism.Renderer.upload]] uploads a decoded
// image: the device builds its levels.
internal func decodeWhole(context: *Streaming.DecodeContext, cook: TextureCook, budget: u64) fail
{
    let input = Cook.addWorkingBytes(#sizeof(StreamedLevels), context.input.count, 2)
    if input > Cook.cookHeadroom(budget)
    {
        fail Errors.BadParameterError{"the image input exceeds the CPU decode memory budget"}
    }

    let (width, height) = try cook.sourceExtent(context.input)
    try cook.checkOutput(width, height)
    let bytes = Cook.addWorkingBytes(input, cast(u64, width) * cast(u64, height), 32)
    let workspace = try reserveImageDecode(context, bytes, budget)
    if not workspace.hasValue() or context.isCancelled()
    {
        return
    }

    let image = try cook.decodeSource(context.input)
    try cook.checkOutput(image.width, image.height)
    var pixels = image.convertedSamplesTo(.RGBA8)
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
            var result = streaming.stats()
            result.budgetDeficit = result.minimumResidentBytes - Math.min(result.minimumResidentBytes, .imageMemoryBudget)
            return result
        }

        return {}
    }

    // Sets the byte budget that admits streamed image levels each frame.
    //
    // Ready levels that exceed the remaining budget can be admitted on a later frame. The first
    // eligible change can exceed the budget to allow large levels to progress. Admission is also
    // subject to residency limits and availability of prepared resources. By default, a frame writes what the
    // device copies in the share of its time that streaming takes, and 16 MiB at least.
    mtd setImageUploadBudget(bytes: u64)
    {
        .imageUploadBudget = bytes
        .imageUploadFixed  = true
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
    // nothing for an image the renderer does not stream. An in-flight plan applies this change
    // at its publication boundary.
    mtd setImagePriority(image: u32, priority: f32)
    {
        .editStreamedImage({image: image, kind: .Priority, priority: priority})
    }

    // Sets direct streaming demand for the file-backed image at `index`.
    //
    // Activation resumes streaming at the priority last set with [[Prism.Renderer.setImagePriority]].
    // When direct demand and all [[Prism.WorldStreaming]] cell references are gone, reads are
    // cancelled and the image is replaced with a neutral texel. GPU allocations are reclaimed
    // after queued frames finish using them. Call on the renderer's thread between frames.
    // An in-flight image plan applies the change at its publication boundary. Unknown images
    // and images decoded at import are ignored.
    mtd setImageStreamingActive(index: u32, active: bool)
    {
        let streaming = .imageStreaming
        if not streaming or index >= streaming.images.count or streaming.images[index].decodedImage
        {
            return
        }

        if not .streamOnUpload
        {
            if active
            {
                discard .explicitImageStreams.add(index)
            }
            else
            {
                .explicitImageStreams.remove(index)
            }

            if index < .cellImageRefs.count and .cellImageRefs[index]
            {
                return
            }
        }

        .applyImageStreamingActive(index, active)
    }

    internal mtd applyImageStreamingActive(index: u32, active: bool, stamps: maybe *Cook.SourceStampRequests = null)
    {
        .editStreamedImage({image: index, kind: .Activation, enabled: active}, stamps)
    }

    internal mtd setImageActivity(streaming: *ImageStreaming, index: u32, active: bool, stamps: maybe *Cook.SourceStampRequests)
    {
        let image = ref streaming.images[index]
        if image.stage == .Idle or active == (image.stage != .Dormant)
        {
            return
        }

        if active
        {
            if streaming.active.items.isEmpty()
            {
                streaming.loader.setStagingReuse(true)
            }

            streaming.active.add(index)
            image.stage = .Paused
            streaming.setPriority(index, image.priority, stamps)
            return
        }

        streaming.stop(image)
        image.recovering   = false
        image.readFailures = 0
        image.readRetry    = 0
        image.cook.enabled = image.cook.cacheable     // A pack may be published before the next activation.
        streaming.active.remove(index)
        if streaming.active.items.isEmpty()
        {
            streaming.loader.setStagingReuse(false)
        }

        streaming.loader.release(image.head)
        image.head = {}
        .releaseImageLevels(index, image)
        if image.pack
        {
            // A new activation must see mips evicted or repaired since the last load.
            streaming.retirePack(image)
            image.levels      = {}
            image.mip0Retried = false
        }

        image.demand   = UnseenDemand
        image.coverage = 0
        image.stage    = .Dormant
    }
}

internal impl Renderer
{
    mtd ensureImageStreaming()->*ImageStreaming
    {
        if let streaming = .imageStreaming
        {
            return streaming
        }

        var device: maybe *VulkanDevice
        if .device is VulkanDevice as vulkan
        {
            device = vulkan
        }

        let streaming = ImageStreaming.create(.device.features(), .cooking.textures ? .cookCache : null, .cooking.onDemand, device, .streamingScheduler(), .assetDecodeBudget)
        streaming.activity = .activity
        streaming.cookGeneration = .cookGeneration
        streaming.untimed = .fixedFrameSeconds > 0
        .imageStreaming = streaming
        return streaming
    }

    // Restores the neutral descriptors without making a new allocation.
    mtd releaseImageLevels(index: u32, image: *StreamedImage)
    {
        let streaming = unwrap .imageStreaming
        .discardImageTransfer(image)
        if image.residentBytes
        {
            var placeholders: [2] ImageReplacement
            if image.colorUse
            {
                placeholders[0] = .imagePlaceholders[cast(u32, image.placeholders[0])]
            }

            if image.dataUse
            {
                placeholders[1] = .imagePlaceholders[cast(u32, image.placeholders[1])]
            }

            .swapImageTextures(index, placeholders)
            streaming.changes += 1
        }

        image.resident    = image.levels.levelCount
        image.target      = image.tailFirst
        image.formatKnown = false
        streaming.account(image)
    }

    // Starts file-backed images and pending decoded images with a one-texel neutral texture.
    // Materials keep the same shader key when the image arrives.
    mtd startStreaming(scene: *const Scene, uses: [..] const ImageUsage, imageFirst: u32 = 0, materialFirst: u32 = 0, primitiveFirst: u32 = 0,
                       backing: maybe Streaming.ISource = null, texelScales: [..] const ([4] f32) = [],
                       decodedImages: [..] maybe *DecodedImageCook = []) fail
    {
        .imageStreaming?.invalidatePlan()
        var stamps: Cook.SourceStampRequests
        for file, index in scene.imageFiles where not file.path.isEmpty() and (uses[index].color or uses[index].data)
        {
            .ensureImageStreaming().add(imageFirst + cast(u32, index), file, uses[index], .streamOnUpload, backing, ref stamps)
        }

        for ref pending, index in decodedImages
        {
            let source = deref pending
            if not source
            {
                continue
            }
            let owned: *DecodedImageCook = source

            let streaming = .ensureImageStreaming()
            let imageIndex = imageFirst + cast(u32, index)
            if streaming.images.count <= imageIndex
            {
                streaming.images.resize(imageIndex + 1)
            }

            let image = ref streaming.images[imageIndex]
            image.stage = .WaitingCook
            image.decodedImage = true
            image.pendingImage = owned
            image.colorUse = owned.color
            image.dataUse = owned.data
            image.retriedRead = true
            image.profileName = Format.toString("Texture %", imageIndex)
            streaming.imageCount += 1
            if streaming.active.items.isEmpty()
            {
                streaming.loader.setStagingReuse(true)
            }
            streaming.active.add(imageIndex)
            if owned.cook
            {
                reportViewCook(streaming.activity, .Textures, .Queued, generation: streaming.cookGeneration)
            }
            deref pending = null
        }

        let streaming = .imageStreaming
        if not streaming
        {
            return
        }

        streaming.images.resize(imageFirst + scene.images.count)
        streaming.planner?.demand.resize(streaming.images.count)
        streaming.maxSamplerAnisotropy = Math.min(.device.features().maxSamplerAnisotropy, .mapSampler.anisotropy)
        streaming.describeScene(scene, imageFirst, materialFirst, primitiveFirst, texelScales)
        for index in imageFirst until streaming.images.count where streaming.images[index].stage != .Idle
        {
            let image = ref streaming.images[index]
            for pass in 2
            {
                let color = pass == 0
                if color ? not image.colorUse : not image.dataUse
                {
                    continue
                }

                let kind        = neutralKind(streaming.bindingsOf(cast(u32, index)), color)
                let placeholder = try .imagePlaceholder(kind)
                image.placeholders[pass] = kind

                if color
                {
                    .releaseImageTexture(.colorTextures[index], .colorEntries[index])
                    .colorTextures[index] = placeholder.texture
                    .colorEntries[index]  = placeholder.entry
                }
                else
                {
                    .releaseImageTexture(.dataTextures[index], .dataEntries[index])
                    .dataTextures[index] = placeholder.texture
                    .dataEntries[index]  = placeholder.entry
                }
            }

            for binding in streaming.bindingsOf(cast(u32, index))
            {
                discard try .imagePlaceholder(slotPlaceholder(binding.slot))
                if binding.slot == cast(u32, TextureSlot.Opacity)
                {
                    discard try .imagePlaceholder(.DataClear)
                }
            }
        }
    }

    mtd imagePlaceholder(kind: TexturePlaceholder)->ImageReplacement fail
    {
        let placeholder = ref .imagePlaceholders[cast(u32, kind)]
        if not placeholder.texture.isValid()
        {
            let color   = kind == .ColorWhite or kind == .ColorBlack
            let texture = try .createMaterialTexture({width: 1, height: 1, format: color ? .Rgba8Srgb : .Rgba8}, neutralTexel(kind))
            defer #fail .device.destroyTexture(texture)
            placeholder.entry   = try .device.createTextureDescriptor(texture)
            placeholder.texture = texture
        }

        return deref placeholder
    }

    // Returns the entry a material reads in `slot` for an image bound to `entry`: the neutral
    // texture of that slot while the image is absent, whatever its other slots read.
    mtd const isImagePlaceholder(entry: Descriptor)->bool
    {
        for placeholder in .imagePlaceholders where placeholder.texture.isValid() and placeholder.entry.index == entry.index
        {
            return true
        }

        return false
    }

    mtd const slotEntry(entry: Descriptor, slot: u64, alpha: AlphaMode)->u32
    {
        if .isImagePlaceholder(entry)
        {
            if slot == cast(u64, TextureSlot.Reflection)
            {
                return 0
            }

            // A white opacity map would turn a translucent sheet into a
            // solid rectangle. Preserve coverage for masked geometry.
            let clear = alpha == .Blend and slot == cast(u64, TextureSlot.Opacity)
            let neutral = ref .imagePlaceholders[cast(u32, clear ? TexturePlaceholder.DataClear : slotPlaceholder(slot))]
            return neutral.texture.isValid() ? neutral.entry.index : entry.index
        }

        return entry.index
    }

    // Plans image deliveries before the shared upload scheduler admits them.
    mtd prepareImageUploads(streaming: *ImageStreaming, trim: bool, parent: ProfileJob) fail
        where ends streaming
    {
        streaming.frame += 1
        let memoryBudget = trim ? 0_u64 : .imageMemoryBudget
        let profiler     = ref .frameProfiler
        streaming.prepareReads(memoryBudget, profiler, parent)
        let rank   = profiler.beginJob("texture rank", parent)
        let needed = streaming.planRaises(streaming.frameUpload(.imageUploadBudget), memoryBudget)
        profiler.endJob(rank)
        streaming.updates      = 0
        streaming.updateMicros = 0
        streaming.dropsPending = try .dropLevels(streaming, needed)
    }

    mtd finishImageUploads(streaming: *ImageStreaming)
    {
        streaming.finishPlan()
    }
}

internal impl ImageStreaming
{
    mtd finishPlan()
    {
        .collectPacks()

        // An image that waits for no level lets its header go; a later level reads it again.
        for index in .active.items
        {
            let image = ref .images[index]
            if let planner = .planner where planner.planning and image.transfer.sequence and not image.transfer.serves(image)
            {
                planner.abandoned.add(index)
            }

            if image.preparation and .frame - image.preparingFrame > 2
            {
                .cancelPreparation(image)
            }

            if image.stage != .Header and image.head.isValid() and not .isLoading(image)
            {
                .loader.release(image.head)
                image.head = {}
            }
        }
    }
}

internal impl Renderer
{
    // Writes the whole image or raises the resident levels as the plan requests.
    mtd raiseLevels(streaming: *ImageStreaming, raise: PlannedRaise, parent: ProfileJob) fail
    {
        let image = ref streaming.images[raise.image]
        var first = raise.first
        if image.transfer.sequence and
           not image.transfer.dropping and
           image.transfer.from == image.resident and
           image.transfer.first >= first and
           image.transfer.first - first < raise.partCount
        {
            first = image.transfer.first
        }

        if image.preparation and
           not image.preparingDrop and
           image.preparingFrom == image.resident and
           image.preparingFirst >= first and
           image.preparingFirst - first < raise.partCount
        {
            // Finer levels may arrive while the worker builds the image. Keep the range the
            // job was given and leave the finer deliveries ready for the next raise.
            first = image.preparingFirst
        }

        if let job = image.preparation
        {
            if not image.preparingDrop and
               image.preparingFrom == image.resident and
               image.preparingFirst == first and
               job.isPending()
            {
                image.preparingFrame = streaming.frame
                return
            }
        }

        var watch: Time.Stopwatch
        if not streaming.untimed
        {
            watch.start()
        }

        defer streaming.updateMicros += watch.elapsedMicroseconds()
        let skip   = first - raise.first
        let parts  = Swag.makeSlice(streaming.parts.buffer + raise.partFirst + skip, raise.partCount - skip)
        let before = streaming.imageStatus(image)
        if not (try .raiseResidency(streaming, raise.image, image, first, parts, parent))
        {
            return
        }

        image.baseUploadRetryFrame = 0
        defer streaming.recordImageStatus(before, image)
        for part in parts where part.mapped
        {
            streaming.mappedUploadBytes += part.bytes.count
        }

        if image.stage == .Whole
        {
            let head = readLevelsHeader(parts[0].bytes)
            image.retryBytes = head.retryBytes
            let tail = head.sourceFirst
            let publication = image.repairing or tail ? streaming.loader.publication(image.whole) : Cook.Publication{}

            streaming.stop(image)
            image.publishedTail = tail
            image.repairPublication = publication
            image.repairing = publication.state() != .Unqueued
            image.stage     = image.retryBytes ? .WaitingCook : .Complete
            streaming.account(image)
            streaming.changes += 1
            if image.decodedImage and image.stage == .Complete
            {
                // This was an authored image before the cook: once published it is
                // fixed scene storage, not a stream that can be paused or reloaded.
                .uploadedTextureBytes += image.residentBytes
                image.decodedReady = true
                image.formatKnown = false
                streaming.account(image)
                image.stage = .Idle
                image.demand = UnseenDemand
                image.coverage = 0
                streaming.active.remove(raise.image)
                streaming.imageCount -= 1
                if streaming.active.items.isEmpty()
                {
                    streaming.loader.setStagingReuse(false)
                }
            }
            return
        }

        for level in first until image.levels.levelCount where image.requests[level].isValid()
        {
            streaming.loader.release(image.requests[level])
            image.requests[level] = {}
        }

        if first <= image.failedLevel
        {
            image.readFailures = 0
        }

        image.resident    = first
        image.raisedFrame = streaming.frame
        streaming.account(image)
        streaming.changes += 1
        if first == 0
        {
            streaming.stop(image)
            streaming.loader.release(image.head)
            image.head  = {}
            image.stage = .Complete
        }
        else if image.recovering
        {
            streaming.stop(image)
            image.stage = .Paused
        }

        image.recovering = false
    }

    // Replaces the textures of an image by ones that hold the levels `parts` deliver, largest
    // first, then the levels they held: the materials and the traced scene read the new textures
    // from the next frame on, and the old ones are destroyed once no frame reads them. Records
    // the format of the levels, and the size of an image read whole.
    mtd raiseResidency(streaming: *ImageStreaming, index: u32, image: *StreamedImage, first: u32, parts: [..] const ImageUploadPart, parent: ProfileJob)->bool fail
    {
        var heads: Array!{StreamedLevels}
        var delivered = 0_u32
        for part in parts
        {
            var head: StreamedLevels
            if part.mapped
            {
                head = {image.packFormat, image.levels.levelWidth(part.first), image.levels.levelHeight(part.first), part.levels, image.levels.normalZ, colorMipFirst(image.cook.splitColor, part.first)}
            }
            else
            {
                if part.bytes.count < #sizeof(StreamedLevels)
                {
                    fail Errors.InvalidFormatError{"a streamed image delivered no levels"}
                }

                Memory.copy(ref head, part.bytes.buffer, #sizeof(StreamedLevels))
            }

            if heads.count and (head.format != heads[0].format or head.normalZ != heads[0].normalZ)
            {
                fail Errors.InvalidFormatError{"the levels of a streamed image decoded to different formats"}
            }

            if head.colorFirst < head.levels and (head.normalZ or not (image.colorUse and image.dataUse))
            {
                fail Errors.InvalidFormatError{"a streamed image has incompatible color and data planes"}
            }

            heads.add(head)
            delivered += head.levels
        }

        let top = heads[0]
        if top.normalZ and (top.format != .Bc5 or not top.levels or image.colorUse or not image.dataUse)
        {
            fail Errors.InvalidFormatError{"a streamed normal image has incompatible planes"}
        }

        let held = image.resident < image.levels.levelCount ? image.levels.levelCount - image.resident : 0
        let desc = TextureDesc{width: top.width, height: top.height, format: top.format, levels: delivered + held}
        var replacements: [2] ImageReplacement
        defer #fail .releaseImageReplacements(replacements)
        let completed = try .takeImageTransfer(image, first, false, top.format, top.normalZ, ref replacements)
        if not completed and (image.transfer.sequence or not (try streaming.prepareReplacement(image, first, false, desc, top.normalZ, ref replacements)))
        {
            return false
        }

        let publish = .frameProfiler.beginJob("stream image publish", parent)
        defer .frameProfiler.endJob(publish)
        let capturing = streaming.uploads.device and streaming.uploads.device.capturesTransfers() and not completed
        if capturing
        {
            let device = unwrap streaming.uploads.device
            for part in parts
            {
                let request = image.stage == .Whole ? image.whole : image.requests[part.first]
                try keepStreamRead(device, ref streaming.loader, request)
            }
        }

        if let device = streaming.uploads.device where not capturing and not completed
        {
            let gpu: IDevice = device
            for part in parts where part.mapped
            {
                try gpu.flushBuffer(part.mapped.buffer, 0, part.bytes.count)
            }
        }

        for pass in 2 where not completed
        {
            let color = pass == 0
            if color ? not image.colorUse : not image.dataUse
            {
                continue
            }

            let format      = color ? top.format.srgbVariant() : top.format
            let replacement = ref replacements[pass]
            if not top.levels
            {
                let payload = parts[0].bytes[#sizeof(StreamedLevels) until parts[0].bytes.count]
                if replacement.texture.isValid()
                {
                    // The payload is the first level alone: the device builds the others.
                    try .device.writeTexture({replacement.texture}, payload)
                    if let device = streaming.uploads.device
                    {
                        try device.generateStreamedMipmaps(replacement.texture)
                    }
                }
                else
                {
                    replacement.texture = try .createMaterialTexture({width: top.width, height: top.height, format: format}, payload)
                }
            }
            else
            {
                // The new texture holds the delivered levels, then those the old one held.
                let old = color ? .colorTextures[index] : .dataTextures[index]
                if not replacement.texture.isValid()
                {
                    replacement.texture = try .createMaterialTexture({width: top.width, height: top.height, format: format, levels: delivered + held}, [])
                    if top.normalZ
                    {
                        replacement.normalZ.texture = try .createMaterialTexture({width: top.width, height: top.height, format: .Bc4, levels: delivered + held}, [])
                    }
                }

                var level = 0_u32
                for part, i in parts
                {
                    let head = heads[i]
                    if let upload = part.mapped
                    {
                        let device = unwrap streaming.uploads.device
                        var end    = part.bytes.count
                        for local in head.levels
                        {
                            let width  = Math.max(head.width >> local, 1)
                            let height = Math.max(head.height >> local, 1)
                            let size   = format.byteCount(width, height)
                            let blue   = head.normalZ ? TextureFormat.Bc4.byteCount(width, height) : 0
                            let split = local >= head.colorFirst
                            end -= size + blue + (split ? size : 0)
                            let offset = split and color ? end + size : end
                            if not capturing
                            {
                                upload.submitted = device.graphicsSubmitted() + 1
                            }

                            try device.writeTextureFromBuffer({replacement.texture, level, 0, 0}, upload.buffer, offset, hostWrittenSource: true)
                            if blue
                            {
                                try device.writeTextureFromBuffer({replacement.normalZ.texture, level, 0, 0}, upload.buffer, end + size, hostWrittenSource: true)
                            }

                            level += 1
                        }

                        continue
                    }

                    var offset = cast(u64, #sizeof(StreamedLevels))
                    for local in head.levels
                    {
                        let width  = Math.max(head.width >> local, 1)
                        let height = Math.max(head.height >> local, 1)
                        let size   = format.byteCount(width, height)
                        let blue   = top.normalZ ? TextureFormat.Bc4.byteCount(width, height) : 0
                        let split  = local >= head.colorFirst
                        let stride = size + blue + (split ? size : 0)
                        if offset + stride > part.bytes.count or
                           Math.max(top.width >> level, 1) != width or
                           Math.max(top.height >> level, 1) != height
                        {
                            fail Errors.InvalidFormatError{"a streamed image delivered levels that do not match its texture"}
                        }

                        let plane = split and color ? offset + size : offset
                        try .device.writeTexture({replacement.texture, level, 0, 0}, part.bytes[plane until plane + size])
                        if blue
                        {
                            try .device.writeTexture({replacement.normalZ.texture, level, 0, 0}, part.bytes[offset + size until offset + stride])
                        }

                        offset += stride
                        level  += 1
                    }
                }

                if held
                {
                    try .device.copyTextureLevels(old, 0, replacement.texture, delivered, held)
                    if top.normalZ
                    {
                        try .device.copyTextureLevels(image.normalZ.texture, 0, replacement.normalZ.texture, delivered, held)
                    }
                }
            }
        }

        if capturing
        {
            let source = image.stage == .Whole ? image.whole : image.requests[first]
            image.transfer = {sequence: streaming.uploads.device!.transferSequence(), from: image.resident,
                              first: first, source: source, format: top.format, textures: replacements}
            return false
        }

        var publications: Array!{Streaming.ReadProfile}
        if streaming.loader.profileCapture?.isRecording() orelse false
        {
            for part in parts
            {
                let request = image.stage == .Whole ? image.whole : image.requests[part.first]
                let profile = streaming.loader.readyProfile(request, "Publish streamed texture")
                if profile.work.capture
                {
                    publications.add(profile)
                }
            }
        }

        try .describeImageReplacements(ref replacements)

        .swapImageTextures(index, replacements)
        for ref profile in publications
        {
            profile.finish()
        }

        image.format      = top.format
        image.formatKnown = true
        if not image.levels.levelCount
        {
            // Its full chain, built by the device or delivered whole by a cook.
            image.wholeWidth  = top.width
            image.wholeHeight = top.height
        }

        return true
    }

    // Each view consumes its own changes. Retaining the conventional atlas
    // can clear the renderer's list before another view draws its pages.
    mtd retextureCaster(material, slot: u32)
    {
        // The depth pass samples only coverage. A normal or roughness map
        // cannot change the shadow of a masked surface. Filters also read tint.
        let surface = ref .materials[material]
        if not surface.filtersLight and
           ((slot != cast(u32, TextureSlot.BaseColor) and slot != cast(u32, TextureSlot.Opacity)) or
            ShaderKey{surface.key}.alphaMode() != .Mask)
        {
            return
        }

        discard .retexturedCasters.add(material)
        if .shadows.virtual.serial
        {
            discard .shadows.virtual.retextured.add(material)
        }

        for slot in .views where slot.state and slot.state.shadows.virtual.serial
        {
            discard slot.state.shadows.virtual.retextured.add(material)
        }
    }

    // Publishes both copies of an image once every replacement texture and descriptor is ready.
    mtd swapImageTextures(index: u32, replacements: [..] const ImageReplacement)
    {
        // Each frame reads the material table written in queue order: frames already recorded
        // keep the old entry, which is destroyed once they complete.
        let streaming = unwrap .imageStreaming
        var changedHeight = false
        let publication   = .imagePublication + 1
        for binding in streaming.bindingsOf(index)
        {
            let slot     = binding.slot
            let material = binding.material
            .materials[material].texturesReady = false
            let pass     = isColorSlot(slot) ? 0 : 1
            let entry    = .slotEntry(replacements[pass].entry, slot, ShaderKey{.materials[material].key}.alphaMode())
            if slot >= TextureSlotCount
            {
                let owner = ref .materialTable[material]
                let indexInTable = owner.shaderMaps.x + (slot - TextureSlotCount)
                if .shaderMaps[indexInTable].x != entry
                {
                    .shaderMaps[indexInTable].x = entry
                    for ref dirty in .shaderMapsDirty
                    {
                        dirty.mark(indexInTable)
                    }
                    .imagePublication = publication
                    owner.imagePublication = imagePublicationWords(publication)
                    .markMaterial(material)
                }
                continue
            }

            if slot == cast(u32, TextureSlot.MetallicRoughness) and .materials[material].maps[slot].x != entry
            {
                .materials[material].heightRevision += 1
                changedHeight = true
            }

            let record  = ref .materialTable[material]
            let normal = isNormalSlot(slot)
            let normalZ = normal ? cast(f32, replacements[pass].normalZ.entry.index) : 0
            let normalChanged = normal and record.mappings[slot * 2 + 1].w != normalZ
            if .materials[material].maps[slot].x != entry or normalChanged
            {
                .imagePublication       = publication
                record.imagePublication = imagePublicationWords(publication)
            }

            .materials[material].maps[slot].x = entry
            record.maps[slot].x              = entry
            if normal
            {
                record.mappings[slot * 2 + 1].w = normalZ
            }
            .markMaterial(material)
            if slot != cast(u32, TextureSlot.Reflection)
            {
                .retextureCaster(material, slot)
            }

            if .rayScene.uploaded
            {
                .rayScene.retexture(material, slot, entry, normalZ)
            }
        }

        if replacements[0].texture.isValid()
        {
            .releaseImageTexture(.colorTextures[index], .colorEntries[index])
            .colorTextures[index] = replacements[0].texture
            .colorEntries[index]  = replacements[0].entry
            if not .bakedIrradianceTable.atlas.isEmpty()
            {
                let entry = replacements[0].entry
                .bakedIrradianceTable.publish(index, .isImagePlaceholder(entry) ? 0 : entry.index, true)
            }
        }

        if replacements[1].texture.isValid()
        {
            .releaseImageTexture(.dataTextures[index], .dataEntries[index])
            .dataTextures[index] = replacements[1].texture
            .dataEntries[index]  = replacements[1].entry
            if not .bakedIrradianceTable.atlas.isEmpty()
            {
                let entry = replacements[1].entry
                .bakedIrradianceTable.publish(index, .isImagePlaceholder(entry) ? 0 : entry.index, false)
            }

            let image = ref streaming.images[index]
            .releaseNormalZ(image.normalZ)
            image.normalZ = replacements[1].normalZ
        }

        if changedHeight
        {
            discard .terrainHeightChanges.add(1)
        }
    }

    mtd releaseImageReplacements(replacements: [..] const ImageReplacement)
    {
        for replacement in replacements
        {
            .releaseNormalZ(replacement.normalZ)
            .device.destroyDescriptor(replacement.entry)
            .device.destroyTexture(replacement.texture)
        }
    }

    mtd releaseNormalZ(plane: NormalZBinding)
    {
        if plane.texture.isValid()
        {
            .device.destroyDescriptor(plane.entry)
            .device.destroyTexture(plane.texture)
        }
    }

    // Scene textures own their GPU handles. A neutral placeholder is owned by the shared pool.
    mtd releaseImageTexture(texture: TextureHandle, entry: Descriptor)
    {
        for placeholder in .imagePlaceholders where placeholder.texture.id == texture.id and texture.isValid()
        {
            return
        }

        .device.destroyDescriptor(entry)
        .device.destroyTexture(texture)
    }
}

// Returns the texel that stands for an image bound to `slot` until its levels are resident: what
// a material reads where it has no texture. Black for the emission, the flat normal for a normal
// map, white otherwise.
private func slotPlaceholder(slot: u64)->TexturePlaceholder
{
    if isColorSlot(slot)
    {
        return slot == cast(u64, TextureSlot.Emissive) ? .ColorBlack : .ColorWhite
    }

    return isNormalSlot(slot) ? .DataNormal : .DataWhite
}

// Returns the placeholder that holds the color or data textures of an image of `bindings` while
// it is absent: that of its first such slot. Each material reads the one of its own slot
// ([[Renderer.slotEntry]]).
private func neutralKind(bindings: [..] const ImageBinding, color: bool)->TexturePlaceholder
{
    for binding in bindings where isColorSlot(binding.slot) == color
    {
        return slotPlaceholder(binding.slot)
    }

    return color ? .ColorWhite : .DataWhite
}

private func neutralTexel(kind: TexturePlaceholder)->[..] const u8
{
    const White:  [4] u8 = [255, 255, 255, 255]
    const Black:  [4] u8 = [0, 0, 0, 255]
    const Normal: [4] u8 = [128, 128, 255, 255]
    const Clear:  [4] u8 = [0, 0, 0, 0]
    switch #complete kind
    {
    case .ColorWhite, .DataWhite: return White
    case .ColorBlack: return Black
    case .DataNormal: return Normal
    case .DataClear: return Clear
    }
}
