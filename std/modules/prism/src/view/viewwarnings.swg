#global #[Swag.StrictSafety]
#global public

using Core, Swag

// An important budget that the frames of a [[Prism.View]] exceed, as [[Prism.View.warnings]]
// lists it and the HUD shows it in the statistics panel at the top right ([[Prism.ViewHud.warnings]]).
struct ViewWarning
{
    public
    {
        key:      String     // Stable identity of the pressure warning.
        message:  String     // What is exceeded, on one line.
        severity: DebugDraw.HudSeverity = .Error
    }
}

// A warning and when a frame last found its budget exceeded.
internal struct HeldViewWarning
{
    warning:  ViewWarning
    raisedAt: u64     // Monotonic milliseconds.
}

// The warnings the frames of a view raise, each held a while after its budget clears, so that a
// budget at its limit does not make the warning flicker.
internal struct ViewWarnings
{
    items:          Array!{HeldViewWarning}
    revision:       u64     // Changes with `items`.
    meshEvicted:    u64 = Swag.U64.Max     // Geometry levels evicted at the last check; none before the first.
    cookLimited:    u64
    textureLimited: u64
    otherLimited:   u64
    cacheFull:      u64
    localPressure:  bool
    sharedTimeouts: u64
    cacheWrites:    u64
    sharedWrites:   u64
    imageEvicted:   u64 = Swag.U64.Max     // Image levels evicted at the last check; none before the first.
}

internal impl ViewWarnings
{
    // Milliseconds a warning stays after the last frame that exceeded its budget.
    const HoldMs = 1500_u64

    const DeviceMemoryKey    = "device-memory"
    const GeometryKey        = "geometry-budget"
    const MissingKey         = "missing-visible-assets"
    const ImageKey           = "image-budget"
    const MeshCookKey        = "mesh-cook-budget"
    const TextureCookKey     = "texture-cook-budget"
    const CookCacheKey       = "cook-cache-space"
    const CookWriteKey       = "cook-cache-write"
    const SharedCookReadKey  = "shared-cook-cache-read"
    const SharedCookWriteKey = "shared-cook-cache-write"
    const CookMemoryKey      = "cook-memory-budget"
    const ShaderReloadKey    = "shader-reload"
    const ResolutionKey      = "frame-resolution"
    const DetailKey          = "frame-detail"

    // Returns whether the warning `key` is shown.
    mtd const has(key: string)->bool
    {
        for item in .items where item.warning.key == key
        {
            return true
        }

        return false
    }

    // Shows the warning `key` with `message` for at least [[HoldMs]] from `now`.
    mtd raise(key, message: string, severity: DebugDraw.HudSeverity, now: u64)
        where ends .items
    {
        for ref item in .items where item.warning.key == key
        {
            if item.warning.message != message or item.warning.severity != severity
            {
                item.warning.message  = message
                item.warning.severity = severity
                .revision += 1
            }

            item.raisedAt = now
            return
        }

        .items.add({warning: {key: String.from(key), message: String.from(message), severity: severity}, raisedAt: now})
        .revision += 1
    }

    // Removes the warnings no frame raised for [[HoldMs]] up to `now`.
    mtd expire(now: u64)
        where ends .items
    {
        for index in reversed(.items.count) where now - Math.min(now, .items[index].raisedAt) >= HoldMs
        {
            .items.removeAtOrdered(index)
            .revision += 1
        }
    }

    // Shows what the last save of a shader file needs from its author, `message` of [[Prism.ShaderReloadStatus]], until it is empty.
    mtd checkShaders(message: string, now: u64)
        where ends .items
    {
        if message.count
        {
            .raise(ShaderReloadKey, shortShaderMessage(message), .Error, now)
            return
        }

        .clearKey(ShaderReloadKey)
    }

    mtd clearKey(key: string)
        where ends .items
    {
        for index in reversed(.items.count) where .items[index].warning.key == key
        {
            .items.removeAtOrdered(index)
            .revision += 1
        }
    }

    // These describe the current quality. Clear them as soon as the target is met.
    mtd checkQuality(size: ViewResolution, timed: bool, detail: f32, now: u64)
        where ends .items
    {
        if timed and size.isUpscaled()
        {
            let runs = resolutionRuns(size)
            .raise(ResolutionKey, Format.toString("Frame time: %", runs[0].text), .Warning, now)
        }
        else
        {
            .clearKey(ResolutionKey)
        }

        if detail < 1
        {
            .raise(DetailKey, "Frame time: coarser meshes and mips", .Warning, now)
        }
        else
        {
            .clearKey(DetailKey)
        }
    }

