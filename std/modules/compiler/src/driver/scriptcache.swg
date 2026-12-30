#global internal
#global namespace Driver

using Core

// Changes when the files of the cache have another form.
private const CacheVersion = 2_u32

// Holds a compiled script, ready to run in another process.
struct ScriptImage
{
    code:    JitImage
    hosts:   Array!{ScriptHost}     // Functions that it needs, in the order of the module
    entries: Array!{u32}            // Functions to run, in order
    sources: Array!{String}         // Paths of the sources, in the order that gives their positions
}

// Names a function that a script needs.
struct ScriptHost
{
    name:    String
    library: String
    isFree:  bool     // It needs no address
}

// Tells what a compilation read.
struct WatchedPlace
{
    path:  String
    kind:  WatchedKind
    stamp: u64
}

enum WatchedKind: u8
{
    Text          // A file, by what it holds
    File          // A file, by its size and its date
    Directory     // The sources of a directory, by their names, their sizes and their dates
    Missing       // A file that must not exist, because it would be taken instead of another one
}

// Keeps the code of a script from one run to the next, as long as nothing that it comes from changes.
//
// Every script has one file, which holds what the compilation read and the code. It is code that the process runs:
// its directory belongs to the user, and on Linux a file of someone else is not read.
#[Swag.NoCopy]
struct ScriptCache
{
    private
    {
        path:    String            // File of the script in the cache, or nothing when the script cannot have one
        key:     String            // What else the code depends on: the compiler and its options
        start:   Time.DateTime     // Time before the first source was read
        watched: Array!{WatchedPlace}
        modules: u64        // Hash of the modules that the script imports, or zero without any
        places:  u64        // Hash of their directories
        common:  String     // Part of `key` that does not depend on the script
        parent:  String     // Directory of the cache
    }
}

impl ScriptCache
{
    // Prepares the cache of a script, which stays unused when the options give it no place.
    mtd open(options: *const Options, script: string)
    {
        if options.cacheDirectory.isEmpty() or options.compiler.isEmpty()
        {
            return
        }

        let stamp = stampOfFile(options.compiler)
        if stamp == 0
        {
            return
        }

        let choices = choicesOf(options)
        let name    = Format.toString("%\n%\n%", script, choices, options.root)
        .places = Hash.xxHash64(cast([..] const u8, Format.toString("%\n%", choices, options.asksSandbox()).toString()))
        .start  = Time.DateTime.utcNow()
        .key    = Format.toString("%\n%\n%\n%\n%", CacheVersion, name, options.compiler, stamp, options.asksSandbox())
        .common = Format.toString("%\n%\n%\n%\n%", CacheVersion, choices, options.compiler, stamp, options.asksSandbox())
        .parent = options.cacheDirectory
        .path   = Path.combine(options.cacheDirectory, Format.toString("%.jit", Hash.xxHash64(cast([..] const u8, name.toString()))))
    }

    // Returns whether the code of the script can be kept.
    mtd const isOpen()->bool => .path.length != 0

    // Adds the setup of the modules and the places of their sources, which nothing has read yet.
    mtd watchModules(set: *const ModuleSet)
        where ends .watched
    {
        for ref setup in set.modules
        {
            let file  = setup.isScript ? setup.directory : Path.combine(setup.directory, "module.swg")
            let stamp = Hash.xxHash64(cast([..] const u8, setup.file.text()))
            .watched.add(WatchedPlace{file, .Text, stamp})
            for ref path in setup.loaded
            {
                let text = catch SourceFile.fromFile(path.toString()) orelse SourceFile{}
                .watched.add(WatchedPlace{path, .Text, Hash.xxHash64(cast([..] const u8, text.text()))})
            }

            if not setup.isScript
            {
                let source  = Path.combine(setup.directory, "src")
                let sources = stampOfDirectory(source)
                .watched.add(WatchedPlace{source, .Directory, sources})
                let state = Format.toString("%\n%\n%\n%", .modules, source, stamp, sources)
                .places  = Hash.xxHash64(cast([..] const u8, source.toString()), .places)
                .modules = Hash.xxHash64(cast([..] const u8, state.toString()))
            }
        }

        for ref path in set.missing
        {
            .watched.add(WatchedPlace{path, .Missing})
        }
    }

