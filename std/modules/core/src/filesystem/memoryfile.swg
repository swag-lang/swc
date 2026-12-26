#global public
#global namespace File
#global #[Swag.StrictSafety]

// Owns a process-local name for immutable bytes. Readers using the Core file APIs can open,
// seek, and map that name. It has no filesystem entry, and cannot be passed to another process.
//
// Closing the owner removes the name. An open stream or mapping retains the bytes until it closes.
#[Swag.Opaque, Swag.NoCopy]
struct MemoryFile
{
    private name: String
}

internal struct MemoryFileData
{
    bytes:   SharedBytes
    version: Version
}

private const MemoryComponent = ".swag-memory"
private var g_MemoryMutex: Swag.Mutex

#[Swag.GuardedBy("g_MemoryMutex")]
private var g_MemoryFiles: HashTable!{String, MemoryFileData}

impl MemoryFile
{
    // Publishes `bytes` under a unique name ending in `fileName`. Takes ownership without
    // copying the buffer. The basename must be a valid filename. The allocator that owns the
    // supplied bytes must support every thread using them and outlive their readers.
    func create(fileName: string, bytes: #move Array!{u8})->MemoryFile fail
    {
        if not Path.isValidFileName(fileName)
        {
            fail Errors.BadParameterError{"memory file requires a valid basename"}
        }

        let root = try memoryRootPath()
        return try publish(Path.combine(root, fileName), #move bytes)
    }

    internal func publish(path: String, bytes: #move Array!{u8})->MemoryFile fail
    {
        let id      = Guid128.random()
        let version = Version{host: .Memory, id: id.words, sizeBytes: bytes.count, linkCount: 1}
        let data    = MemoryFileData{bytes: SharedBytes.create(#move bytes), version: version}
        Sync.scopedLock(ref g_MemoryMutex)
        if g_MemoryFiles.tryFind(path)
        {
            fail Errors.BadParameterError{"memory file name already exists"}
        }

        Memory.useProcessAllocator()
        g_MemoryFiles.add(path, data)
        return MemoryFile{name: path}
    }

    // Returns the process-local name, valid while this value is open.
    mtd const path()->string => .name

    // Removes this name. Existing streams and mappings continue reading. Repeated calls are harmless.
    mtd close()
    {
        if .name.isEmpty()
        {
            return
        }

        scope
        {
            Sync.scopedLock(ref g_MemoryMutex)
            g_MemoryFiles.remove(.name)
        }

        .name.clear()
    }

    mtd opDrop() { .close() }
}

internal func memoryRootPath()->String fail
{
    let relative = Format.toString("%-%", MemoryComponent, Guid128.random())
    var path     = try Path.absolute(Path.combine(Env.getSpecialDirectory(.Temp), relative))
    Path.normalize(ref path)
    return path
}

internal func memoryFileData(name: string)->MemoryFileData
    where locks Core
{
    if not Utf8.contains(name, MemoryComponent)
    {
        return {}
    }

    var key = String.from(name)
    Path.normalize(ref key)
    Sync.scopedLock(ref g_MemoryMutex)
    if let current = g_MemoryFiles.tryFind(key)
    {
        return current.value
    }

    return {}
}

internal func memoryFileInfo(name: string, result: *FileInfo)->bool
    where locks Core
    where ends result
{
    let memory = memoryFileData(name)
    if memory.version.host == .Memory
    {
        deref result = FileInfo{fullName: String.from(name), attributes: .ReadOnly, size: memory.version.size()}
        return true
    }

    return false
}

internal func openMemoryStream(name: string, data: *const MemoryFileData)->FileStream
    where locks Core
    where result from nothing
{
    var result: #returntype
    result.open(name, null, true, false, true)
    result.memoryBytes   = data.bytes
    result.memoryVersion = data.version
    result.memoryOpen    = true
    return result
}