    // Raises the warnings of the budgets `memory` exceeds at `now`, then lets the others expire.
    //
    // The device memory warns while the process uses more than its budget, and, once shown, until
    // its use falls under 97 percent of it. A streaming budget warns while it is nine tenths full
    // and evicts levels the frames need.
    mtd check(memory: RendererMemory, now: u64, cook: Cook.CacheStats = {})
        where ends .items
    {
        let device = memory.device
        let budget = device.localBudget()
        let usage  = device.localUsage()
        if memory.meshMissing or memory.imageMissing
        {
            let message = Format.toString("Missing meshes %  textures %", memory.meshMissing, memory.imageMissing)
            .raise(MissingKey, message, .Warning, now)
        }
        else
        {
            .clearKey(MissingKey)
        }

        if budget and (usage > budget or (.has(DeviceMemoryKey) and usage * 100 > budget * 97))
        {
            let message = Format.toString("VRAM over budget: % of %", Format.byteSize(usage), Format.byteSize(budget))
            .raise(DeviceMemoryKey, message, .Error, now)
        }

        if evicting(ref .meshEvicted, memory.meshEvicted) and memory.meshResident * 10 >= memory.meshBudget * 9
        {
            let message = Format.toString("Geometry budget full: %", Format.byteSize(memory.meshBudget))
            .raise(GeometryKey, message, .Warning, now)
        }

        if evicting(ref .imageEvicted, memory.imageEvicted) and memory.imageResident * 10 >= memory.imageBudget * 9
        {
            let message = Format.toString("Image budget full: %", Format.byteSize(memory.imageBudget))
            .raise(ImageKey, message, .Warning, now)
        }

        if evicting(ref .cookLimited, cook.meshCookLimited)
        {
            .raise(MeshCookKey, "CPU memory budget limited mesh cooking", .Warning, now)
        }

        if evicting(ref .textureLimited, cook.textureCookLimited) or memory.imageWaitingCook
        {
            let message = memory.imageWaitingCook ? Format.toString("Textures waiting for RAM: %", memory.imageWaitingCook) :
                          String.from("Texture cooking limited by RAM")
            .raise(TextureCookKey, message, .Warning, now)
        }
        else
        {
            .clearKey(TextureCookKey)
        }

        if evicting(ref .otherLimited, cook.otherCookLimited)
        {
            .raise(CookMemoryKey, "CPU memory budget limited asset cooking", .Warning, now)
        }

        let full = evicting(ref .cacheFull, cook.localCacheFull + cook.textureCacheLimited)
        if full or cook.localPressure and not .localPressure
        {
            .raise(CookCacheKey, "Cook cache is full. Some assets have temporary detail.", .Warning, now)
        }

        .localPressure = cook.localPressure
        let writeErrors = cook.localWriteFailures - Math.min(cook.localWriteFailures, cook.localCacheFull)
        if evicting(ref .cacheWrites, writeErrors)
        {
            .raise(CookWriteKey, "Cook cache write failed. See the cooking log.", .Warning, now)
        }

        if evicting(ref .sharedTimeouts, cook.sharedTimeouts)
        {
            .raise(SharedCookReadKey, "The shared cook cache stopped responding.", .Warning, now)
        }

        if evicting(ref .sharedWrites, cook.sharedWriteFailures + cook.sharedWriteSkipped)
        {
            .raise(SharedCookWriteKey, "Could not publish results to the shared cook cache.", .Warning, now)
        }

        .expire(now)
    }

    // Returns a copy of the warnings, oldest first.
    mtd const list()->Array!{ViewWarning}
    {
        var result: Array!{ViewWarning}
        for item in .items
        {
            result.add(item.warning)
        }

        return result
    }
}

// Returns whether `evicted`, a count since the upload, grew since `last`, which it then becomes.
// A count that went down belongs to a new upload: it starts again from there.
private func evicting(last: *u64, evicted: u64)->bool
{
    let result = deref last != Swag.U64.Max and evicted > deref last
    deref last = evicted
    return result
}

// Returns the first line of `message`, with the name of its file in place of the path, and how many other lines there are.
internal func shortShaderMessage(message: string)->String
{
    let end   = Math.min(Utf8.indexOf(message, "\n"), message.count)
    let first = message[0 until end]
    let place = Math.min(Utf8.indexOf(first, ": "), first.count)
    var start = 0_u64
    for index in place where first[index] == '/'_u8 or first[index] == '\\'_u8
    {
        start = index + 1
    }

    var others = 0_u32
    for letter in message where letter == '\n'_u8
    {
        others += 1
    }

    return others == 0 ? String.from(first[start until first.count]) : Format.toString("% (and % more)", first[start until first.count], others)
}