    // Returns the state of the modules that the script imports and of what compiles them.
    mtd const modulesKey()->String => Format.toString("%\n%", .common, .modules)

    // Returns the file that tells how scripts use these modules, or nothing without any.
    mtd const modulesPath()->String
    {
        return .modules == 0 ? String{} : Path.combine(.parent, "modules", Format.toString("%.use", .places))
    }

    // Returns the state of a directory that a module of the script has, or zero when it is not known.
    mtd const stampOfSources(directory: string)->u64
    {
        for ref place in .watched where place.kind == .Directory and place.path == directory
        {
            return place.stamp
        }

        return 0
    }

    // Adds the files that the sources include. One that is newer than the compilation closes the cache: what the
    // program holds can be older.
    mtd watchIncluded(paths: [..] const String)
        where ends .watched
    {
        for ref path in paths
        {
            let info = catch File.info(path.toString())
            {
                .path.clear()
                return
            }

            if info.lastWriteTime >= .start
            {
                .path.clear()
                return
            }

            .watched.add(WatchedPlace{path, .File, stampOfFile(path.toString())})
        }
    }

    // Reads the code of the script, and returns whether it is there and up to date.
    mtd const load(image: *ScriptImage)->bool
    {
        if not .isOpen() or not isOwned(.path)
        {
            return false
        }

        let bytes = catch File.readAllBytes(.path)
        {
            return false
        }

        var reader = CacheReader{}
        if not reader.open(bytes.toSlice()) or reader.text() != .key
        {
            return false
        }

        if not reader.areWatchedSame()
        {
            return false
        }

        reader.readImage(image)
        return not reader.isWrong
    }

    // Writes the code of the script. The next run compiles it again when this is not possible.
    mtd const save(image: *const ScriptImage)
    {
        if not .isOpen()
        {
            return
        }

        var writer: CacheWriter
        writer.text(.key)
        writer.value(.watched.count)
        for ref place in .watched
        {
            writer.text(place.path)
            writer.value(place.kind)
            writer.value(place.stamp)
        }

        writer.writeImage(image)
        writer.save(.path)
    }
}

// Returns what the options change in the code of a script and in what the compiler says of it.
func choicesOf(options: *const Options)->String
{
    var result = Format.toString("%\n%\n%\n%", configurationName(options.configuration), cast(u8, options.optimizationLevel()), options.cpuName(), options.hasDebugInfo)
    for list in [options.warnAsErrors, options.warnAsWarnings, options.warnDisabled]
    {
        result.append("\n")
        for ref name in list
        {
            result.appendFormat("|%", name)
        }
    }

    for ref tag in options.tags
    {
        result.appendFormat("\n%:%:%:%", tag.name, cast(u8, tag.kind), tag.text, tag.bits)
    }

    return result
}

// Writes a file of the cache, which another process can read or write at the same time.
func writeCached(path: string, bytes: [..] const u8)
{
    var parts = [bytes]
    writeCachedParts(path, parts)
}

// Does it for bytes that are not together.
func writeCachedParts(path: string, parts: [..] [..] const u8)
{
    func writeParts(path: string, parts: [..] [..] const u8) fail
    {
        var stream = try File.openWrite(path)
        var at     = 0_u64
        for part in parts
        {
            try stream.writeAllAt(at, part)
            at += part.count
        }
    }

    let directory = Path.directoryName(path) orelse ""
    if not Directory.exists(directory)
    {
        catch Directory.create(directory, recurse: true)
        {
            return
        }
    }

    // A lost entry is compiled again: the rename alone keeps a reader from seeing half of one.
    var staged = File.stage(path)
    catch writeParts(staged.path, parts)
    {
        return
    }

    catch staged.commit(durable: false) {}
}

// Returns the directory of the user that keeps the code of scripts, or nothing when the system names none.
public func cacheDirectory()->String
{
    #static if #os == Swag.TargetOs.Windows
    {
        let home = Env.variable("LOCALAPPDATA")
        return Path.isRooted(home) ? Path.combine(home, "swag", "scripts") : String{}
    }
    else
    {
        let home = Env.variable("HOME")
        return Path.isRooted(home) ? Path.combine(home, ".cache", "swag", "scripts") : String{}
    }
}

