#global internal

using Core, Pixel

// Online media details are refreshed after four months.
func cachedMediaIsFresh(image: *const Image, nowTicks: u64)->bool
{
    for ref record in image.metadata where record.isTag(cast([..] const u8, MovieCachedAtTag)) or
                                           record.isTag(cast([..] const u8, MusicCachedAtTag))
    {
        let cachedAt = catch StrConv.toU64(cast(string, record.toSlice())) { return false }
        return cachedAt != 0 and cachedAt <= nowTicks and nowTicks - cachedAt < 120 * Time.TicksPerDay
    }

    return true
}

// Persistent previews are identified by source metadata, archive member, settings and renderer
// version. The version is the release of Scope and `ThumbnailRendererVersion`: a rebuild of the
// same release keeps every preview, so raise the constant when a renderer changes what it draws.
struct ThumbnailCache {}

const ThumbnailRendererVersion = 22

// A preview read again is kept for another season: its file is touched at most this often, so a
// cache in daily use is never pruned while it is read.
private const CacheTouchDays = 30

// Optional rendered presentations shared by viewers. Readers opt in for expensive formats and
// name the viewer, source format, rendition, and renderer settings that define their artifact.
// The storage inherits ThumbnailCache's source metadata checks, privacy rules, and PNG handling.
struct ViewerDisplayCache {}

impl ViewerDisplayCache
{
    func key(source: string,
             viewer: string,
             format: string,
             rendition: string,
             settings: string = "",
             privacy: File.MountPrivacy = {})->String fail
    {
        let member = Format.toString("viewer-display-1\n%\n%\n%", viewer, format, rendition)
        return try ThumbnailCache.key(source, member, settings: settings, privacy: privacy)
    }

    func read(path: string)->Image => ThumbnailCache.read(path)

    func write(path: string, image: *const Image, source: string = "", privacy: File.MountPrivacy = {}) fail
    {
        let options = Png.EncodeOptions{compressionLevel: .BestSpeed, filtering: false}
        try ThumbnailCache.write(path, image, source, privacy, options)
    }
}

private var g_CachePruneLock: Swag.Mutex
private var g_CachePruned:    bool

private func cacheFileName(name: string, suffix = ".png")->bool
{
    if name.count != 64 + suffix.count or not Utf8.endsWith(name, suffix)
    {
        return false
    }

    for byte in name[0 until 64] where not Latin1.isHexDigit(byte)
    {
        return false
    }

    return true
}

private func mountCacheDirectoryName(name: string)->bool
{
    const Prefix = "Swag.MountPrivacy.1."
    if not Utf8.startsWith(name, Prefix) or name.count < Prefix.count + 68
    {
        return false
    }

    for byte in name[Prefix.count until Prefix.count + 64] where not Latin1.isHexDigit(byte)
    {
        return false
    }

    for byte in name[Prefix.count + 64 to] where byte != '.' and not Latin1.isDigit(byte)
    {
        return false
    }

    return true
}

private func isMountCacheDirectory(entry: *const File.FileInfo)->bool =>
    entry.isDirectory() and
    not entry.attributes.has(.ReparsePoint) and
    mountCacheDirectoryName(Path.fileName(entry.fullName) orelse "")

impl ThumbnailCache
{
    private func policyDirectory(policy: *const File.MountPrivacy)->String
    {
        if policy.root.isEmpty()
        {
            return directory()
        }

        return Path.combine(directory(), Format.toString("%.%.%", policy.channel, policy.instance, policy.activation))
    }

    // Remove only entries belonging to this mount. Ordinary files share the flat cache directory.
    func clearMount(channel: string) fail
    {
        let root = directory()
        if not Directory.exists(root)
        {
            return
        }

        let entries = try Directory.enumerate(root, {})
        for ref entry in entries where isMountCacheDirectory(entry)
        {
            let name = Path.fileName(entry.fullName) orelse ""
            if Utf8.startsWith(name, Format.toString("%.", channel))
            {
                discard try clear(entry.fullName)
                catch Directory.delete(entry.fullName)
            }
        }
    }

