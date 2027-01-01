#global internal
#global namespace Semantic

using Core

// The files of the runtime that a program reads together, the first time that it needs one of them.
//
// Those that it can need alone are in `library.swg`, `buildconfig.swg` and `context.swg`. The intrinsics have no code, and the
// limits are in the text of the compiler. The files of Linux, those of Windows and those of the test command come last.
private const RuntimeNames: [44] string = [
    "atomic.swg",
    "bootstrapallocator.swg",
    "commandline.swg",
    "computeplacement.swg",
    "core.swg",
    "error.swg",
    "executor.swg",
    "floattext.swg",
    "integertext.swg",
    "memory.swg",
    "movedfunc.swg",
    "panictext.swg",
    "parallel.swg",
    "print.swg",
    "processstorage.swg",
    "procpressure.swg",
    "scheduler.policy.swg",
    "scratchallocator.swg",
    "stringcompare.swg",
    "symbols.swg",
    "symbols.table.swg",
    "sync.swg",
    "task.swg",
    "tests.swg",
    "thread.swg",
    "tls.swg",
    "valueborrow.swg",
    "work.swg",
    "workpressure.swg",
    "os.linux.exception.swg",
    "os.linux.pressure.swg",
    "os.linux.process.swg",
    "os.linux.swg",
    "os.linux.symbols.swg",
    "os.linux.memory.swg",
    "os.win32.swg",
    "allocator.pages.swg",
    "allocator.swg",
    "scheduler.swg",
    "allocator.testing.swg",
    "commandline.testing.swg",
    "core.testing.swg",
    "error.testing.swg",
    "print.testing.swg"]

// The reservation also covers sources that are only active on another target.
const RuntimeSourceLimit = cast(u32, RuntimeNames.count)

private const FirstLinux  = 29_u64
private const Windows     = 35_u64
private const FirstCommon = 36_u64     // Those of the allocator, whose code follows the one of the system
private const FirstTest   = 39_u64

