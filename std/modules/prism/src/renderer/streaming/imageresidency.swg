#global public

using Core, Core.Math, Core.Math.Geometry

// Residency of streamed images (std.prism.024): which levels each image keeps on the GPU.
//
// Each frame measures, for every streamed image its draws read, how many screen pixels one unit
// of texture coordinates covers at most (its demand) and how much of the screen its draws cover.
// The next frame turns them into priorities: a level is needed as much as its texels are
// magnified on screen, so the levels of a near, large image come before those of a far one, and
// an image no draw read waits behind every visible one. A plan then gives each image the finest
// level it keeps, most needed levels first, within a budget of GPU memory: the tails always,
// then the finer levels while they fit. Levels within the plan are requested, the others
// cancelled; a level beyond the plan stays resident until its memory is needed, then goes, the
// least needed first (ties: the least recently raised), never a tail.

// Demand of an image no draw of the last frame read: below every visible image.
internal const UnseenDemand = -32_f32

// Demand of an image its caller paused: below every other image.
internal const PausedDemand = -64_f32

// Bounds of a measured demand: from a 256th of a pixel to 64K pixels per texture unit.
internal const MinDemand = -8_f32
internal const MaxDemand = 16_f32

// A visible binding without mip filtering needs the authored base regardless of its footprint.
internal const BaseLevelDemand = MaxDemand + 1

// Advantage of a resident level in the plan, so that levels do not trade places for a small
// change of the view: a non-resident level replaces it only when needed twice as much.
internal const ResidentBonus = 1_f32

// One streamed image a material reads.
internal struct ImageUse
{
    image:      u32      // Index of the image.
    slot:       u32      // Material slot that reads it.
    texCoord:   u32      // Coordinate set it reads.
    scale:      f32      // Axis of the transformed footprint that sets the filtered mip.
    indirect:   bool     // A terrain layer owns the binding. This usage contributes demand only.
    projection: f32      // Minimum local density of triplanar coordinates, in texture units per meter.
    baseOnly:   bool     // The sampler reads the first level of the bound texture.
}

// One material slot that reads a streamed image.
internal struct ImageBinding
{
    material: u32
    slot:     u32
}

// One finer level of an image the plan weighs.
internal struct PlanStep
{
    priority: f32
    image:    u32
    level:    u32
}

// One raise of the resident levels of an image the current frame makes.
internal struct PlannedRaise
{
    image:     u32     // Index of the image.
    first:     u32     // Its first resident level after the raise.
    partFirst: u32     // First of its parts in `ImageStreaming.parts`, largest level first.
    partCount: u32
    uploadBytes: u64
    baseUploadBytes: u64
    residentBytes: u64      // Logical bytes of the replacement after publication.
    baseResidentBytes: u64  // Logical bytes when only the coarsest delivery is admitted.
    fallback: bool     // Used only if the preferred uploads left enough allowance.
}

// One ready delivery eligible for the upload budget.
internal struct ImageDelivery
{
    priority: f32
    image:    u32
    first:    u32     // First level in this delivery.
    end:      u32     // First level after it.
    raise:    u32 = Swag.U32.Max     // Index of the raise already planned for this image, if any.
}

// One candidate for eviction, ordered by need, age and image index.
internal struct PlannedDrop
{
    priority:    u32     // Ordered bits of the level's priority.
    raisedFrame: u64
    image:       u32
}

internal impl ImageStreaming
{
    mtd resetDemand()
    {
        if let planner = .planner
        {
            planner.demandFrame += 1
            planner.demanded.clear()
            return
        }

        for index in .active.items
        {
            let image = ref .images[index]
            image.demand   = UnseenDemand
            image.coverage = 0
        }
    }

    // A retry already in the read queue will claim its workspace when its
    // bytes reach the decoder. Keep it in the plan without holding real RAM
    // across I/O. Decoding and ready deliveries already have a cook charge.
    func plannedRetryBytes(state: Streaming.RequestState, bytes: u64)->u64
        => state == .Queued or state == .Reading or state == .Waiting ? bytes : 0

