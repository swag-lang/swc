#global public

using Core, Core.Math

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

// Advantage of a resident level in the plan, so that levels do not trade places for a small
// change of the view: a non-resident level replaces it only when needed twice as much.
internal const ResidentBonus = 1_f32

// One streamed image a material reads.
internal struct ImageUse
{
    image:    u32     // Index of the image.
    texCoord: u32     // Coordinate set it reads.
    scale:    f32     // Scale of its texture transform: texture units per coordinate unit.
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
}

internal impl ImageStreaming
{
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
        switch image.stage
        {
        case .Complete, .Failed:
            return true
        case .Levels, .Paused:
            return image.resident <= image.target
        default:
            return false
        }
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

    // Reports whether an image can drop its finest resident level: it streams by level and holds
    // levels finer than its tail that its plan no longer gives it. `dropTo` stands for the
    // levels the current frame already dropped.
    mtd const canDrop(image: *const StreamedImage)->bool
    {
        switch image.stage
        {
        case .Levels, .Complete, .Paused:
            return image.levels.levelCount != 0 and image.dropTo < image.target
        default:
            return false
        }
    }

    // Returns the format the levels of an image are expected in until the first ones arrive, for
    // their size: universal texels as the blocks of the device's texture compression, stored
    // blocks as 16-byte blocks, other texels as RGBA8, as they are decoded.
    mtd const expectedFormat(image: *const StreamedImage)->TextureFormat
    {
        if image.formatKnown
        {
            return image.format
        }

        // Vulkan formats 131 to 184 are the BC, ETC2, EAC and ASTC block formats.
        let stored = image.levels.vkFormat
        if stored >= 131 and stored <= 184
        {
            return .Bc7
        }

        if stored != 0
        {
            return .Rgba8
        }

        switch .compression
        {
        case .Bc7:     return .Bc7
        case .Astc4x4: return .Astc4x4
        case .Etc2:    return .Etc2Rgba
        default:       return .Rgba8
        }
    }

    // Returns the GPU bytes of levels `first` until `end` of an image in `format`, over all its
    // textures.
    mtd const rangeBytes(image: *const StreamedImage, format: TextureFormat, first, end: u32)->u64
    {
        var result = 0_u64
        for level in first until end
        {
            result += format.byteCount(image.levels.levelWidth(level), image.levels.levelHeight(level))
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
            // A whole image holds the full chain the device builds.
            var width  = image.wholeWidth
            var height = image.wholeHeight
            while width > 1 or height > 1
            {
                bytes += image.format.byteCount(width, height)
                width  = Math.max(width >> 1, 1)
                height = Math.max(height >> 1, 1)
            }

            bytes += image.format.byteCount(1, 1)
            bytes *= copiesOf(image)
        }

        .residentBytes = .residentBytes - image.residentBytes + bytes
        image.residentBytes = bytes
    }

    // Plans the finest level each image keeps within `budget` bytes of GPU memory. The bytes no
    // plan can take back come first: whole images, failed ones, and the tails, resident or not.
    // Then the finer levels of every image, most needed first, a resident level counting as
    // needed twice as much: each is taken while it fits, and an image whose next level does not
    // fit takes no finer one. Also sums the bytes of resident levels beyond their plan.
    mtd plan(budget: u64)
    {
        var fixed = 0_u64
        .steps.clear()
        for ref image, index in .images
        {
            switch image.stage
            {
            case .Idle, .Header:
                continue
            case .Levels, .Paused, .Complete:
                if not image.levels.levelCount
                {
                    fixed += image.residentBytes
                    continue
                }
            default:
                fixed += image.residentBytes
                continue
            }

            fixed += .rangeBytes(image, .expectedFormat(image), image.tailFirst, image.levels.levelCount)
            image.target = image.tailFirst
            for step in image.tailFirst
            {
                let level    = image.tailFirst - 1 - step
                let resident = level >= image.resident
                if image.stage == .Paused and not resident
                {
                    break
                }

                let priority = .levelPriority(image, level, 1) + (resident ? ResidentBonus : 0)
                .steps.add(PlanStep{priority, cast(u32, index), level})
            }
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
                room -= bytes
            }
        }