// Returns whether a place is as it was when it had this stamp.
func isSame(path: string, kind: WatchedKind, stamp: u64)->bool
{
    switch kind
    {
    case .Text:
        let bytes = catch File.readAllBytes(path)
        {
            return false
        }

        return Hash.xxHash64(bytes.toSlice()) == stamp

    case .File:
        return stampOfFile(path) == stamp

    case .Directory:
        return stampOfDirectory(path) == stamp

    case .Missing:
        return not File.exists(path)
    }
}

// Returns a number that changes with the file, or zero when it does not exist.
func stampOfFile(path: string)->u64
{
    let info = catch File.info(path)
    {
        return 0
    }

    return stampOf(ref info, "")
}

private func stampOf(info: *const File.FileInfo, name: string)->u64
{
    let time  = ref info.lastWriteTime
    let day   = (cast(u64, time.year) * 16 + time.month) * 32 + time.day
    let parts = [info.size, info.identity, ((day * 32 + time.hour) * 64 + time.minute) * 65536 + time.second * 1000_u64 + time.millisecond]
    return Hash.xxHash64(cast([..] const u8, name), Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref parts[0]), #sizeof(parts))))
}

// Returns a number that changes with the sources of a directory and of those inside, whatever the order that the
// system lists them in.
func stampOfDirectory(path: string)->u64
{
    let entries = catch Directory.enumerate(path, {recurse: true, wantDirectories: false})
    {
        return 0
    }

    var result = 1_u64
    for ref entry in entries where Path.hasExtension(entry.fullName, ".swg") or Path.hasExtension(entry.fullName, ".swgs")
    {
        result += #wrap stampOf(entry, entry.fullName)
    }

    return result
}

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func geteuid()->u32
        private func statx(directory: s32, path: [*] const u8, flags: s32, mask: u32, result: *[256] u8)->s32
    }
}

// Returns whether a file exists, and nobody but the user or the administrator of the machine could write it.
func isOwned(path: string)->bool
{
    #static if #os == Swag.TargetOs.Linux
    {
        const CurrentDirectory = -100_s32
        const NoFollow         = 0x100_s32
        const BasicFields      = 0x7FF_u32
        const OwnerAt          = 20_u64
        const ModeAt           = 28_u64
        const OthersWrite      = 0x12_u16
        var native = String.from(path)
        native.append(0_u8)
        var fields: [256] u8
        if statx(CurrentDirectory, native.storage(), NoFollow, BasicFields, ref fields) != 0
        {
            return false
        }

        let owner = deref cast(*const u32, ref fields[OwnerAt])
        let mode  = deref cast(*const u16, ref fields[ModeAt])
        return owner == geteuid() and mode & OthersWrite == 0
    }
    else
    {
        return File.exists(path)
    }
}

// Writes values one after the other.
struct CacheWriter
{
    bytes: Array!{u8}
}

impl CacheWriter
{
    // Writes the values into a file of the cache, with the sum that [[CacheReader.open]] checks.
    mtd save(path: string)
    {
        .value(Hash.xxHash64(.bytes.toSlice()))
        writeCached(path, .bytes.toSlice())
    }