    func directory()->String => Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "thumbnails")

    // Remove abandoned cache entries when the application is used again. Never follow names
    // outside the cache's SHA-256 filename format or remove files modified in the last 120 days.
    func prune(root: string, nowTicks: u64) fail
    {
        if not Directory.exists(root)
        {
            return
        }

        let files = try Directory.enumerate(root, {})
        for ref file in files
        {
            if file.isDirectory()
            {
                if isMountCacheDirectory(file)
                {
                    try prune(file.fullName, nowTicks)
                }

                continue
            }

            let name = Path.fileName(file.fullName) orelse ""
            if not cacheFileName(name) and not cacheFileName(name, ".ref")
            {
                continue
            }

            let modified = Time.Timestamp.fromDateTime(file.lastWriteTime).ticks
            if modified and modified <= nowTicks and nowTicks - modified >= 120 * Time.TicksPerDay
            {
                catch File.delete(file.fullName)
            }
        }
    }

    // One worker cleans in the background; other workers do not wait for a large cache scan.
    func pruneOnce()
    {
        if not g_CachePruneLock.tryLock()
        {
            return
        }

        defer g_CachePruneLock.unlock()
        if g_CachePruned
        {
            return
        }

        g_CachePruned = true
        catch ThumbnailCache.prune(ThumbnailCache.directory(), Time.Timestamp.utcNow().ticks)
    }

    // Remove only Scope's cache-shaped files; leave other application data in place.
    func clear(root: string, includeMounts = true)->u64 fail
    {
        if not Directory.exists(root)
        {
            return 0
        }

        let files = try Directory.enumerate(root, {})
        var removed: u64
        for ref file in files
        {
            if Swag.isCancelled()
            {
                break
            }

            if file.isDirectory()
            {
                if includeMounts and isMountCacheDirectory(file)
                {
                    removed += try clear(file.fullName)
                    catch Directory.delete(file.fullName)
                }

                continue
            }

            let name = Path.fileName(file.fullName) orelse ""
            if not cacheFileName(name) and not cacheFileName(name, ".ref")
            {
                continue
            }

            try File.delete(file.fullName)
            if cacheFileName(name)
            {
                removed += 1
            }
        }

        return removed
    }

    func clearAll(root: string = "")->u64 fail
    {
        g_CachePruneLock.lock()
        defer g_CachePruneLock.unlock()
        if not root.count
        {
            g_CachePruned = true
        }

        return try clear(root.count ? String.from(root) : ThumbnailCache.directory())
    }

    func key(source: string, member: string = "", settings: string = "", privacy: File.MountPrivacy = {}, renderer: string = "")->String fail
    {
        var policy = privacy.root.isEmpty() ? File.MountPrivacy.query(source) : privacy
        discard policy.refresh()
        if policy.privateMode
        {
            return ""
        }

        let file     = try File.info(source)
        let version  = renderer.count ? String.from(renderer) : rendererIdentity()
        let identity = Format.toString("scope-thumbnail\n%\n%\n%\n%\n%\n%\n%",
                                       version,
                                       try Path.absolute(source),
                                       member,
                                       file.size,
                                       Hash.hash64(file.lastWriteTime),
                                       Hash.hash64(file.creationTime),
                                       settings)
        return Path.combine(policyDirectory(ref policy), cacheName(identity, ".png"))
    }

    private func cacheName(identity: string, suffix: string)->String
    {
        let digest = Hash.Sha256.compute(cast([..] const u8, identity))
        var name: String
        for word in digest
        {
            name += Format.toString("%{X08}", word)
        }

        name += suffix
        return name
    }

    private func referencePath(source: string, palette: ThumbnailPalette)->String fail
    {
        let identity = Format.toString("scope-thumbnail-reference\n%\n%\n%", rendererIdentity(), try Path.absolute(source), cast(u32, palette))
        return Path.combine(directory(), cacheName(identity, ".ref"))
    }

    // An ordinary file's latest preview can be found with just its saved path. Entries under a
    // mount's privacy directory are deliberately never indexed for offline use.
    func rememberFile(source: string, preview: string, palette = ThumbnailPalette.Neutral) fail
    {
        if not preview.count or not Path.equals(Path.directoryName(preview) orelse "", directory())
        {
            return
        }

        let name      = Path.fileName(preview) orelse ""
        let reference = try referencePath(source, palette)
        let previous  = catch File.readAllText(reference) orelse {}
        if previous == name
        {
            catch File.touch(reference)
            return
        }

        let temporary = Path.combine(directory(), Format.toString("%.tmp", Guid64.random()))
        defer catch File.delete(temporary)
        discard try File.writeAllText(temporary, name)
        try File.move(reference, temporary)
    }

    // Reads only the local cache. The normal preview still verifies source metadata when it can.
    func readRecentFile(source: string, palette = ThumbnailPalette.Neutral)->Image
    {
        let reference = catch referencePath(source, palette) { return {} }
        let name      = catch File.readAllText(reference) { return {} }
        if not cacheFileName(name)
        {
            return {}
        }

        let image = read(Path.combine(directory(), name))
        if not image.isValid() or cachedThumbnailFailure(ref image) != .None
        {
            return {}
        }

        catch File.touch(reference)
        return image
    }

    // Returns the release and renderer version every key carries.
    func rendererIdentity()->String => Format.toString("%.%.%-%", #swcversion, #swcrevision, #swcbuildnum, ThumbnailRendererVersion)

    func read(path: string)->Image
    {
        if not path.count
        {
            return {}
        }

        let info = catch File.info(path) { return {} }

        var result: #returntype
        catch { result = try Image.load(path) }
        {
            // A truncated or damaged entry is a miss and must not be retried on every visit.
            catch File.delete(path)
        }

        let now = Time.Timestamp.utcNow().ticks
        if result.isValid() and not cachedMediaIsFresh(ref result, now)
        {
            catch File.delete(path)
            return {}
        }

        // Pruning goes by the write time: a preview still in use is touched now and then.
        let written = Time.Timestamp.fromDateTime(info.lastWriteTime).ticks
        if result.isValid() and written <= now and now - written >= CacheTouchDays * Time.TicksPerDay
        {
            catch File.touch(path)
        }

        return result
    }

    // Publish only complete PNGs. A competing process may already have published the same key.
    func write(path: string, image: *const Image, source: string = "", privacy: File.MountPrivacy = {}, pngOptions: Png.EncodeOptions = {}) fail
    {
        if not path.count
        {
            return
        }

        var policy: File.MountPrivacy
        if source.count
        {
            policy = privacy.root.isEmpty() ? File.MountPrivacy.query(source) : privacy
            discard policy.refresh()
            if policy.privateMode or not Path.equals(Path.directoryName(path) orelse "", policyDirectory(ref policy))
            {
                return
            }
        }

        let instance   = policy.instance
        let activation = policy.activation
        try Directory.create(unwrap Path.directoryName(path), recurse: true)
        let temporary     = Path.combine(unwrap Path.directoryName(path), Format.toString("%.png", Guid64.random()))
        let encoded       = try Png.encodeToBytes(deref image, pngOptions)
        var ownsTemporary = false
        defer
        {
            if ownsTemporary
            {
                discard catch File.delete(temporary)
            }
        }

        var stream = try File.open(temporary, .CreateNew, .Write, .Delete)
        ownsTemporary = true
        try stream.writeAll(encoded.toSlice())
        stream.close()
        try File.move(path, temporary)
        ownsTemporary = false
        discard policy.refresh()
        if policy.privateMode or policy.instance != instance or policy.activation != activation
        {
            catch File.delete(path)
        }
    }
}