private const RuntimeSources: [RuntimeNames.count] [..] const u8 = [
    #run codeOf(#include("../../../../../../runtime/atomic.swg")),
    #run codeOf(#include("../../../../../../runtime/bootstrapallocator.swg")),
    #run codeOf(#include("../../../../../../runtime/commandline.swg")),
    #run codeOf(#include("../../../../../../runtime/computeplacement.swg")),
    #run codeOf(#include("../../../../../../runtime/core.swg")),
    #run codeOf(#include("../../../../../../runtime/error.swg")),
    #run codeOf(#include("../../../../../../runtime/executor.swg")),
    #run codeOf(#include("../../../../../../runtime/floattext.swg")),
    #run codeOf(#include("../../../../../../runtime/integertext.swg")),
    #run codeOf(#include("../../../../../../runtime/memory.swg")),
    #run codeOf(#include("../../../../../../runtime/movedfunc.swg")),
    #run codeOf(#include("../../../../../../runtime/panictext.swg")),
    #run codeOf(#include("../../../../../../runtime/parallel.swg")),
    #run codeOf(#include("../../../../../../runtime/print.swg")),
    #run codeOf(#include("../../../../../../runtime/processstorage.swg")),
    #run codeOf(#include("../../../../../../runtime/procpressure.swg")),
    #run codeOf(#include("../../../../../../runtime/scheduler.policy.swg")),
    #run codeOf(#include("../../../../../../runtime/scratchallocator.swg")),
    #run codeOf(#include("../../../../../../runtime/stringcompare.swg")),
    #run codeOf(#include("../../../../../../runtime/symbols.swg")),
    #run codeOf(#include("../../../../../../runtime/symbols.table.swg")),
    #run codeOf(#include("../../../../../../runtime/sync.swg")),
    #run codeOf(#include("../../../../../../runtime/task.swg")),
    #run codeOf(#include("../../../../../../runtime/tests.swg")),
    #run codeOf(#include("../../../../../../runtime/thread.swg")),
    #run codeOf(#include("../../../../../../runtime/tls.swg")),
    #run codeOf(#include("../../../../../../runtime/valueborrow.swg")),
    #run codeOf(#include("../../../../../../runtime/work.swg")),
    #run codeOf(#include("../../../../../../runtime/workpressure.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.exception.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.pressure.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.process.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.symbols.swg")),
    #run codeOf(#include("../../../../../../runtime/os.linux.memory.swg")),
    #run codeOf(#include("../../../../../../runtime/os.win32.swg")),
    #run codeOf(#include("../../../../../../runtime/allocator.pages.swg")),
    #run codeOf(#include("../../../../../../runtime/allocator.swg")),
    #run codeOf(#include("../../../../../../runtime/scheduler.swg")),
    #run codeOf(#include("../../../../../../runtime/allocator.testing.swg")),
    #run codeOf(#include("../../../../../../runtime/commandline.testing.swg")),
    #run codeOf(#include("../../../../../../runtime/core.testing.swg")),
    #run codeOf(#include("../../../../../../runtime/error.testing.swg")),
    #run codeOf(#include("../../../../../../runtime/print.testing.swg"))]

// Returns the source of each name.
func plainRuntime()->[..] const string => cast([..] const string, RuntimeSources)

// The same sources in one stream, one after the other, for the programs that compile the text of shaders: it uses none of
// them unless it is wrong.
private struct PackedRuntime
{
    bytes: [..] const u8
    ends:  [RuntimeNames.count] u64     // Where each source ends in the text
}

private const PackedSources = #run packRuntime()

private func packRuntime()->PackedRuntime
{
    var ends: [RuntimeNames.count] u64
    var text: String
    for source, i in RuntimeSources
    {
        text.append(cast(string, source))
        ends[i] = text.count
    }

    let packed = expect Compress.Lz4.compress(text.toSlice())
    let bytes  = cast([*] u8, Memory.alloc(packed.count))
    Memory.copy(bytes, unwrap packed.buffer, packed.count)
    return {Swag.makeSlice(bytes, packed.count), ends}
}

private struct OpenedRuntime
{
    bytes: Array!{u8}
    texts: Array!{string}
}

private var g_OpenedRuntime: Swag.Once!{OpenedRuntime}

func packedRuntime()->[..] const string => g_OpenedRuntime.get(func()->OpenedRuntime => openRuntime()).texts.toSlice()

private func openRuntime()->OpenedRuntime
{
    Memory.useProcessAllocator()
    var result: #returntype
    result.bytes = expect Compress.Lz4.decompress(PackedSources.bytes, PackedSources.ends[RuntimeNames.count - 1])
    let text  = cast(string, result.bytes.toSlice())
    var start = 0_u64
    for end in PackedSources.ends
    {
        result.texts.add(text[start until end])
        start = end
    }

    return result
}

// What ends the allocator in a process that goes on. Each part follows its source, which alone reaches what it
// frees.
private const RegistryText = """


    func __storageOf(key, size: u32)->maybe *void
    {
    if not __isHosted and __isCompiler == 0 { return __hostProcessStorage(key, size) }
    let made = __LinuxRT.mmap(null, size, __LinuxRT.ProtectReadWrite, __LinuxRT.MapPrivateAnonymous, -1, 0)
    return cast(s64, made) == -1 ? null : made
    }

    func __closeStorage(address: *void, size: u64) { discard __LinuxRT.munmap(address, size) }

    func __closePageRegistry()
    {
    let known = Swag.atomicExchange(ref linuxPageRegistryCache, 0)
    if known != 0 { discard __LinuxRT.munmap(cast(*void, known), #sizeof(LinuxPageRegistry)) }
    }

    """

// The values that the calls hold are those of the program alone, for the same reason as its pages.
private const BorrowStorageText = """


    func __closeBorrows()
    {
    let registry = Swag.atomicExchange(ref g_ValueBorrowRegistryAddress, 0)
    let extent   = Swag.atomicExchange(ref g_ValueBorrowExtentAddress, 0)
    if registry != 0 { __closeStorage(cast(*void, registry), #sizeof(ValueBorrowRegistry)) }
    if extent != 0 { __closeStorage(cast(*void, extent), #sizeof(ValueBorrowExtent)) }
    }

    func __valueBorrowForget() { __valueBorrowReset() }

    #[Swag.NoReturn]
    func __borrowPanic(message: string, loc: SourceCodeLocation)
    {
    if __isInterpreted != 0 { __failWith(__heap.host, 5, message, loc) }
    Swag.safetyPanic(message, loc)
    }

    func __reportHeld(address, size, start, held, place: u64, location: *const SourceCodeLocation)
    {
    let found = ValueBorrowConflict{address: start, size: held, location: cast(maybe *const SourceCodeLocation, place)}
    valueBorrowPanic(address, size, ref found, location)
    }

    """

// Windows keeps the registry of its pages itself. It finds each reservation without help.
private const WindowsText = """


    func __closePageRegistry() {}
    func __closeStorage(address: *void, size: u64) {}
    func __storageOf(key, size: u32)->maybe *void => __hostProcessStorage(key, size)

    """

private const PagesText = """


    func __closeArenas()
    {
    var arena = g_AllocatorArenaFirst
    while arena
    {
    let next = arena.next
    __hostPageRelease(arena.reserveBase, AllocatorArenaSize + AllocatorSegmentSize)
    __bootstrapFree(cast([*] void, arena))
    arena = next
    }

    g_AllocatorArenaFirst  = null
    g_AllocatorArenaLast   = null
    g_AllocatorFreeSegment = null
    }

    """

private const AllocatorText = """


    func __closeAllocatorKeys()
    {
    let cache = atomicGet(ref g_AllocatorThreadHeapFlsId)
    let fast  = atomicGet(ref g_AllocatorThreadHeapTlsId)
    if cache != AllocatorInvalidFlsId { __hostThreadStorageFree(cache) }
    if fast != AllocatorInvalidTlsId { __hostTlsFree(fast) }
    }

    """

// Gives a program a scheduler of its own, in a process where the compiler has one too. The registry of its pages is
// also its own.
//
// The process keeps the address of the first scheduler it sees, for all the programs that share it. A program
// that runs inside the compiler must not find that one, nor leave its own to the next program.
private const SchedulerText = """


    func __schedulerOf(key: u32, created: *void)->*void => __isHosted or __isCompiler != 0 ? created : __hostProcessSingleton(key, created)

    func __closeScheduler()
    {
    let known = g_Scheduler.load()
    __shutdownScheduler()
    if known == 0
    {
        return
    }
    let pool = cast(*Scheduler, known)
    __bootstrapFree(cast(maybe [*] void, pool.shards))
    __bootstrapFree(cast(maybe [*] void, pool.workers))
    __bootstrapFree(cast(maybe [*] void, pool))
    }

    """

// Holds these sources for a program.
#[Swag.NoCopy]
struct RuntimeFiles
{
    count:     u32
    files:     [RuntimeNames.count] SourceFile     // Texts
    syntaxes:  [RuntimeNames.count] SyntaxUnit     // Tokens and trees
    names:     HashSet!{string}                    // What they declare, once something asks
    isStarted: bool     // The tasks do the work, or did
    reading:   Swag.TaskGroup                      // Parses the sources
    naming:    Swag.TaskGroup                      // Finds the names
}

impl RuntimeFiles
{
    mtd opDrop()
    {
        .reading.wait()
        .naming.wait()
    }

    // Forgets the previous program.
    mtd clear()
    {
        .reading.wait()
        .naming.wait()
        .names.clear()
        .count     = 0
        .isStarted = false
    }

    // Starts to parse the sources and to find the names on other threads, for a program that needs them for sure.
    mtd start(program: *const Program)
    {
        .list(program)
        .isStarted = true
        let options         = libraryOptions(program)
        let system          = program.system
        let files: func||() = func|me, options|() { me.parse(options) }
        .reading.spawn(files)
        let hasTests        = program.hasTests
        let texts           = runtimeTexts(program)
        let names: func||() = func|me, texts, system, hasTests|() { me.note(texts, system, hasTests) }
        .naming.spawn(names)
    }

    // Waits for the sources, or parses them when nothing asked for them before.
    mtd finish(program: *const Program)
    {
        if .isStarted
        {
            .reading.wait()
            return
        }

        .list(program)
        .parse(libraryOptions(program))
    }

    private mtd note(texts: [..] const string, system: Swag.TargetOs, hasTests: bool) { noteRuntimeNames(ref .names, texts, system, hasTests) }

    private mtd parse(options: LexOptions)
    {
        for i in .count
        {
            .syntaxes[i].parse(ref .files[i], options)
        }
    }

    private mtd list(program: *const Program)
    {
        let texts = runtimeTexts(program)
        for i in FirstLinux
        {
            .add(RuntimeNames[i], texts[i], RuntimeNames[i] == "valueborrow.swg" ? BorrowStorageText : "")
        }

        let isWindows = program.system == .Windows
        for i in FirstLinux until Windows where not isWindows
        {
            .add(RuntimeNames[i], texts[i], i + 1 == Windows ? RegistryText : "")
        }

        if isWindows
        {
            .add(RuntimeNames[Windows], texts[Windows], WindowsText)
        }

        .add(RuntimeNames[FirstCommon], texts[FirstCommon], PagesText)
        .add(RuntimeNames[FirstCommon + 1], texts[FirstCommon + 1], AllocatorText)
        .add(RuntimeNames[FirstCommon + 2], texts[FirstCommon + 2], String.join(SchedulerText, "\nconst __isHosted = ", program.isFile ? "false\n" : "true\n").toString())
        for i in FirstTest until RuntimeNames.count where program.hasTests
        {
            .add(RuntimeNames[i], texts[i])
        }
    }

    // Adds a source, with more functions at its end.
    private mtd add(name, source: string, last = "")
    {
        var text = String.from(source)

        // list() has already selected the target's system files. Keeping their global condition
        // would defer all their names while a struct is being resolved, including MutexRW, which
        // the allocator can need as the first runtime type in that struct.
        if Utf8.startsWith(name, "os.linux")
        {
            text.replace("#global if #os == Swag.TargetOs.Linux", "// #global if #os == Swag.TargetOs.Linux")
        }
        else if name == "os.win32.swg"
        {
            text.replace("#global if #os == Swag.TargetOs.Windows", "// #global if #os == Swag.TargetOs.Windows")
        }

        if last.count
        {
            // The program can have a registry and a scheduler of its own.
            text.replace("let registry = __hostProcessStorage(", "let registry = __storageOf(")
            text.replace("cast(*Scheduler, __hostProcessSingleton(", "cast(*Scheduler, __schedulerOf(")
            text.replace("let shared = __hostProcessStorage(", "let shared = __storageOf(")
            text.replace("Swag.safetyPanic(cast(", "__borrowPanic(cast(")
            text.append(last)
        }

        if name == "allocator.swg"
        {
            // A block that a call holds is given back where the program says so, and not in the allocator.
            text.replace("mtd freeFast(address: u64)", "mtd freeFast(address: u64, location: SourceCodeLocation)")
            text.replace(".freeFast(cast(u64, request.address))", ".freeFast(cast(u64, request.address), request.callerLoc)")
            text.replace("let location = #curlocation", "")
        }

        if name == "tests.swg"
        {
            // The variable that a failed check sets is already known.
            text.replace("var g_TestFailed: ", "//var g_TestFailed: ")
        }

        .files[.count] = SourceFile.fromText(name, text.toString())
        .count         += 1
    }
}

// Adds these sources to a program, inside the namespace of the runtime.
func addRuntime(program: *Program)
{
    let space   = runtimeScope(program)
    let runtime = ref program.library.runtime
    runtime.finish(program)
    for i in runtime.count
    {
        discard addParsed(program, ref runtime.files[i], ref runtime.syntaxes[i], space)
    }
}

// Returns whether the sources of the runtime declare a name that programs can use.
//
// They have nothing for the text of a shader. A shader inside a module needs them for the types of the module.
func isRuntimeName(program: *Program, name: string)->bool
{
    if program.isShaderText
    {
        return false
    }

    let runtime = ref program.library.runtime
    if runtime.isStarted
    {
        runtime.naming.wait()
    }
    else if runtime.names.count == 0
    {
        noteRuntimeNames(ref runtime.names, runtimeTexts(program), program.system, program.hasTests)
    }

    return runtime.names.contains(name)
}

private func noteRuntimeNames(names: *HashSet!{string}, texts: [..] const string, system: Swag.TargetOs, hasTests: bool)
{
    noteNames(names, cast(string, ContextSource))
    noteNames(names, cast(string, BuildSource))
    for text, i in texts
    {
        let isLinux = i >= FirstLinux and i < Windows
        if (not isLinux or system != .Windows) and
           (i != Windows or system == .Windows) and
           (i < FirstTest or hasTests)
        {
            noteNames(names, text)
        }
    }
}

// Returns the sources of the runtime, in the order of their names.
private func runtimeTexts(program: *const Program)->[..] const string => program.parts!.runtime()

// Adds the names that a source declares.
//
// Declarations start a line. Those of a namespace that the source opens are one step to the right, as are a
// few that programs cannot use, which does not matter.
private func noteNames(names: *HashSet!{string}, source: string)
{
    var i = 0_u64
    while i < source.count
    {
        var at = i
        while at < source.count and source[at] == ' '
        {
            at += 1
        }

        var end = at
        while end < source.count and source[end] != '\n'
        {
            end += 1
        }

        if at == i or at - i == 4
        {
            noteName(names, source[at until end])
        }

        i = end + 1
    }
}

// Adds the name of the declaration that a line starts, if any.
private func noteName(names: *HashSet!{string}, line: string)
{
    for access in ["internal ", "public "] where Utf8.startsWith(line, access)
    {
        noteName(names, line[access.count until line.count])
        return
    }

    for word in ["struct ", "enum ", "interface ", "func ", "alias ", "const ", "var ", "namespace "]
    {
        if not Utf8.startsWith(line, word)
        {
            continue
        }

        var end = word.count
        while end < line.count and (Latin1.isLetterOrDigit(line[end]) or line[end] == '_')
        {
            end += 1
        }

        names.add(line[word.count until end])
        return
    }
}