    mtd value!{T}(item: T) { .bytes.add(Swag.makeSlice(cast([*] const u8, ref item), #sizeof(T))) }

    mtd text(item: string)
    {
        .value(item.count)
        .bytes.add(cast([..] const u8, item))
    }

    // Writes items that hold no address.
    mtd items!{T}(list: *const Array!{T})
    {
        .value(list.count)
        .bytes.add(Swag.makeSlice(cast([*] const u8, list.storage()), list.count * #sizeof(T)))
    }

    // Writes these items without their number.
    mtd raw!{T}(list: *const Array!{T})
    {
        .bytes.add(Swag.makeSlice(cast([*] const u8, list.storage()), list.count * #sizeof(T)))
    }

    mtd writeImage(image: *const ScriptImage)
    {
        let code = ref image.code
        .value(code.layout)
        .value(code.stackSize)
        .value(code.first)
        .value(code.end)
        .value(code.routine)
        .value(code.site)
        .value(code.frames)
        .value(code.frameCount)
        .items(ref code.lines)
        .value(code.isOpen)
        .items(ref code.code)
        .items(ref code.pool)
        .items(ref code.data)
        .items(ref code.blocks)
        .value(code.dataSize)
        .items(ref code.links)
        .items(ref code.entries)
        .items(ref code.sites)
        .value(image.hosts.count)
        for ref host in image.hosts
        {
            .text(host.name)
            .text(host.library)
            .value(host.isFree)
        }

        .items(ref image.entries)
        .value(image.sources.count)
        for ref path in image.sources
        {
            .text(path.toString())
        }
    }
}

// Reads what a [[CacheWriter]] wrote, and gives nothing past the end.
struct CacheReader
{
    bytes:   [..] const u8 = []
    at:      u64
    isWrong: bool     // The bytes ended too early
}

impl CacheReader
{
    // Reads what [[CacheWriter.save]] wrote, and returns whether the file is whole.
    mtd open(content: [..] const u8)->bool
        where .bytes keeps content
    {
        const SumSize = #sizeof(u64)
        if content.count < SumSize
        {
            return false
        }

        .at    = content.count - SumSize
        .bytes = content
        let sum = .value!{u64}()
        .at    = 0
        .bytes = content[0 until content.count - SumSize]
        return Hash.xxHash64(.bytes) == sum
    }

    mtd take(size: u64)->[..] const u8
    {
        if size > .bytes.count - .at
        {
            .isWrong = true
            .at      = .bytes.count
            return []
        }

        let first = .at
        .at += size
        return .bytes[first until .at]
    }

    mtd value!{T}()->T
    {
        var result: T
        let source = .take(#sizeof(T))
        if source.count != 0
        {
            Memory.copy(ref result, source.buffer, #sizeof(T))
        }

        return result
    }

    // Returns a number of items, each of one byte at least.
    mtd count()->u64
    {
        let result = .value!{u64}()
        .isWrong = .isWrong or result > .bytes.count
        return .isWrong ? 0 : result
    }

    mtd text()->string
    {
        let source = .take(.count())
        return source.count == 0 ? "" : Swag.makeString(source.buffer, source.count)
    }

    mtd items!{T}(list: *Array!{T})
        where ends list
    {
        let count  = .count()
        let source = .take(count * #sizeof(T))
        if source.count != 0
        {
            list.resize(count)
            Memory.copy(list.storage(), source.buffer, source.count)
        }
    }

    // Reads `count` items that [[CacheWriter.raw]] wrote.
    mtd raw!{T}(list: *Array!{T}, count: u64)
        where ends list
    {
        let source = .take(count * #sizeof(T))
        if source.count != 0
        {
            Memory.copy(list.emplaceAddress(cast(u32, count)), source.buffer, source.count)
        }
    }

    // Reads a list of places, and returns whether each one is as it was when it had its stamp.
    mtd areWatchedSame()->bool
    {
        for _ in .count()
        {
            let path  = .text()
            let kind  = .value!{WatchedKind}()
            let stamp = .value!{u64}()
            if .isWrong or not isSame(path, kind, stamp)
            {
                return false
            }
        }

        return not .isWrong
    }

    mtd readImage(image: *ScriptImage)
    {
        let code = ref image.code
        code.layout     = .value!{X64.Layout}()
        code.stackSize  = .value!{u64}()
        code.first      = .value!{u32}()
        code.end        = .value!{u32}()
        code.routine    = .value!{u32}()
        code.site       = .value!{u32}()
        code.frames     = .value!{u32}()
        code.frameCount = .value!{u32}()
        .items(ref code.lines)
        code.isOpen = .value!{bool}()
        .items(ref code.code)
        .items(ref code.pool)
        .items(ref code.data)
        .items(ref code.blocks)
        code.dataSize = .value!{u64}()
        .items(ref code.links)
        .items(ref code.entries)
        .items(ref code.sites)
        for _ in .count()
        {
            let name    = .text()
            let library = .text()
            image.hosts.add({name, library, .value!{bool}()})
        }

        .items(ref image.entries)
        for _ in .count()
        {
            image.sources.add(.text())
        }
    }
}
