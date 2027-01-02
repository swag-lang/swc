#global public
#global #[Swag.StrictSafety]

using Core

// A shader cache of the graphics driver that slowed the opening of a device.
//
// Intel's driver for Windows keeps the shaders it compiled for a program in one file, named after
// the executable, and reads the whole file before it answers the first Vulkan call. The file only
// grows, and Vulkan has no call to bound or skip it. Removing it is safe: the driver compiles the
// shaders again as they are used.
//
// The driver holds the file open until the program ends. [[Gpu.DriverShaderCache.scheduleRemoval]]
// notes the wish, and [[Gpu.DriverShaderCache.removeScheduled]] fulfills it at the next start.
//
// Other drivers and platforms report no such cache.
struct DriverShaderCache
{
    public
    {
        path:    String     // The file of the driver.
        size:    u64        // Bytes the driver read from it.
        opening: Time.Duration     // How long the driver took to create the Vulkan instance.
    }
}

// Watches what the process reads while the driver creates the Vulkan instance.
internal struct DriverCacheProbe
{
    started:   u64
    readBytes: u64
}

public impl DriverShaderCache
{
    // An opening shorter than this is not worth a word.
    internal const SlowOpening = 800_u64

    internal const MinSize = 32 * 1024 * 1024_u64

    // What else the process may read meanwhile, such as the settings of the driver.
    internal const ReadSlack = 8 * 1024 * 1024_u64

    private const NameLength = 64_u64
    private const Magic      = "INSC"

    // Reports whether a cache was found. An empty value names none.
    mtd const isValid()->bool => .size != 0

    // Notes in the file `requestPath` that the cache must go at the next start.
    mtd const scheduleRemoval(requestPath: string) fail
    {
        if let folder = Path.directoryName(requestPath)
        {
            try Directory.create(folder, true)
        }

        discard try File.writeAllText(requestPath, Path.fileName(.path) orelse "")
    }

    // Removes the cache noted in `requestPath`, and returns whether it is gone.
    //
    // Call it before the program opens its first device. The cache cannot go while another instance
    // of the program runs, such as the one that noted the wish and is still ending: this waits for
    // it up to `patience`, then leaves the note for a later start.
    #[Swag.Discardable]
    func removeScheduled(requestPath: string, patience: Time.Duration = {})->bool => removeNoted(requestPath, folder(), patience)

    internal func removeNoted(requestPath, folder: string, patience: Time.Duration = {})->bool
    {
        if folder.count == 0 or not File.exists(requestPath)
        {
            return false
        }

        let name = catch File.readAllText(requestPath) { return false }

        // The note names a file of the driver, never a path.
        let path = Path.combine(folder, name)
        if not isCacheName(name) or not hasMagic(path)
        {
            catch File.delete(requestPath)
            return false
        }

        var watch: Time.Stopwatch
        watch.start()
        for
        {
            var failed = false
            catch File.delete(path) { failed = true }
            if not failed
            {
                catch File.delete(requestPath)
                return true
            }

            if watch.elapsedMilliseconds() >= patience.milliseconds()
            {
                return false
            }

            Threading.Thread.sleep(20_ms)
        }
    }

    // Returns the folder where the driver keeps its caches, or an empty string where it has none.
    internal func folder()->String
    {
        #static if #os == Swag.TargetOs.Windows
        {
            let local = Env.getSpecialDirectory(.UserAppData)
            return Path.combine(Path.directoryName(local) orelse "", "LocalLow", "Intel", "ShaderCache")
        }
        else
        {
            return {}
        }
    }

    // Finds the cache in `folder` that explains `readBytes` read in `elapsed` milliseconds.
    //
    // The driver keeps the cache of a running program open. Two open caches that both explain the
    // reads leave a doubt, and nothing is reported: the other one belongs to another program.
    internal func find(folder: string, elapsed, readBytes: u64)->DriverShaderCache
    {
        if elapsed < SlowOpening or readBytes < MinSize or folder.count == 0
        {
            return {}
        }

        let files = catch Directory.enumerateFiles(folder) { return {} }
        var result: DriverShaderCache
        for ref file in files where file.size >= MinSize and file.size <= readBytes and readBytes - file.size <= ReadSlack
        {
            let name = Path.fileName(file.fullName) orelse ""
            if isCacheName(name) and hasMagic(file.fullName) and isInUse(file.fullName)
            {
                if result.isValid()
                {
                    return {}
                }

                result = {path: file.fullName, size: file.size, opening: Time.Duration.fromMilliseconds(elapsed)}
            }
        }

        return result
    }

    private func isCacheName(name: string)->bool
    {
        if name.count != NameLength
        {
            return false
        }

        for c in cast([..] const u8, name) where not (c >= '0' and c <= '9') and not (c >= 'a' and c <= 'f')
        {
            return false
        }

        return true
    }

    // Reports whether a program holds the file open: asking for it alone is then refused.
    private func isInUse(path: string)->bool
    {
        discard catch File.open(path, .Open, .Read, .Zero) { return true }
        return false
    }

    private func hasMagic(path: string)->bool
    {
        var file = catch File.open(path, .Open, .Read, .Read | .Write | .Delete) { return false }
        var head: [4] u8
        let whole = catch file.readExact(head) { return false }
        return whole and cast(string, head) == Magic
    }
}

internal impl DriverCacheProbe
{
    func start()->DriverCacheProbe => {started: Time.monotonicMilliseconds(), readBytes: processReadBytes()}

    mtd const finish()->DriverShaderCache
    {
        let elapsed = Time.monotonicMilliseconds() - .started
        return DriverShaderCache.find(DriverShaderCache.folder(), elapsed, processReadBytes() - .readBytes)
    }

    private func processReadBytes()->u64
    {
        #static if #os == Swag.TargetOs.Windows
        {
            var counters: Win32.IO_COUNTERS
            #[Swag.Trusted("Windows writes one IO_COUNTERS, which is there, and the process handle needs no release")]
            {
                discard Win32.GetProcessIoCounters(Win32.GetCurrentProcess(), ref counters)
            }

            return counters.ReadTransferCount
        }
        else
        {
            return 0
        }
    }
}