        .evictable = 0
        for ref image in .images
        {
            image.dropTo = image.resident
            if .canDrop(image)
            {
                .evictable += .rangeBytes(image, image.format, image.resident, image.target)
            }
        }
    }

    // Brings the requests of a streamed image in line with its plan: cancels the levels finer
    // than its target, follows the demand, and requests the levels missing.
    mtd updateRequests(image: *StreamedImage)
    {
        for level in image.target where image.requests[level].isValid()
        {
            .loader.release(image.requests[level])
            image.requests[level] = {}
        }

        .followDemand(image)
        .requestLevels(image)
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

    // Plans the raises of the frame into `raises` and `parts`: the images whose next levels are
    // ready, the most urgent first, each gaining its tail, then each finer level ready in a row
    // down to its target, while the bytes written this frame stay within `uploadBudget` after
    // the `spent` ones (the first raise of a frame is made whatever its size) and the finer
    // levels fit within `memoryBudget` with the bytes the levels beyond their plan would free.
    // Marks the images whose next level failed. Returns the bytes to free before the raises.
    mtd planRaises(uploadBudget, memoryBudget, spent: u64)->u64
    {
        .raises.clear()
        .parts.clear()
        .keys.clear()
        for image, index in .images where image.stage == .Levels and image.resident > image.target
        {
            let tail  = image.resident == image.levels.levelCount
            let next  = tail ? image.tailFirst : image.resident - 1
            let count = tail ? image.levels.levelCount - image.tailFirst : 1
            switch .loader.state(image.requests[next])
            {
            case .Ready, .Failed, .Released:
                .keys.add((cast(u64, ~orderedBits(.levelPriority(image, next, count))) << 32) | index)
            default:
                break
            }
        }

        Slice.sort(.keys.toSlice())
        let room   = (memoryBudget > .residentBytes ? memoryBudget - .residentBytes : 0) + .evictable
        var upload = spent
        var gpu    = 0_u64
        for key in .keys
        {
            let index = cast(u32, key & 0xFFFF_FFFF)
            let image = ref .images[index]
            let partFirst = cast(u32, .parts.count)
            var level = image.resident
            while level > image.target
            {
                let tail  = level == image.levels.levelCount
                let next  = tail ? image.tailFirst : level - 1
                let state = .loader.state(image.requests[next])
                if state == .Failed or state == .Released
                {
                    // The levels ready before the failure still go up; the image stops there.
                    if .parts.count == partFirst
                    {
                        .stop(image)
                        image.stage = .Failed
                    }

                    break
                }

                if state != .Ready
                {
                    break
                }

                let data = .loader.data(image.requests[next])
                if upload + data.count > uploadBudget and (upload or .parts.count > partFirst)
                {
                    break
                }

                // A tail always goes up; a finer level only where the budget holds it.
                let bytes = .rangeBytes(image, levelsFormat(data), next, level)
                if not tail and gpu + bytes > room
                {
                    break
                }

                .parts.add(data)
                upload += data.count
                gpu += bytes
                level = next
            }

            let count = cast(u32, .parts.count) - partFirst
            if not count
            {
                continue
            }

            // Largest level first, as the texture holds them.
            for i in count / 2
            {
                let swap = .parts[partFirst + i]
                .parts[partFirst + i] = .parts[partFirst + count - 1 - i]
                .parts[partFirst + count - 1 - i] = swap
            }

            .raises.add(PlannedRaise{image: index, first: level, partFirst: partFirst, partCount: count})
        }

        let total = .residentBytes + gpu
        return total > memoryBudget ? total - memoryBudget : 0
    }

    // Records which streamed images each material of `scene` reads, and how many texture units
    // a local unit of each primitive spans in its first two coordinate sets, for the demand of
    // each frame. Primitives are listed mesh by mesh, as the renderer uploads them.
    mtd describeScene(scene: *const Scene)
    {
        .uses.clear()
        .useFirst.clear()
        .texelScales.clear()
        for material in scene.materials
        {
            .useFirst.add(cast(u32, .uses.count))
            for reference in material.textures
            {
                let image = scene.imageOf(reference)
                if image >= .images.count or .images[image].stage == .Idle
                {
                    continue
                }

                let scale = Math.sqrt(Math.abs(reference.transform.scale.x * reference.transform.scale.y))
                .uses.add(ImageUse{image, reference.texCoord, scale > 0 ? scale : 1})
            }
        }

        .useFirst.add(cast(u32, .uses.count))
        for mesh in scene.meshes
        {
            for primitive in mesh.primitives
            {
                .texelScales.add([coordinateScale(primitive, 0), coordinateScale(primitive, 1)])
            }
        }
    }
}