    // Reads ready headers and settles whole images that could not be loaded.
    mtd readDeliveries()
    {
        let capped = .uploads.device != null
        var pendingBytes = 0_u64
        var retiredImages: Array!{u32}
        .cookRetries.clear()
        .keys.clear()
        for index in .active.items
        {
            let image = ref .images[index]
            switch image.stage
            {
            case .Header:
                switch .loader.state(image.head)
                {
                case .Ready:
                    if not capped
                    {
                        .readHeader(image)
                    }
                    else
                    {
                        .queueRead(index, true)
                    }

                case .Failed, .Released:
                    .headerFailed(image)

                default:
                    break
                }

            case .Whole:
                let state = .loader.state(image.whole)
                pendingBytes = Cook.addWorkingBytes(pendingBytes, plannedRetryBytes(state, image.retryBytes), 1)
                if state == .Ready
                {
                    let data = .loader.data(image.whole)
                    if data.count >= #sizeof(StreamedLevels)
                    {
                        let head = readLevelsHeader(data)
                        if head.retryBytes and not head.width
                        {
                            .stop(image)
                            image.retryBytes = head.retryBytes
                            image.stage = .WaitingCook
                        }
                    }
                }
                else if state == .Failed or state == .Released
                {
                    // A failed shared source leaves the other copies free to try their own bytes.
                    let kind  = .loader.requestFailure(image.whole).kind
                    let retry = not image.retriedRead and (kind == .Read or kind == .OtherSource)
                    let repairing = image.repairing
                    .stop(image)
                    if retry
                    {
                        image.repairing = repairing
                        .requestWhole(image, retry: true)
                    }
                    else
                    {
                        image.retryBytes = 0
                        image.stage = .Failed
                        if image.decodedImage
                        {
                            image.stage = .Idle
                            image.demand = UnseenDemand
                            image.coverage = 0
                            retiredImages.add(index)
                        }
                    }
                }

            case .WaitingCook:
                if let source = image.pendingImage
                {
                    let pixels = source.scene.hasValue() ? ref source.scene.get()!.images[source.index] : ref source.image
                    let count = cast(u64, pixels.width) * cast(u64, pixels.height)
                    let bytes = Cook.addWorkingBytes(0, count, source.color and source.data ? 48 : 32)
                    let memory = Cook.reserveProcessCookMemory(bytes, .decodeBudget, .Textures)
                    if memory.hasValue()
                    {
                        .queueDecodedImage(image, source, memory)
                    }
                    else
                    {
                        Cook.waitForCookMemory(.Textures)
                    }
                    continue
                }

                if image.retryBytes and image.priority > 0 and image.demand != UnseenDemand and .cache
                {
                    .cookRetries.add((cast(u64, ~orderedBits(.headPriority(image))) << 32) | index)
                }

            case .Levels, .Complete:
                .advancePackRepair(image)
                .advanceMip0(image)

            default:
                break
            }
        }

        for index in retiredImages
        {
            .active.remove(index)
            .imageCount -= 1
        }
        if not retiredImages.isEmpty() and .active.items.isEmpty()
        {
            .loader.setStagingReuse(false)
        }

        // Recheck headroom without reading any files, and wake every image that fits, the most urgent first.
        if let cache = .cache where not .cookRetries.isEmpty()
        {
            let room = Cook.availableCookMemory(cache.options.cookMemoryBudget, .Textures)
            var left = room - Math.min(room, pendingBytes)
            var refused = false
            Slice.sort(.cookRetries.toSlice())
            for key in .cookRetries
            {
                let image = ref .images[cast(u32, key & 0xFFFF_FFFF)]
                if image.retryBytes > left
                {
                    // An image held back by those just woken only waits for its turn.
                    refused = refused or image.retryBytes > room
                    continue
                }

                left -= image.retryBytes
                .requestWhole(image, retry: true)
            }

            if refused
            {
                Cook.waitForCookMemory(.Textures)
            }
        }

        Slice.sort(.keys.toSlice())
        for key in .keys
        {
            if .untimed ? .headersRead >= ImageHeadersPerFrame : .headerMicros >= .stageMicros()
            {
                break
            }

            var timer: Time.Stopwatch
            if not .untimed
            {
                timer.start()
            }

            .readHeader(ref .images[key & 0xFFFF_FFFF])
            .headerMicros += timer.elapsedMicroseconds()
            .headersRead  += 1
        }
    }

    // Returns how much the screen needs image `image`: its demand, its coverage, and its
    // caller's priority as a factor on the demand. A level of side `s` is needed as much as
    // `need - log2(s)`: positive when the screen shows it magnified.
    mtd const need(image: *const StreamedImage)->f32
    {
        if image.priority <= 0
        {
            return PausedDemand
        }

        return image.demand + image.coverage + Math.log2(image.priority)
    }

    // Reports whether an image holds every level its plan gives it.
    mtd const isSettled(image: *const StreamedImage)->bool
    {
        if image.repairing or image.retryBytes
        {
            return false
        }

        switch image.stage
        {
        case .Complete, .Failed, .Dormant: return true
        case .Levels, .Paused: return image.resident <= image.target and image.mip0State == .Idle
        default: return false
        }
    }

    // Reports whether an image has no level yet and reads its first ones from a cooked pack or a
    // KTX2 file, or looks for that pack. A cook lasts too long to count.
    mtd const awaitsFirstLevel(index: u32)->bool
    {
        let image = ref .images[index]
        if image.priority <= 0 or image.repairing or image.retryBytes or image.readFailures
        {
            return false
        }

        return image.stage == .Header or (image.stage == .Levels and image.resident >= image.levels.levelCount)
    }

    // Reports whether an image waits for a level it requested.
    mtd const isLoading(image: *const StreamedImage)->bool
    {
        for request in image.requests where request.isValid()
        {
            return true
        }

        return false
    }

    mtd const plansLevels(image: *const StreamedImage)->bool
    {
        return image.levels.levelCount != 0 and
               (image.stage == .Levels or image.stage == .Complete or image.stage == .Paused)
    }

    // Reports whether an image can drop its finest resident level: it streams by level and holds
    // levels finer than its tail that its plan no longer gives it. `dropTo` stands for the
    // levels the current frame already dropped.
    mtd const canDrop(image: *const StreamedImage)->bool => .plansLevels(image) and image.dropTo < image.target

    // Returns the delivery format used to reserve bytes before the levels arrive.
    mtd const expectedFormat(image: *const StreamedImage)->TextureFormat
    {
        if image.formatKnown
        {
            return image.format
        }

        if image.pack
        {
            return image.packFormat
        }

        return image.levels.format
    }

    // Returns the GPU bytes of levels `first` until `end` of an image in `format`, over all its
    // textures.
    mtd const rangeBytes(image: *const StreamedImage, format: TextureFormat, first, end: u32)->u64
    {
        var result = 0_u64
        for level in first until end
        {
            result += streamedLevelBytes(format, image.levels.levelWidth(level), image.levels.levelHeight(level), image.levels.normalZ)
        }

        return result * copiesOf(image)
    }

    // Updates the GPU bytes an image holds after a change of its resident levels.
    mtd account(image: *StreamedImage)
    {
        var bytes = 0_u64
        if image.levels.levelCount
        {
            bytes = .rangeBytes(image, image.format, image.resident, image.levels.levelCount)
        }
        else if image.formatKnown
        {
            bytes = .wholeBytes(image, image.wholeWidth, image.wholeHeight, image.format, image.normalZ.texture.isValid())
        }

        let wasWhole = image.residentWhole ? image.residentBytes : 0
        let isWhole  = bytes != 0 and not image.levels.levelCount
        .wholeResidentBytes = .wholeResidentBytes - wasWhole + (isWhole ? bytes : 0)
        .residentBytes      = .residentBytes - image.residentBytes + bytes
        image.residentBytes = bytes
        image.residentWhole = isWhole
    }

