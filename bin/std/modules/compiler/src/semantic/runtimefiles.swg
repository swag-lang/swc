#global internal
#global namespace Semantic

using Core

// The sources of the runtime that a program reads together, the first time that it needs one of them.
//
// Those that it can need alone are in `library.swg`, `buildconfig.swg` and `context.swg`. The intrinsics have no code, and the
// limits are in the text of the compiler.
private const RuntimeSources: [24] [..] const u8 = [
    #include("../../../../../runtime/atomic.swg"),
    #include("../../../../../runtime/bootstrapallocator.swg"),
    #include("../../../../../runtime/commandline.swg"),
    #include("../../../../../runtime/core.swg"),
    #include("../../../../../runtime/error.swg"),
    #include("../../../../../runtime/executor.swg"),
    #include("../../../../../runtime/memory.swg"),
    #include("../../../../../runtime/os.linux.exception.swg"),
    #include("../../../../../runtime/os.linux.pressure.swg"),
    #include("../../../../../runtime/os.linux.process.swg"),
    #include("../../../../../runtime/os.linux.swg"),
    #include("../../../../../runtime/os.linux.symbols.swg"),
    #include("../../../../../runtime/parallel.swg"),
    #include("../../../../../runtime/print.swg"),
    #include("../../../../../runtime/scratchallocator.swg"),
    #include("../../../../../runtime/symbols.swg"),
    #include("../../../../../runtime/sync.swg"),
    #include("../../../../../runtime/task.swg"),
    #include("../../../../../runtime/tests.swg"),
    #include("../../../../../runtime/thread.swg"),
    #include("../../../../../runtime/tls.swg"),
    #include("../../../../../runtime/valueborrow.swg"),
    #include("../../../../../runtime/work.swg"),
    #include("../../../../../runtime/workpressure.swg")]

// Their names, for the errors.
private const RuntimeNames: [24] string = [
    "atomic.swg", "bootstrapallocator.swg", "commandline.swg", "core.swg",
    "error.swg", "executor.swg", "memory.swg", "os.linux.exception.swg",
    "os.linux.pressure.swg", "os.linux.process.swg", "os.linux.swg", "os.linux.symbols.swg",
    "parallel.swg", "print.swg", "scratchallocator.swg", "symbols.swg",
    "sync.swg", "task.swg", "tests.swg", "thread.swg",
    "tls.swg", "valueborrow.swg", "work.swg", "workpressure.swg"]

private const MemorySource    = #include("../../../../../runtime/os.linux.memory.swg")
private const PagesSource     = #include("../../../../../runtime/allocator.pages.swg")
private const AllocatorSource = #include("../../../../../runtime/allocator.swg")
private const SchedulerSource = #include("../../../../../runtime/scheduler.swg")

// What ends the allocator in a process that goes on. Each part follows its source, which alone reaches what it
// frees.
private const RegistryText = """

func __storageOf(key, size: u32)->maybe *void
{
    if not __isHosted and __isCompiler == 0 { return __hostProcessStorage(key, size) }
    let made = __LinuxRT.mmap(null, size, __LinuxRT.ProtectReadWrite, __LinuxRT.MapPrivateAnonymous, -1, 0)
    return cast(s64, made) == -1 ? null : made
}

func __closePageRegistry()
{
    let known = Swag.atomicExchange(ref linuxPageRegistryCache, 0)
    if known != 0 { discard __LinuxRT.munmap(cast(*void, known), #sizeof(LinuxPageRegistry)) }
}
"""

private const PagesText = """

func __closeArenas()
{
    for i in g_AllocatorArenaCount
    {
        __hostPageRelease(g_AllocatorArenas[i].reserveBase, AllocatorArenaSize + AllocatorSegmentSize)
    }

    g_AllocatorArenaCount  = 0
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
    if known == 0 { return; }
    let pool = cast(*Scheduler, known)
    __bootstrapFree(cast(maybe [*] void, pool.shards))
    __bootstrapFree(cast(maybe [*] void, pool.workers))
    __bootstrapFree(cast(maybe [*] void, pool))
}
"""

// Those that only the test command has.
private const RuntimeTestSources: [4] [..] const u8 = [
    #include("../../../../../runtime/allocator.testing.swg"), #include("../../../../../runtime/core.testing.swg"),
    #include("../../../../../runtime/error.testing.swg"), #include("../../../../../runtime/print.testing.swg")]

private const RuntimeTestNames: [4] string = ["allocator.testing.swg", "core.testing.swg", "error.testing.swg", "print.testing.swg"]

// Adds these sources to a program, inside the namespace of the runtime.
func addRuntime(program: *Program)
{
    let space = runtimeScope(program)
    for source, i in RuntimeSources
    {
        discard addLibrary(program, RuntimeNames[i], cast(string, source), space)
    }

    addWithText(program, space, "os.linux.memory.swg", MemorySource, RegistryText)
    addWithText(program, space, "allocator.pages.swg", PagesSource, PagesText)
    addWithText(program, space, "allocator.swg", AllocatorSource, AllocatorText)
    addWithText(program, space, "scheduler.swg", SchedulerSource, SchedulerText)
    for source, i in RuntimeTestSources where program.hasTests
    {
        discard addLibrary(program, RuntimeTestNames[i], cast(string, source), space)
    }
}

// Adds a source with more functions at its end.
private func addWithText(program: *Program, space: SymbolId, name: string, source: [..] const u8, last: string)
{
    var text = String.from(cast(string, source))
    if last == RegistryText
    {
        text.replace("let registry = __hostProcessStorage(", "let registry = __storageOf(")
    }
    else if last == SchedulerText
    {
        text.replace("__hostProcessSingleton(", "__schedulerOf(")
        text.append(program.isFile ? "\nconst __isHosted = false\n" : "\nconst __isHosted = true\n")
    }

    text.append(last)
    discard addLibrary(program, name, text.toString(), space)
}

// Returns whether the sources of the runtime declare a name that programs can use.
func isRuntimeName(program: *Program, name: string)->bool
{
    let names = ref program.library.names
    if names.count == 0
    {
        noteNames(names, ContextSource)
        noteNames(names, BuildSource)
        noteNames(names, MemorySource)
        noteNames(names, PagesSource)
        noteNames(names, AllocatorSource)
        noteNames(names, SchedulerSource)
        for source in RuntimeSources
        {
            noteNames(names, source)
        }
    }

    return names.contains(name)
}

// Adds the names that a source declares.
//
// Declarations start a line. Those of a namespace that the source opens are one step to the right, as are a
// few that programs cannot use, which does not matter.
private func noteNames(names: *HashSet!{string}, source: [..] const u8)
{
    let text = cast(string, source)
    var i    = 0_u64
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
            noteName(names, text[at until end])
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

    for word in ["struct ", "enum ", "interface ", "func ", "alias ", "const ", "namespace "]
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