// Returns how many units of coordinate set `set` one unit of local space spans on `primitive`,
// as the square root of the ratio of their areas over its triangles; zero when it has no such
// set or no area.
internal func coordinateScale(primitive: *const Primitive, set: u32)->f32
{
    let coordinates = primitive.texCoords(set)
    if coordinates.count != primitive.positions.count
    {
        return 0
    }

    var area     = 0_f64
    var mapped   = 0_f64
    let vertices = primitive.positions.count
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
        let u = coordinates[b] - coordinates[a]
        let v = coordinates[c] - coordinates[a]
        mapped += Math.abs(u.x * v.y - u.y * v.x)
    }

    return area > 0 and mapped > 0 ? cast(f32, Math.sqrt(mapped / area)) : 0
}

// Returns the largest factor by which `transform` scales a length, from its axes.
internal func largestScale(transform: Matrix4x4)->f32
{
    let m = transform.m
    let x = Vector3{m[0, 0], m[0, 1], m[0, 2]}.length()
    let y = Vector3{m[1, 0], m[1, 1], m[1, 2]}.length()
    let z = Vector3{m[2, 0], m[2, 1], m[2, 2]}.length()
    return Math.max(x, Math.max(y, z))
}

// Returns the textures of an image: one for its color use, one for its data use.
internal func copiesOf(image: *const StreamedImage)->u64 => (image.colorUse ? 1_u64 : 0) + (image.dataUse ? 1_u64 : 0)