    // A whole image holds the full mip chain the device builds.
    mtd const wholeBytes(image: *const StreamedImage, width, height: u32, format: TextureFormat, normalZ: bool)->u64
    {
        var w     = width
        var h     = height
        var bytes = streamedLevelBytes(format, 1, 1, normalZ)
        while w > 1 or h > 1
        {
            bytes += streamedLevelBytes(format, w, h, normalZ)
            w     = Math.max(w >> 1, 1)
            h     = Math.max(h >> 1, 1)
        }

        return bytes * copiesOf(image)
    }

    mtd const wholeDeliveryBytes(image: *const StreamedImage, data: [..] const u8)->u64
    {
        if data.count < #sizeof(StreamedLevels)
        {
            return 0
        }

        var head: StreamedLevels
        Memory.copy(ref head, data.buffer, #sizeof(StreamedLevels))
        return .wholeBytes(image, head.width, head.height, head.format, head.normalZ)
    }

    // Plans the finest level each image keeps within `budget` bytes of GPU memory. The bytes no
    // plan can take back come first: whole images, failed ones, and the tails, resident or not.
    // Then the finer levels of every image, most needed first, a resident level counting as
    // needed twice as much: each is taken while it fits, and an image whose next level does not
    // fit takes no finer one. Also sums the bytes of resident levels beyond their plan.
    mtd plan(budget: u64)
    {
        var fixed = 0_u64
        var tails = 0_u64
        for index in .active.items
        {
            let image = ref .images[index]
            if .plansLevels(image)
            {
                tails += .rangeBytes(image, .expectedFormat(image), image.tailFirst, image.levels.levelCount)
                image.target = image.tailFirst
            }
            else if image.stage == .Whole
            {
                fixed += Math.max(image.residentBytes, .wholeDeliveryBytes(image, .loader.data(image.whole)))
            }
            else if image.stage != .Idle and image.stage != .Header
            {
                fixed += image.residentBytes
            }
        }

        fixed += tails
        .tailBytes = tails
        .minimumResidentBytes = fixed
        .steps.clear()
        if fixed < budget
        {
            .planDetailSteps()
        }

        // Most needed first; among equals, in the order they were listed.
        .keys.clear()
        for step, index in .steps
        {
            .keys.add((cast(u64, ~orderedBits(step.priority)) << 32) | index)
        }

        Slice.sort(.keys.toSlice())
        var room = budget > fixed ? budget - fixed : 0
        for key in .keys
        {
            let step  = .steps[key & 0xFFFF_FFFF]
            let image = ref .images[step.image]
            if step.level + 1 != image.target
            {
                continue
            }

            let bytes = .rangeBytes(image, .expectedFormat(image), step.level, step.level + 1)
            if bytes <= room
            {
                image.target = step.level
                room         -= bytes
            }
        }

        .evictable = 0
        for index in .active.items
        {
            let image = ref .images[index]
            image.dropTo = image.resident
            if .canDrop(image)
            {
                .evictable += .rangeBytes(image, image.format, image.resident, image.target)
            }
        }
    }

    // Enumerates detail only when the tails and whole images leave room.
    mtd planDetailSteps()
    {
        for index in .active.items where .plansLevels(ref .images[index])
        {
            let image = ref .images[index]
            for step in image.tailFirst
            {
                let level    = image.tailFirst - 1 - step
                let resident = level >= image.resident
                if level == 0 and image.pack and not image.mip0Pack and not resident
                {
                    break
                }

                // A paused image reads no detail, even while it reads its tail again.
                if image.priority <= 0 and not resident
                {
                    break
                }

                let priority = .levelPriority(image, level, 1)

                // Keep spare resident detail when it fits. Read new detail only when a view
                // needs it, with one finer mip for filtering across a level boundary.
                if .viewDemandOnly and not resident and image.demand != BaseLevelDemand and (image.demand == UnseenDemand or priority < -1)
                {
                    break
                }

                let ranked = priority + (resident ? ResidentBonus : 0)
                .steps.add(PlanStep{ranked, cast(u32, index), level})
            }
        }
    }

    // A loader can only prioritize work it has received. Rank headers and the next
    // missing levels before either admission cap, including reads mapped by the device.
    mtd queueRead(index: u32, base: bool, level: u32 = 0)
        where ends .keys
    {
        let image  = ref .images[index]
        let detail = base ? 0 : .levelPriority(image, level, 1)
        let rank   = StreamingUpload.rank(image.demand != UnseenDemand or (base and image.handoffRefs), base, image.coverage, image.priority, detail)
        let priority = base ? rank + .baseBoost(image) : rank
        .keys.add((cast(u64, ~orderedBits(priority)) << 32) | index)
    }

    // Brings the requests of a streamed image in line with its plan: cancels the levels finer
    // than its target, follows the demand, and requests the levels missing.
    mtd updateRequests(image: *StreamedImage, index: u32)
        where ends .keys
        where ends .loader
    {
        for level in image.target where image.requests[level].isValid()
        {
            .loader.release(image.requests[level])
            image.requests[level] = {}
        }

        .followDemand(image)
        let level = .missingLevel(image)
        if level == NoLevel
        {
            return
        }

        if .uploads.device or .viewDemandOnly
        {
            .queueRead(index, level == image.tailFirst, level)
        }
        else
        {
            .requestLevels(image, index)
        }
    }

    // Gives the requests of an image the priorities of its current demand when it changed by
    // more than a fraction of a level since they were given.
    mtd followDemand(image: *StreamedImage)
    {
        if Math.abs(.need(image) - image.urgency) > 0.25
        {
            .refreshPriorities(image)
        }
    }

    // Gives the requests of an image the priorities of its current demand.
    mtd refreshPriorities(image: *StreamedImage)
    {
        image.urgency = .need(image)
        .loader.setPriority(image.head, .headPriority(image))
        .loader.setPriority(image.whole, .headPriority(image))
        for request, level in image.requests where request.isValid()
        {
            let count = level == image.tailFirst and image.resident == image.levels.levelCount ? image.levels.levelCount - image.tailFirst : 1
            .loader.setPriority(request, .levelPriority(image, cast(u32, level), count))
        }
    }

    // Apply the shared scheduler's screen coverage ranking before the upload budget can
    // filter out visible base data. Keep the read order for background prefetches.
    mtd const baseUploadPriority(image: *const StreamedImage)->f32
    {
        if image.demand == UnseenDemand and not image.handoffRefs
        {
            return .headPriority(image)
        }

        return TailPriority + .baseBoost(image) + StreamingUpload.rank(true, true, image.coverage, image.priority, 0)
    }

    // Selects ready image uploads by priority and groups the selected levels of each image
    // into one texture replacement. Returns the bytes to free before writing the uploads.
    //
    // The budget bounds what a frame starts. An image stays in the plan until its textures are made and its copy is
    // over, which takes several frames: counted again in each, one 4K level would hold back all the others.
    mtd planRaises(uploadBudget, memoryBudget: u64)->u64
    {
        func compare(left, right: *const ImageDelivery)->s32
        {
            if left.priority != right.priority
            {
                return right.priority <=> left.priority
            }

            return left.image <=> right.image
        }

        .raises.clear()
        .parts.clear()
        .ready.clear()
        .ready.initialize(ref compare)
        for index in .active.items
        {
            let image = ref .images[index]
            if image.stage == .Whole and .loader.state(image.whole) == .Ready
            {
                .ready.push(ImageDelivery{priority: .baseUploadPriority(image), image: index})
            }
            else if image.stage == .Levels
            {
                .queueLevel(index, image.resident, Swag.U32.Max)
            }
        }

        var resident = .residentBytes
        var gpu      = 0_u64

        // Bytes copied and bytes whose textures a worker starts to make. Without a worker, an image copies at once.
        var spent = [0_u64, .uploads.device ? 0_u64 : uploadBudget]
        var fallback: PlannedRaise
        var fallbackVisits = 0_u32
        while not .ready.isEmpty()
        {
            if Math.min(spent[0], spent[1]) >= uploadBudget and not .raises.isEmpty()
            {
                if fallback.fallback or fallbackVisits >= 64
                {
                    break
                }

                fallbackVisits += 1
            }

            let delivery = .ready.pop()
            let image    = ref .images[delivery.image]
            let whole    = image.stage == .Whole
            let request  = whole ? image.whole : image.requests[delivery.first]
            let data     = .loader.data(request)
            let mapped   = not whole and image.mapped.count and image.mapped[delivery.first]
            let head = mapped ? StreamedLevels{format: image.packFormat, colorFirst: colorMipFirst(image.cook.splitColor, delivery.first)} : readLevelsHeader(data)
            let bytes = whole ? .wholeBytes(image, head.width, head.height, head.format, head.normalZ) : .rangeBytes(image, head.format, delivery.first, delivery.end)
            let payload = mapped ? data.count : data.count - Math.min(data.count, #sizeof(StreamedLevels))
            let incoming = head.colorFirst != Swag.U32.Max ? bytes : payload * copiesOf(image)
            let held     = whole ? 0_u64 : image.residentBytes
            let tail = delivery.end == image.levels.levelCount
            let started = .startedLevel(image)
            let waiting = started != NoLevel and delivery.first >= started and .awaitsDevice(image)
            let charge  = waiting ? 0_u64 : incoming
            let stage   = cast(u64, .uploads.device and not image.preparation ? 1 : 0)
            if charge and spent[stage] and charge > uploadBudget - Math.min(spent[stage], uploadBudget)
            {
                // A failed allocation or a pending transfer can leave all of this allowance
                // unused. Keep one independent base ready to use it, without planning drops
                // for both alternatives.
                if not fallback.fallback and (whole or tail) and incoming <= uploadBudget
                {
                    fallback = {image: delivery.image, first: delivery.first, uploadBytes: incoming,
                                residentBytes: held + bytes, baseResidentBytes: held + bytes, fallback: true}
                }

                continue
            }

            let kept = resident - .evictable
            if not whole and not tail and kept + gpu + bytes > memoryBudget
            {
                continue
            }

            // A whole replacement uploads every level and frees the previous allocation on publication.
            if whole
            {
                resident -= image.residentBytes
            }

            spent[stage] += charge
            gpu          += bytes
            var raise = delivery.raise
            if raise == Swag.U32.Max
            {
                raise = cast(u32, .raises.count)
                .raises.add(PlannedRaise{image: delivery.image, first: delivery.first, baseUploadBytes: incoming,
                                         residentBytes: held, baseResidentBytes: held + bytes})
            }
            else
            {
                .raises[raise].first = delivery.first
            }

            .raises[raise].uploadBytes   += incoming
            .raises[raise].residentBytes += bytes
            if not whole and (started != NoLevel ? delivery.first > started : spent[stage] < uploadBudget)
            {
                .queueLevel(delivery.image, delivery.first, raise)
            }
        }

        if fallback.fallback
        {
            .raises.add(fallback)
        }

        // Assemble each replacement, largest level first, after the budget has been shared.
        for ref raise in .raises
        {
            let image = ref .images[raise.image]
            raise.partFirst = cast(u32, .parts.count)
            if image.stage == .Whole
            {
                .parts.add({bytes: .loader.data(image.whole)})
            }
            else
            {
                let end = Math.min(image.resident, image.tailFirst + 1)
                for level in raise.first until end
                {
                    let data   = .loader.data(image.requests[level])
                    let mapped = image.mapped.count ? image.mapped[level] : null
                    let count  = level == image.tailFirst ? image.levels.levelCount - level : 1
                    .parts.add({data, mapped, level, count})
                }
            }

            raise.partCount = cast(u32, .parts.count) - raise.partFirst
        }

        let total = resident + gpu
        return total > memoryBudget ? total - memoryBudget : 0
    }

    // Returns the finest level of the raise that `image` already started, or `NoLevel`. Its textures keep that range, so
    // finer levels wait for the next raise.
    mtd const startedLevel(image: *const StreamedImage)->u32
    {
        if image.transfer.sequence and not image.transfer.dropping and image.transfer.serves(image)
        {
            return image.transfer.first
        }

        if image.preparation and not image.preparingDrop and image.preparingFrom == image.resident and image.preparingFirst >= image.target
        {
            return image.preparingFirst
        }

        return NoLevel
    }

    // Returns whether the started raise of `image` only waits, for its copy to end or for a worker to make its textures.
    mtd const awaitsDevice(image: *const StreamedImage)->bool
        => image.transfer.sequence != 0 or (image.preparation?.isPending() orelse false)

    // Only the next coarser prerequisite exposes a finer level to the upload budget.
    mtd queueLevel(index, end, raise: u32)
        where ends .ready
    {
        let image = ref .images[index]
        if end <= image.target
        {
            return
        }

        let first   = end == image.levels.levelCount ? image.tailFirst : end - 1
        let request = image.requests[first]
        if not request.isValid()
        {
            return
        }

        switch .loader.state(request)
        {
        case .Ready:
            let visibleTail = end == image.levels.levelCount and (image.demand != UnseenDemand or image.handoffRefs)
            let priority    = visibleTail ? .baseUploadPriority(image) : .levelPriority(image, first, end - first)
            .ready.push(ImageDelivery{priority, index, first, end, raise})

        case .Failed, .Released:

            // A ready prefix can still be published. Retry the failure on the next frame.
            if raise == Swag.U32.Max
            {
                .levelsFailed(image, first)
            }

        default:
            break
        }
    }

    // Records which streamed images each material of `scene` reads, and how many texture units
    // a local unit of each primitive spans in its coordinate sets, for the demand of each frame.
    // Primitives and any supplied densities are listed in the renderer's mesh order.
    mtd describeScene(scene: *const Scene, imageFirst: u32 = 0, materialFirst: u32 = 0, primitiveFirst: u32 = 0,
                      texelScales: [..] const ([4] f32) = [])
    {
        while .bindingFirst.count <= imageFirst
        {
            .bindingFirst.add(cast(u32, .bindings.count))
        }

        .bindingFirst.resize(.images.count + 1)
        while .useFirst.count <= materialFirst
        {
            .useFirst.add(cast(u32, .uses.count))
        }

        func compareUses(left, right: ImageUse)->s32
        {
            if left.image != right.image
            {
                return left.image <=> right.image
            }

            return left.slot <=> right.slot
        }

        for ref material, index in scene.materials
        {
            .useFirst[materialFirst + index] = cast(u32, .uses.count)
            .describeMaterialImages(scene, material, imageFirst, false, 0)
            for layer in material.terrain.layers where layer != NoMaterial
            {
                .describeMaterialImages(scene, ref scene.materials[layer], imageFirst, true, material.terrain.triplanarPeriod)
            }

            // Combine the demand of slots reading one image during each draw.
            let first = .useFirst[materialFirst + index]
            Slice.sort(.uses.toSlice()[first until .uses.count], ref compareUses)
            .useFirst.add(cast(u32, .uses.count))
        }

        // Group the same slots by image for texture replacement and placeholder selection.
        for index in imageFirst until .images.count
        {
            .bindingFirst[index + 1] += .bindingFirst[index]
        }

        .bindings.resize(.bindingFirst[.images.count])
        var next: Array!{u32}
        next.add(.bindingFirst.toSlice()[imageFirst until .bindingFirst.count])
        for material in materialFirst until materialFirst + scene.materials.count
        {
            for index in .useFirst[material] until .useFirst[material + 1] where not .uses[index].indirect
            {
                let use   = .uses[index]
                let local = use.image - imageFirst
                .bindings[next[local]] = {cast(u32, material), use.slot}
                next[local] += 1
            }
        }

        if not materialFirst
        {
            .projections.add(scene.decals.toSlice())
        }

        .texelScales.resize(primitiveFirst)
        if texelScales.count
        {
            .texelScales.add(texelScales)
            return
        }

        // A decoded image is delivered as a whole image and has no mip-demand
        // decisions. Avoid scanning every vertex for UV density just for it.
        var fileBacked = false
        for index in imageFirst until .images.count where .images[index].stage != .Idle and not .images[index].decodedImage
        {
            fileBacked = true
            break
        }

        for mesh in scene.meshes
        {
            for primitive in mesh.primitives
            {
                .texelScales.add(fileBacked ? coordinateScales(primitive) : [0, 0, 0, 0])
            }
        }
    }

    private mtd describeMaterialImages(scene: *const Scene, material: *const Material, imageFirst: u32, indirect: bool, triplanarPeriod: u32)
    {
        let density = triplanarPeriod != 0 ? 1.0 / cast(f32, triplanarPeriod) : 0
        let count = indirect ? cast(u64, TextureSlot.Normal) + 1 : TextureSlotCount + material.shaderTextures.count
        for slot in count
        {
            let reference = slot < TextureSlotCount ? material.textures[slot] : material.shaderTextures[slot - TextureSlotCount]
            let local = scene.imageOf(reference)
            if local >= scene.images.count
            {
                continue
            }

            let image = imageFirst + local
            if image >= .images.count or .images[image].stage == .Idle
            {
                continue
            }

            if slot == cast(u32, TextureSlot.Opacity) and material.alphaMode != .Opaque
            {
                .images[image].opacityUse = true
            }

            let sampler  = samplerDesc(scene.samplerOf(reference))
            let scale    = sampler.mipFilter == .None ? 0 : reference.transform.mipScale(Math.min(sampler.maxAnisotropy, .maxSamplerAnisotropy))
            .uses.add(ImageUse{image, cast(u32, slot), reference.texCoord, scale, indirect, density, scale == 0})
            if not indirect
            {
                .bindingFirst[image + 1] += 1
            }
        }
    }

    mtd const bindingsOf(image: u32)->[..] const ImageBinding
    {
        return .bindings.toSlice()[.bindingFirst[image] until .bindingFirst[image + 1]]
    }

    // Selects the levels to evict, keeping only the next candidate from each image in the heap.
    mtd planDrops(bytes: u64)
        where ends .drops
    {
        if not bytes or not .evictable
        {
            return
        }

        func compare(left, right: *const PlannedDrop)->s32
        {
            if left.priority != right.priority
            {
                return left.priority <=> right.priority
            }

            if left.raisedFrame != right.raisedFrame
            {
                return left.raisedFrame <=> right.raisedFrame
            }

            return left.image <=> right.image
        }

        // A single level often makes enough room. Find it before building the heap.
        var first = PlannedDrop{Swag.U32.Max, Swag.U64.Max, Swag.U32.Max}
        for index in .active.items where .canDrop(ref .images[index])
        {
            let image     = ref .images[index]
            let candidate = PlannedDrop{orderedBits(.levelPriority(image, image.dropTo, 1)), image.raisedFrame, index}
            if compare(ref candidate, ref first) < 0
            {
                first = candidate
            }
        }

        if first.image == Swag.U32.Max
        {
            return
        }

        let image = ref .images[first.image]
        var freed = .rangeBytes(image, image.format, image.dropTo, image.dropTo + 1)
        image.dropTo += 1
        if freed >= bytes
        {
            return
        }

        .drops.clear()
        .drops.initialize(ref compare)
        for index in .active.items where .canDrop(ref .images[index])
        {
            let image = ref .images[index]
            .drops.push(PlannedDrop{orderedBits(.levelPriority(image, image.dropTo, 1)), image.raisedFrame, index})
        }

        while freed < bytes and not .drops.isEmpty()
        {
            var drop  = .drops.pop()
            let image = ref .images[drop.image]
            freed        += .rangeBytes(image, image.format, image.dropTo, image.dropTo + 1)
            image.dropTo += 1
            if .canDrop(image)
            {
                drop.priority = orderedBits(.levelPriority(image, image.dropTo, 1))
                .drops.push(drop)
            }
        }
    }
}

impl ImageStreaming
{
    mtd addDemand(index: u32, scale, coverage: f32)
    {
        if let planner = .planner
        {
            let sample = ref planner.demand[index]
            if sample.frame != planner.demandFrame
            {
                deref sample = {planner.demandFrame, scale, coverage}
                planner.demanded.add(index)
            }
            else
            {
                sample.scale    = Math.max(sample.scale, scale)
                sample.coverage = Math.min(sample.coverage + coverage, 1)
            }
        }
        else
        {
            let image = ref .images[index]
            if image.stage != .Dormant
            {
                image.demand   = Math.max(image.demand, scale)
                image.coverage = Math.min(image.coverage + coverage, 1)
            }
        }
    }
}

// Measures each uploaded UV set from its triangle area relative to local surface area.
// Missing and degenerate sets have zero density.
internal func coordinateScales(primitive: *const Primitive)->[4] f32
{
    var result: #returntype
    let vertices = primitive.positions.count
    if not vertices
    {
        return result
    }

    let coordinates = [primitive.texCoords(), primitive.texCoords(1), primitive.texCoords(2), primitive.texCoords(3)]
    let first       = coordinates[0].count == vertices ? 0_u32 : 1_u32
    var end         = 1_u32
    while end < coordinates.count and coordinates[end].count == vertices
    {
        end += 1
    }

    if first == end
    {
        return result
    }

    var area   = 0_f64
    var mapped = [0_f64, 0, 0, 0]
    for triangle in primitive.triangleCount()
    {
        let a = primitive.indices[triangle * 3]
        let b = primitive.indices[triangle * 3 + 1]
        let c = primitive.indices[triangle * 3 + 2]
        if a >= vertices or b >= vertices or c >= vertices
        {
            continue
        }

        let p = primitive.positions[a]
        area += (primitive.positions[b] - p).cross(primitive.positions[c] - p).length()
        for set in first until end
        {
            let uv = coordinates[set]
            let u = uv[b] - uv[a]
            let v = uv[c] - uv[a]
            mapped[set] += Math.abs(u.x * v.y - u.y * v.x)
        }
    }

    if area > 0
    {
        for set in first until end
        {
            result[set] = cast(f32, Math.sqrt(mapped[set] / area))
        }
    }

    return result
}

// Bounds affine stretch by the Gram row sums as in visibility/shaders/lod.swg.
// Normalize before squaring so both tiny and very large axes stay representable.
internal func largestScale(transform: Matrix4x4)->f32
{
    let m     = transform.m
    var x     = Vector3{m[0, 0], m[0, 1], m[0, 2]}
    var y     = Vector3{m[1, 0], m[1, 1], m[1, 2]}
    var z     = Vector3{m[2, 0], m[2, 1], m[2, 2]}
    let peak  = Vector3.max(x.absolute(), Vector3.max(y.absolute(), z.absolute()))
    let scale = Math.max(peak.x, Math.max(peak.y, peak.z))
    if scale == 0
    {
        return 0
    }

    x /= scale
    y /= scale
    z /= scale
    let xy = Math.abs(x.dot(y))
    let yz = Math.abs(y.dot(z))
    let zx = Math.abs(z.dot(x))
    return scale * Math.sqrt(Math.max(x.dot(x) + xy + zx, Math.max(y.dot(y) + xy + yz, z.dot(z) + yz + zx)))
}

// Returns the textures of an image: one for its color use, one for its data use.
internal func copiesOf(image: *const StreamedImage)->u64 => (image.colorUse ? 1_u64 : 0) + (image.dataUse ? 1_u64 : 0)

// Counts the primary plane and the optional BC4 plane of a streamed mip.
internal func streamedLevelBytes(format: TextureFormat, width, height: u32, normalZ: bool)->u64
{
    let primary = format.byteCount(width, height)
    return primary + (normalZ ? TextureFormat.Bc4.byteCount(width, height) : 0)
}

// Returns the metadata of the levels a decode delivered.
internal func readLevelsHeader(data: [..] const u8)->StreamedLevels
{
    var head: StreamedLevels
    Memory.copy(ref head, data.buffer, #sizeof(StreamedLevels))
    return head
}

impl Renderer
{
    // Sets the bytes of GPU memory the textures of streamed images may hold. Each image keeps
    // its smallest levels (those at most 128 texels on a side) whatever the budget, and the
    // images that do not stream by level (PNG, JPEG) hold their whole chain; the finer levels
    // share what remains, those the screen needs most first. A level beyond what the budget
    // gives an image stays resident until its memory is needed, then the least needed is dropped
    // first. The budget set holds until [[Prism.Renderer.useDeviceMemoryBudgets]]; until then, it
    // follows the memory of the device. [[Prism.Renderer.imageStreamingStats]] reports the
    // minimum planned bytes and any deficit against this budget.
    mtd setImageMemoryBudget(bytes: u64)
    {
        .imageBudgetPending = .imageBudgetPending or bytes != .imageMemoryBudget
        .imageMemoryBudget  = bytes
        .imageBudgetSet     = true
    }
}

internal impl Renderer
{
    // Measures the demand of the streamed images that the draws of the frame may read: for each
    // draw, the screen pixels one unit of the texture coordinates covers at its nearest point,
    // from its box, its transform and the coordinates of its primitive, and the fraction of the
    // screen its box covers, weighted by its output area. Draws of primitives whose geometry
    // is still loading count too, so that their images load beside it.
    mtd measureImageDemand(world: *const RenderWorld, items: [..] const DrawItem, measures: [..] const DrawMeasure, viewProjection: Matrix4x4, eye: Vector3, pixels, screenArea, weight: f32)
    {
        let streaming = .imageStreaming
        if not streaming
        {
            return
        }

        .measureIrradianceDemand(streaming, world, viewProjection, eye, pixels, screenArea, weight)
        if streaming.uses.isEmpty()
        {
            return
        }

        for item, number in items where item.primitive < .primitives.count and item.primitive < streaming.texelScales.count
        {
            let material = .primitives[item.primitive].material
            if material + 1 >= streaming.useFirst.count or streaming.useFirst[material] == streaming.useFirst[material + 1]
            {
                continue
            }

            // The pixels one local unit covers at the nearest point of the box, and the share of
            // the screen the box covers.
            let view = measures[number]
            if view.seen
            {
                .addImageDemand(streaming, item.primitive, view.scale, view.coverage * weight)
            }
        }

        if streaming.projections.isEmpty()
        {
            return
        }

        let frustum = Frustum3.fromMatrix(viewProjection)
        let cube    = Bounds{{-1, -1, -1}, {1, 1, 1}}
        let depth   = cameraLodDepth(viewProjection)
        for projection in streaming.projections
        {
            let box = cube.transformed(projection.boxToWorld)
            if not frustum.intersects({min: box.min, max: box.max})
            {
                continue
            }

            let offset   = box.center() - eye
            let extent   = box.size() * 0.5
            let distance = Math.max(lodDistance(offset, extent, depth), 0.0001)
            let radius   = extent.length()
            let span     = pixels * radius / Math.max(offset.length(), radius)
            let coverage = Math.min(Math.ConstF32.Pi * span * span / screenArea, 1)
            let width    = projection.boxToWorld.transformDirection({0, 0, 2}).length()
            let height   = projection.boxToWorld.transformDirection({0, 2, 0}).length()
            let scale    = pixels * Math.max(width, height) / distance
            .addMaterialDemand(streaming, projection.material, [1, 1, 1, 1], scale, coverage * weight)
        }
    }

    mtd addImageDemand(streaming: *ImageStreaming, primitive: u32, scale, coverage: f32)
    {
        .addMaterialDemand(streaming, .primitives[primitive].material, streaming.texelScales[primitive], scale, coverage)
    }

    // Raises the demand of the streamed images of a material where one
    // local unit covers `scale` screen pixels, and adds `coverage` to the share of the screen they
    // cover, but for the textures the view binds itself. The bias of the settings asks for as many levels less.
    mtd addMaterialDemand(streaming: *ImageStreaming, material: u32, scales: [4] f32, scale, coverage: f32)
    {
        if material + 1 >= streaming.useFirst.count
        {
            return
        }

        let uses        = streaming.uses.toSlice()[streaming.useFirst[material] until streaming.useFirst[material + 1]]
        let materialKey = cast(u64, material) << 32
        let mipBias     = .settings.textures.mipBias
        var index       = 0_u64
        while index < uses.count
        {
            let imageIndex = uses[index].image
            var demand     = UnseenDemand
            while index < uses.count and uses[index].image == imageIndex
            {
                let use = ref uses[index]
                index += 1
                if .viewSlots.contains(materialKey | use.slot)
                {
                    continue
                }

                let texels = Math.max(scales[Math.min(use.texCoord, 3)], use.projection) * use.scale
                let level  = use.baseOnly ? BaseLevelDemand : Math.clamp(Math.log2(scale / (texels > 0 ? texels : 1)) - mipBias, MinDemand, MaxDemand)
                demand = Math.max(demand, level)
            }

            if demand == UnseenDemand
            {
                continue
            }

            streaming.addDemand(imageIndex, demand, coverage)
        }
    }

    // The GPU culls repeated meshes by primitive, which loses their distinct atlas bindings.
    // Measure the sparse set of baked placements against the view for both culling modes.
    private mtd const measureIrradianceDemand(streaming: *ImageStreaming, world: *const RenderWorld, viewProjection: Matrix4x4, eye: Vector3, pixels, screenArea, weight: f32)
    {
        let bindings = .bakedIrradianceTable.demand.toSlice()
        if not bindings.count or world.irradianceSlots.isEmpty()
        {
            return
        }

        let planes = CullPlanes.from(viewProjection)
        let depth  = cameraLodDepth(viewProjection)
        for slot, binding in world.irradianceSlots where binding <= bindings.count
        {
            let map = ref bindings[binding - 1]
            if (map.image == NoImage and map.coefficients == NoImage and map.shadows == NoImage) or
               planes.classify(world.boxes[slot]) == .Outside
            {
                continue
            }

            let mesh         = world.meshes[slot]
            var demand       = UnseenDemand
            var shadowDemand = UnseenDemand
            var coverage     = 0_f32
            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1]
            {
                let view = .screenMeasure(world, slot, cast(u32, primitive), eye, depth, pixels, screenArea)
                if not view.seen
                {
                    continue
                }

                let density = map.set < 4 and primitive < streaming.texelScales.count ? streaming.texelScales[primitive][map.set] : 0
                let texels  = map.scale * (density > 0 ? density : 1)
                let level   = Math.clamp(Math.log2(view.scale / Math.max(texels, 1e-8)), MinDemand, MaxDemand)
                demand = Math.max(demand, level)
                if map.shadows != NoImage
                {
                    let shadowTexels = map.shadowScale * (density > 0 ? density : 1)
                    let shadowLevel  = Math.clamp(Math.log2(view.scale / Math.max(shadowTexels, 1e-8)), MinDemand, MaxDemand)
                    shadowDemand = Math.max(shadowDemand, shadowLevel)
                }

                coverage = Math.min(coverage + view.coverage, 1)
            }

            if demand != UnseenDemand
            {
                if map.image != NoImage
                {
                    streaming.addDemand(map.image, demand, coverage * weight)
                }

                if map.coefficients != NoImage and map.coefficients != map.image
                {
                    streaming.addDemand(map.coefficients, demand, coverage * weight)
                }

                if map.shadows != NoImage
                {
                    streaming.addDemand(map.shadows, shadowDemand, coverage * weight)
                }
            }
        }
    }

    // Drops the finest resident levels of the images that hold levels beyond their plan until
    // `bytes` are freed or none remain: each time the level needed least, among equals that of
    // the image raised longest ago, never a tail. Each image then changes once, to a smaller
    // texture.
    mtd dropLevels(streaming: *ImageStreaming, bytes: u64)->bool fail
        where ends streaming
    {
        if not bytes or not streaming.evictable
        {
            return false
        }

        streaming.planDrops(bytes)
        return try .publishImageDrops(streaming, streaming.active.items.toSlice())
    }

    mtd publishImageDrops(streaming: *ImageStreaming, indices: [..] const u32)->bool fail
    {
        var pending = false
        for index in indices
        {
            if not streaming.canUpdateImages()
            {
                return true
            }

            let image = ref streaming.images[index]
            if image.levels.levelCount and image.dropTo > image.resident
            {
                let before = streaming.imageStatus(image)
                defer streaming.recordImageStatus(before, image)
                let lowered = catch .lowerResidency(streaming, index, image) as error
                {
                    if error is GpuMemoryBudgetError
                    {
                        // Keeping the tail would need a second allocation beside the old image.
                        // Retire the old image and let the next plan reload the needed levels: the tail alone when it is paused.
                        streaming.stop(image)
                        streaming.evicted += image.levels.levelCount - image.resident
                        .releaseImageLevels(index, image)
                        image.recovering = image.priority <= 0
                        image.stage      = .Levels
                        streaming.openLevelRequests(image)
                        continue
                    }

                    fail error
                }

                pending = pending or not lowered
            }
        }

        return pending
    }

    // Replaces the textures of an image by smaller ones that hold its resident levels from
    // `dropTo` on, copied on the GPU: the move of a raise, toward a smaller allocation.
    mtd lowerResidency(streaming: *ImageStreaming, index: u32, image: *StreamedImage)->bool fail
        where ends image.requests
        where ends image.mapped
    {
        var watch: Time.Stopwatch
        if not streaming.untimed
        {
            watch.start()
        }

        defer streaming.updateMicros += watch.elapsedMicroseconds()
        let first = image.dropTo
        let count = image.levels.levelCount - first
        let desc  = TextureDesc{width: image.levels.levelWidth(first), height: image.levels.levelHeight(first), format: image.format, levels: count}
        var replacements: [2] ImageReplacement
        defer #fail .releaseImageReplacements(replacements)
        let completed = try .takeImageTransfer(image, first, true, image.format, image.normalZ.texture.isValid(), ref replacements)
        if not completed and (image.transfer.sequence or not (try streaming.prepareReplacement(image, first, true, desc, image.normalZ.texture.isValid(), ref replacements)))
        {
            return false
        }

        let capturing = streaming.uploads.device and streaming.uploads.device.capturesTransfers() and not completed

        for pass in 2 where not completed
        {
            let color = pass == 0
            if color ? not image.colorUse : not image.dataUse
            {
                continue
            }

            let format      = color ? image.format.srgbVariant() : image.format
            let old         = color ? .colorTextures[index] : .dataTextures[index]
            let replacement = ref replacements[pass]
            if not replacement.texture.isValid()
            {
                replacement.texture = try .createMaterialTexture({width: desc.width, height: desc.height, format: format, levels: count}, [])
            }

            try .device.copyTextureLevels(old, first - image.resident, replacement.texture, 0, count)
            if not color and image.normalZ.texture.isValid()
            {
                if not replacement.normalZ.texture.isValid()
                {
                    replacement.normalZ.texture = try .createMaterialTexture({width: desc.width, height: desc.height, format: .Bc4, levels: count}, [])
                }

                try .device.copyTextureLevels(image.normalZ.texture, first - image.resident, replacement.normalZ.texture, 0, count)
            }
        }

        if capturing
        {
            image.transfer = {sequence: streaming.uploads.device!.transferSequence(), from: image.resident,
                              first: first, dropping: true, format: image.format, textures: replacements}
            return false
        }

        try .describeImageReplacements(ref replacements)
        .swapImageTextures(index, replacements)
        streaming.evicted += first - image.resident
        streaming.changes += 1
        image.resident    = first
        streaming.account(image)
        if image.stage == .Complete
        {
            image.stage = image.priority > 0 ? .Levels : .Paused
            streaming.openLevelRequests(image)
        }

        return true
    }
}