// Returns the format of the levels a decode delivered.
internal func levelsFormat(data: [..] const u8)->TextureFormat
{
    var head: StreamedLevels
    Memory.copy(ref head, data.buffer, #sizeof(StreamedLevels))
    return head.format
}

impl Renderer
{
    // Sets the bytes of GPU memory the textures of streamed images may hold. Each image keeps
    // its smallest levels (those at most 128 texels on a side) whatever the budget, and the
    // images that do not stream by level (PNG, JPEG) hold their whole chain; the finer levels
    // share what remains, those the screen needs most first. A level beyond what the budget
    // gives an image stays resident until its memory is needed, then the least needed is dropped
    // first. The default is 1 GiB.
    mtd setImageMemoryBudget(bytes: u64)
    {
        .imageMemoryBudget = bytes
    }
}

internal impl Renderer
{
    // Measures the demand of the streamed images that the draws of the frame read: for each
    // draw, the screen pixels one unit of the texture coordinates covers at its nearest point,
    // from its box, its transform and the coordinates of its primitive, and the fraction of the
    // screen its box covers. The next frame's plan reads them.
    mtd measureImageDemand(world: *const RenderWorld, camera: OrbitCamera, width, height: u32)
    {
        let streaming = .imageStreaming
        if not streaming or streaming.uses.isEmpty()
        {
            return
        }

        for ref image in streaming.images
        {
            image.demand   = UnseenDemand
            image.coverage = 0
        }

        // Pixels a unit of length covers at a distance of one.
        let eye        = camera.position()
        let pixels     = cast(f32, height) * 0.5 / Math.tan(camera.verticalFov.radians * 0.5)
        let screenArea = cast(f32, width) * height
        for item in .drawItems
        {
            let material = .primitives[item.primitive].material
            if material + 1 >= streaming.useFirst.count or item.primitive >= streaming.texelScales.count
            {
                continue
            }

            let first = streaming.useFirst[material]
            let end   = streaming.useFirst[material + 1]
            if first == end
            {
                continue
            }

            // A deformed instance has no box per primitive.
            let transform = world.transforms[item.instance]
            var box       = world.boxes[item.instance]
            if not world.isDeformed(item.instance)
            {
                box = world.primitiveBoxes[item.primitive].transformed(transform)
            }

            if box.isEmpty()
            {
                continue
            }

            // The pixels one local unit covers at the nearest point of the box, and the share of
            // the screen the box covers.
            let radius   = box.extent.length()
            let distance = (box.center - eye).length()
            let nearest  = Math.max(distance - radius, 0.0001)
            let local    = pixels * largestScale(transform) / nearest
            let span     = pixels * radius / Math.max(distance, radius)
            let coverage = Math.min(Math.ConstF32.Pi * span * span / screenArea, 1)
            for i in first until end
            {
                let use    = streaming.uses[i]
                let texels = streaming.texelScales[item.primitive][Math.min(use.texCoord, 1)] * use.scale
                let demand = Math.clamp(Math.log2(local / (texels > 0 ? texels : 1)), MinDemand, MaxDemand)
                let image  = ref streaming.images[use.image]
                image.demand   = Math.max(image.demand, demand)
                image.coverage = Math.min(image.coverage + coverage, 1)
            }
        }
    }

    // Drops the finest resident levels of the images that hold levels beyond their plan until
    // `bytes` are freed or none remain: each time the level needed least, among equals that of
    // the image raised longest ago, never a tail. Each image then changes once, to a smaller
    // texture.
    mtd dropLevels(streaming: *ImageStreaming, bytes: u64) fail
    {
        var freed = 0_u64
        while freed < bytes
        {
            var chosen   = Swag.U64.Max
            var priority = 0_f32
            for image, index in streaming.images where streaming.canDrop(image)
            {
                let level = streaming.levelPriority(image, image.dropTo, 1)
                if chosen == Swag.U64.Max or level < priority or (level == priority and image.raisedFrame < streaming.images[chosen].raisedFrame)
                {
                    chosen   = index
                    priority = level
                }
            }

            if chosen == Swag.U64.Max
            {
                break
            }

            let image = ref streaming.images[chosen]
            freed += streaming.rangeBytes(image, image.format, image.dropTo, image.dropTo + 1)
            image.dropTo += 1
        }

        for ref image, index in streaming.images where image.levels.levelCount and image.dropTo > image.resident
        {
            try .lowerResidency(streaming, cast(u32, index), image)
        }
    }

    // Replaces the textures of an image by smaller ones that hold its resident levels from
    // `dropTo` on, copied on the GPU: the move of a raise, toward a smaller allocation.
    mtd lowerResidency(streaming: *ImageStreaming, index: u32, image: *StreamedImage) fail
    {
        let first = image.dropTo
        let count = image.levels.levelCount - first
        for pass in 2
        {
            let color = pass == 0
            if (color and not image.colorUse) or (not color and not image.dataUse)
            {
                continue
            }

            let format  = color ? image.format.srgbVariant() : image.format
            let old     = color ? .colorTextures[index] : .dataTextures[index]
            let texture = try .device.createTexture({width: image.levels.levelWidth(first), height: image.levels.levelHeight(first), format: format, levels: count}, [])
            defer #fail .device.destroyTexture(texture)
            try .device.copyTextureLevels(old, first - image.resident, texture, 0, count)
            let entry = try .device.createTextureDescriptor(texture)
            try .swapTexture(index, color, texture, entry)
        }

        streaming.evicted += first - image.resident
        streaming.changes += 1
        image.resident = first
        streaming.account(image)
        if image.stage == .Complete
        {
            image.stage = image.priority > 0 ? .Levels : .Paused
            image.requests.resize(image.levels.levelCount)
        }
    }
}
