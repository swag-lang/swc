#global internal
#global namespace Semantic

using Core

const ContextSource: [..] const u8 = #include("../../../../../runtime/context.swg")

// The functions of the host that [[ContextText]] needs, whatever runs the program.
//
// `ReserveMemory` gives the address of new memory, or zero. `ReadArguments` writes the arguments, each
// one followed by a zero, and returns their size, which can be more than `capacity`. `StopWithPanic`
// does not return, except for a warning: `kind` is one of [[MessageKind]]. `ReportCheck` keeps a check that
// does not hold while a test runs, and returns zero otherwise. `EndChecks` forgets them unless the test
// failed. The first argument is [[Compiler.LoweringOptions.context]].
private const ContextHostText = """
namespace Swag
{
    func __ReserveMemory(host, size: u64)->u64;
    func __ReleaseMemory(host, address, size: u64);
    func __ReadArguments(host: u64, buffer: u64, capacity: u64)->u64;
    func __StopWithPanic(host, text, count, file, fileCount: u64, line, column, kind: u32);
    func __ReportCheck(host, text, count, file, fileCount: u64, line, column: u32)->u64;
    func __EndChecks(host, isFailed: u64);
}
"""

// What a program stops for, or a warning, as the numbers of [[ProcessText]].
enum MessageKind: u8
{
    Panic
    Error     // Of `Swag.compilerError`
    Warning
    Assertion
    Check
    Safety    // A check of the runtime that a source asks for
}

// Returns the kind that a program gives as a number.
func messageKindOf(number: u64)->MessageKind
{
    for kind in MessageKind where cast(u64, kind) == number
    {
        return kind
    }

    return .Panic
}

// What stands behind `Swag.args`, `Swag.processInfo`, `Swag.panic` and `Swag.jit`, which a program can use
// without a context.
private const ProcessText = """
namespace Swag
{
    var __isCompiler: u64
    var __process:    ProcessInfo

    // Calls the hook of the running thread, once the program has a context.
    var __hook: maybe func(maybe string, SourceCodeLocation)

    // Forgets the values that the calls hold, once one did, before the program leaves them.
    var __forgetBorrows: maybe func()

    func __processInfo()->*ProcessInfo => ref __process
    func __jit()->bool => __isCompiler != 0 or __isInterpreted != 0

    // Returns whether a file of tests is started as the compiler starts it, which isolates it.
    func __isTestRun()->bool
    {
        for argument in __args(0) { if argument == "swag.test" { return true } }
        return false
    }

    // Splits the arguments, once. The list follows the texts in the same block.
    func __args(host: u64)->[..] const string
    {
        const None: [..] const string = []
        if let known = __process.arguments { return known }

        let size = __ReadArguments(host, 0, 0)
        if size == 0 { return None }
        let start = (size + 15) & ~15_u64
        let block = __ReserveMemory(host, start + size * #sizeof(string))
        if block == 0 { return None }
        discard __ReadArguments(host, block, size)
        let text  = cast([*] const u8, block)
        let list  = cast([*] string, block + start)
        var count, first = 0_u64
        for i in size
        {
            if text[i] == 0
            {
                list[count] = Swag.makeString(text + first, i - first)
                count += 1
                first = i + 1
            }
        }

        let result = Swag.makeSlice(cast([*] const string, list), count)
        __process.arguments = result
        return result
    }

    func __compilerMessage(host: u64, kind: u32, message: string, loc: SourceCodeLocation)
    {
        if not __jit() { return; }
        let file = loc.fileName orelse ""
        __StopWithPanic(host, cast(u64, message.buffer), message.count, cast(u64, file.buffer), file.count, loc.lineStart, loc.colStart, kind)
    }

    // The hook can leave by itself. One that comes back does not stop the panic.
    #[Swag.NoReturn]
    func __panic(host: u64, message: maybe string, loc: SourceCodeLocation) { __failWith(host, 0, message, loc) }

    // The same for each kind of failure that has a text.
    #[Swag.NoReturn, Swag.NoInline]
    func __failWith(host: u64, kind: u32, message: maybe string, loc: SourceCodeLocation)
    {
        let hook = __hook
        if hook != null { hook(message, loc) }
        if let forget = __forgetBorrows { forget() }

        var text, file: string = ""
        if message != null { text = message }
        if loc.fileName != null { file = loc.fileName }
        __StopWithPanic(host, cast(u64, text.buffer), text.count, cast(u64, file.buffer), file.count, loc.lineStart, loc.colStart, kind)
        unreachable
    }

    // Stops for an error that nothing handles, with its type and its text, each cut to 128 bytes as in the runtime.
    #[Swag.NoReturn, Swag.NoInline]
    func __stopWithError(host: u64, failure: *Error, loc: SourceCodeLocation)
    {
        var buffer: [512] u8
        var count:  u64
        func add(buffer: [*] u8, count: *u64, text: string)
        {
            var size = Swag.min(text.count, 128)
            while size < text.count and size != 0 and text[size] & 0xC0 == 0x80 { size -= 1 }
            for i in size { buffer[(deref count) + i] = text[i] }
            deref count += size
        }

        add(ref buffer[0], ref count, "uncaught runtime error [[")
        if let error = failure.value()
        {
            add(ref buffer[0], ref count, Swag.kindOf(error).fullname orelse "")
            add(ref buffer[0], ref count, "]]")
            if error is BaseError as base
            {
                if let text = base.message
                {
                    if text.count != 0
                    {
                        add(ref buffer[0], ref count, " $ ")
                        add(ref buffer[0], ref count, text)
                    }
                }
            }
        }

        failure.kind = 0
        __panic(host, Swag.makeString(ref buffer[0], count), loc)
    }
}
"""

// The context of a thread, and what the program does with the runtime when it starts and when it ends.
//
// The functions of the runtime give each thread its context. What an interpreter runs, at compile time or
// later, has a single thread, whose context and whose allocator are here.
//
// This allocator cuts pages of 64 KB in blocks of one size, which it keeps in a list once they are free.
// The start of the page tells the size, so that `free` needs nothing but an address. A block that is too
// large for a page has a region of its own. The last few ones freed wait for a block of about their size,
// as the system takes long to give memory and to clear it again, and the other ones go back to it.
private const ContextText = """
namespace Swag
{
    struct __HeapPage
    {
        size:   u64
        base:   u64
        region: u64
    }
    struct __Heap
    {
        host:  u64
        fresh: u64
        limit: u64
        blocks: [52] u64
        next:  [52] u64
        last:  [52] u64
        regions:     [8] u64     // Pages of the free regions, the oldest one first
        regionCount: u64
        regionBytes: u64
    }

    impl __Heap
    {
        mtd newPage()->u64
        {
            if .fresh == .limit
            {
                let base = __ReserveMemory(.host, 0x100000)
                if base == 0 { return 0 }
                .fresh = (base + 0xFFFF) & ~0xFFFF_u64
                .limit = (base + 0x100000) & ~0xFFFF_u64
            }
            let page = .fresh
            .fresh += 0x10000
            return page
        }

        mtd newBlock(size: u64, alignment: u64)->u64
        {
            var wanted = size
            if alignment > 16
            {
                wanted = 32
                while wanted < size or wanted < alignment
                {
                    if wanted > 0x4000 { break }
                    wanted *= 2
                }
            }

            if wanted > 0x4000 { return .newRegion(size, alignment) }

            // The sizes are the multiples of 16, then four between two powers of two.
            var place = 0_u64
            if wanted <= 512
            {
                place  = (wanted + 15) / 16 - 1
                wanted = (place + 1) * 16
            }
            else
            {
                var top = 9_u64
                while (wanted - 1) >> cast(u32, top + 1) != 0 { top += 1 }
                let step = cast(u32, top - 2)
                let part = (wanted - 1) >> step
                place  = 32 + (top - 9) * 4 + (part & 3)
                wanted = (part + 1) << step
            }

            let known = .blocks[place]
            if known != 0
            {
                .blocks[place] = deref cast(*const u64, known)
                return known
            }

            if .next[place] == .last[place]
            {
                let page = .newPage()
                if page == 0 { return 0 }
                let header = cast(*__HeapPage, page)
                header.size = wanted
                let first = wanted & (wanted - 1) == 0 and wanted > 64 ? wanted : 64
                .next[place] = page + first
                .last[place] = page + first + (0x10000 - first) / wanted * wanted
            }

            let result = .next[place]
            .next[place] += wanted
            return result
        }

        mtd newRegion(size, alignment: u64)->u64
        {
            if alignment > 0x8000 or size > 0x7FFF_FFFF_FFFF { return 0 }
            var region = (size + 0x20FFF) & ~0xFFF_u64
            var base   = 0_u64
            var best: u64 = .regions.count
            var least  = region * 2
            for i in .regionCount
            {
                let free = cast(*const __HeapPage, .regions[i]).region
                if free >= region and free < least
                {
                    best  = i
                    least = free
                }
            }

            if best != .regions.count
            {
                base   = cast(*const __HeapPage, .regions[best]).base
                region = least
                .dropRegion(best)
            }
            else
            {
                base = __ReserveMemory(.host, region)
                if base == 0 { return 0 }
            }

            let page   = (base + 0xFFFF) & ~0xFFFF_u64
            let header = cast(*__HeapPage, page)
            let first  = alignment > 64 ? alignment : 64
            header.size   = base + region - page - first
            header.base   = base
            header.region = region
            return page + first
        }

        mtd dropRegion(index: u64)
        {
            .regionBytes -= cast(*const __HeapPage, .regions[index]).region
            .regionCount -= 1
            for i in index until .regionCount { .regions[i] = .regions[i + 1] }
        }

        mtd freeRegion(page: u64)
        {
            const MaxBytes = 0x400_0000_u64
            let region = cast(*const __HeapPage, page).region
            if region > MaxBytes / 2
            {
                __ReleaseMemory(.host, cast(*const __HeapPage, page).base, region)
                return
            }

            while .regionCount == .regions.count or .regionBytes + region > MaxBytes
            {
                let oldest = cast(*const __HeapPage, .regions[0])
                let base   = oldest.base
                let size   = oldest.region
                .dropRegion(0)
                __ReleaseMemory(.host, base, size)
            }

            .regions[.regionCount] = page
            .regionCount += 1
            .regionBytes += region
        }

        mtd freeBlock(address: u64)
        {
            let header = cast(*const __HeapPage, address & ~0xFFFF_u64)
            let size   = header.size
            if size > 0x4000
            {
                .freeRegion(address & ~0xFFFF_u64)
                return
            }

            let place = size <= 512 ? size / 16 - 1 : __Heap.placeOf(size)
            deref cast(*u64, address) = .blocks[place]
            .blocks[place] = address
        }

        func placeOf(size: u64)->u64
        {
            var top = 9_u64
            while (size - 1) >> cast(u32, top + 1) != 0 { top += 1 }
            return 32 + (top - 9) * 4 + ((size - 1) >> cast(u32, top - 2) & 3)
        }
    }

    impl IAllocator for __Heap
    {
        mtd impl alloc(request: *AllocatorRequest)
        {
            let alignment = cast(u64, request.alignment)
            request.address = null
            if request.size == 0 or alignment != 0 and alignment & (alignment - 1) != 0 { return; }
            request.address = cast(maybe *void, .newBlock(request.size, alignment))
        }

        mtd impl realloc(request: *AllocatorRequest)
        {
            let old = cast(u64, request.address)
            if old == 0
            {
                .alloc(request)
                return
            }

            let alignment = cast(u64, request.alignment)
            if alignment != 0 and alignment & (alignment - 1) != 0
            {
                request.address = null
                return
            }

            if request.size == 0
            {
                .freeBlock(old)
                request.address = null
                return
            }

            let room = cast(*const __HeapPage, old & ~0xFFFF_u64).size
            if request.size <= room and request.size >= room / 2 and (alignment == 0 or old & (alignment - 1) == 0) { return; }
            let new = .newBlock(request.size, alignment)
            if new == 0 { return; }
            Swag.memcpy(cast([*] void, new), cast([*] const void, old), Swag.min(Swag.min(request.oldSize, request.size), room))
            .freeBlock(old)
            request.address = cast(*void, new)
        }

        mtd impl free(request: *AllocatorRequest)
        {
            let old = cast(u64, request.address)
            if old != 0
            {
                let guard = __freeGuard
                if guard != null { guard(old, cast(*const __HeapPage, old & ~0xFFFF_u64).size, request.callerLoc) }
                .freeBlock(old)
            }

            request.address = null
        }
    }

    var __heap:           __Heap

    // Looks whether a call holds a value of a block that goes away, once a call held one.
    var __freeGuard: maybe func(u64, u64, SourceCodeLocation)

    var __firstContext:   Context
    var __currentContext: maybe *Context

    #[Swag.NoInline]
    func __openContext(host: u64)->*Context
    {
        __heap.host = host
        let context = ref __firstContext
        let heap    = Swag.makeInterface(ref __heap, __Heap, IAllocator)
        context.allocator        = heap
        context.defaultAllocator = heap
        context.runtimeFlags     = __isCompiler != 0 ? RuntimeFlags.FromCompiler : RuntimeFlags.Zero
        context.tempAllocator.setCapacity(0x400000, heap)
        context.errorAllocator.setCapacity(0x4000, heap)
        __currentContext = context
        __hook           = ref __callHook
        return context
    }

    func __hostedContext(host: u64)->*Context
    {
        let context = __currentContext
        return context != null ? context : __openContext(host)
    }

    func __getContext(host: u64)->*Context => __isInterpreted != 0 ? __hostedContext(host) : __contextOf()

    func __setContext(host: u64, context: *const Context)
    {
        if __isInterpreted == 0
        {
            __useContext(context)
            return
        }

        discard __hostedContext(host)
        __currentContext = cast #unconst (*Context, context)
    }

    func __runtimeFlags(host: u64)->RuntimeFlags => __getContext(host).runtimeFlags

    func __callHook(message: maybe string, loc: SourceCodeLocation)
    {
        let hook = Swag.getContext().panic
        if hook != null { hook(message, loc) }
    }

    func __startProgram()
    {
        if __isInterpreted != 0 { return; }
        __hook = ref __callHook
        __setupRuntime(RuntimeFlags.Zero)
    }

    // Waits for the threads of the runtime, whose code can go away.
    func __stopProgram()
    {
        if __isInterpreted == 0 { __releaseRuntime() }
    }

    // The same for a program that runs inside the compiler, whose process has a scheduler already and goes on
    // after the program.
    func __startHosted()
    {
        __startProgram()

        // The command line of the process, which the runtime reads on Windows, is not that of the program.
        __process.arguments = null
    }

    // A test can stop inside a `catchPanic`, whose frame is no longer there for the panics of the next one.
    var __hookOfTests: maybe func(maybe string, SourceCodeLocation)

    func __readyForTest()
    {
        if let forget = __forgetBorrows { forget() }
        let context = Swag.getContext()
        if context.panicCatch == null
        {
            __hookOfTests = context.panic
            return
        }

        context.panic         = __hookOfTests
        context.panicCatch    = null
        context.curError      = null
        context.errorCaptures = null
        context.hasError      = 0
        context.errorIndex    = 0
        context.traceIndex    = 0
    }

    func __stopHosted()
    {
        if __isInterpreted != 0 { return; }
        __closeScheduler()
        __releaseRuntime()
        __closeAllocatorKeys()
        __closeBorrows()
        __closeArenas()
        __closePageRegistry()
        __closeContextSlot()
    }
}
"""

// Reads the declarations of the context and of the process, unless they are already known. Returns whether it did.
func loadProcess(program: *Program)->bool
{
    let library = ref program.library
    if library.processUnit != 0 or program.hasRuntime
    {
        return false
    }

    discard loadReflection(program)
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    library.processUnit = addLibrary(program, "context", cast(string, ContextSource), RootSymbol)
    discard addLibrary(program, "context.host", ContextHostText, RootSymbol, true)
    discard addLibrary(program, "process", ProcessText, RootSymbol)
    finishLibrary(program, first)
    return true
}

// Adds the function that tells whether a file of tests runs them, and returns its place in the module.
func addTestGuard(program: *Program)->u32
{
    discard loadProcess(program)
    let index = program.symbols[program.find(runtimeScope(program), program.names.intern("__isTestRun"))].index
    resolveSignature(program, index)
    return targetOf(program, index)
}

// Reads the runtime, unless it is already known. Returns whether it did.
//
// Only what the program uses of it is checked and written.
func loadContext(program: *Program)->bool
{
    let library = ref program.library
    if library.contextUnit != 0 or program.hasRuntime
    {
        return false
    }

    discard loadProcess(program)
    discard loadBuild(program)
    discard loadReversed(program)
    discard loadVerdict(program)
    if library.contextUnit != 0
    {
        // One of them needed the rest.
        return true
    }

    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    library.contextUnit = cast(u32, program.units.count)
    addRuntime(program)
    discard addLibrary(program, "context.link", LinkText, RootSymbol)
    discard addLibrary(program, "context.layout", Format.toString("namespace Swag { const __ContextLayout = %_u64 }\n", contextLayout()).toString(), RootSymbol)
    discard addLibrary(program, "context.find", program.isLoaded ? LentContextText : OwnContextText, RootSymbol)
    discard addLibrary(program, "context.borrow", BorrowText, RootSymbol)
    discard addLibrary(program, "context.text", ContextText, RootSymbol)
    discard addLibrary(program, "context.trap", TrapText, RootSymbol)
    finishLibrary(program, first)
    noteInterpreted(program)
    let start = startName(program)
    let stop  = stopName(program)
    let ready = program.hasTests and not program.isFile ? "__readyForTest" : start
    for name in [start, stop, ready, "__trapped", program.describesLinks ? LinkName : start]
    {
        keepEntry(program, name)
    }

    return true
}

// Writes a function of the runtime that the code finds with [[Compiler.Semantic.runtimeEntry]].
private func keepEntry(program: *Program, name: string)
{
    let index = program.symbols[program.find(runtimeScope(program), program.names.intern(name))].index
    resolveSignature(program, index)
    discard targetOf(program, index)
}

// Lets a program recognize the values of the others of its process, whose types have descriptions of their own.
//
// The program can learn late that it loads a library: what looks for a type is only written at the end, and reads
// [[Compiler.Semantic.Program.meetsOthers]] then.
func meetOthers(program: *Program)
{
    if program.meetsOthers or program.hasRuntime
    {
        return
    }

    program.meetsOthers = true
    discard loadContext(program)
    for name in OtherNames
    {
        keepEntry(program, name)
    }

    // The runtime receives the description of what each one looks for. Describing a type can declare functions.
    for i in program.functions.count
    {
        if program.functions[i].kind == .View
        {
            discard describe(program, program.functions[i].receiver)
        }
    }
}

// Returns a number that changes with the code that declares the context, and not with its comments or its spaces.
func contextLayout()->u64
{
    var code: Array!{u8}
    code.reserve(ContextSource.count)
    var isComment = false
    for byte, i in ContextSource
    {
        isComment = byte != '\n' and (isComment or byte == '/' and i + 1 < ContextSource.count and ContextSource[i + 1] == '/')
        if not isComment and byte > ' '
        {
            code.add(byte)
        }
    }

    return Hash.xxHash64(code.toSlice())
}

// Names the functions that start and end the runtime.
func startName(program: *const Program)->string => program.isLoaded ? "__startLoaded" : program.isFile ? "__startProgram" : "__startHosted"
func stopName(program: *const Program)->string  => program.isLoaded ? "__stopLoaded" : program.isFile ? "__stopProgram" : "__stopHosted"

// Returns the code of a function of [[ContextText]].
func runtimeEntry(program: *Program, name: string)->u32
{
    return program.function(program.symbols[program.find(runtimeScope(program), program.names.intern(name))].index).target
}

// Applies what the sources read from the postponed place `first` left for later.
private func finishLibrary(program: *Program, first: u64)
{
    if program.isFlushing
    {
        // The statement that is being applied can need the methods of these types.
        collectBlocks(program, first)
    }

    flushPostponed(program)
}

// Returns whether a name that a scope does not have yet is one that [[Compiler.Semantic.loadContext]] adds to it.
func isMissingContext(program: *Program, place: SymbolId, name: NameId)->bool
{
    let symbol = ref program.symbols[place]
    return program.library.contextUnit == 0 and
           symbol.parent == RootSymbol and
           program.names.get(symbol.name) == "Swag" and
           isRuntimeName(program, program.names.get(name))
}

// Returns whether a field of `Swag.Context` holds what this compiler keeps elsewhere, or nowhere.
//
// The errors of a program are on its stack: these fields would be empty. The numbers of errors under way and
// `errorCaptures` are right as they are, since the runtime keeps none.
func isForgotten(program: *const Program, layout: StructLayout, name: string)->bool
{
    let unit = program.library.processUnit
    if unit == 0 or layout.symbol == 0 or program.symbols[layout.symbol].unit != unit
    {
        return false
    }

    switch name
    {
    case "traces", "errorLevels", "errorBlocks", "exceptionLoc",
         "exceptionParams", "panicStack", "panicStackCount":
        return true

    default: return false
    }
}

// Evaluates one of the functions about the context and the process, whose arguments are computed.
func lowerContext(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let program = body.program
    if kind == .GetContext or kind == .SetContext or kind == .RtFlags
    {
        discard loadContext(program)
    }
    else
    {
        discard loadProcess(program)
    }

    let host = Operand.value(Native.U64, hostContext(body))
    switch kind
    {
    case .GetContext where program.hasRuntime:
        return callLibrary(body, "__contextOf", [], node)

    case .ProcessInfo where program.hasRuntime:
        return callLibrary(body, "__processOf", [], node)

    case .Compiler:
        return callLibrary(body, "__compilerOf", [], node)

    case .Modules:
        return callLibrary(body, "__modulesOf", [], node)

    case .GlobalsToDrop:
        return callLibrary(body, "__globalsOf", [], node)

    case .GetContext:
        return callLibrary(body, "__getContext", [host], node)

    case .ProcessInfo:
        return callLibrary(body, "__processInfo", [], node)

    case .Args:
        return callLibrary(body, "__args", [host], node)

    case .Jit:
        return callLibrary(body, "__jit", [], node)

    case .RtFlags:
        return callLibrary(body, "__runtimeFlags", [host], node)

    case .SetContext:
        let type  = program.types.pointerTo(libraryType(program, "Context"), .Const)
        var value = values[0]
        if value.kind == .Place and body.kindOf(value.type) == .Struct
        {
            // The context is used where it is.
            value = Operand.value(program.types.pointerTo(value.type), body.builder.addressAt(value.first, value.bits))
        }

        let context = convert(body, value, type, list[0])
        if context.isError()
        {
            return context
        }

        let result = program.hasRuntime
                     ? callLibrary(body, "__useContext", [context], node)
                     : callLibrary(body, "__setContext", [host, context], node)
        body.builder.markContext(body.scalar(context))
        return result

    case .CompilerError, .CompilerWarning:
        let text  = convert(body, values[0], Native.String, list[0])
        let place = convert(body, values[1], locationType(program), list[1])
        let rank  = Operand.constant(Native.U32, cast(u64, kind == .CompilerError ? MessageKind.Error : MessageKind.Warning))
        return text.isError() or place.isError()
               ? Operand.error()
               : callLibrary(body, "__compilerMessage", [host, rank, text, place], node)

    default:
        let message = convert(body, values[0], program.types.withFlags(Native.String, .Maybe), list[0])
        let place   = convert(body, values[1], locationType(program), list[1])
        if message.isError() or place.isError()
        {
            return Operand.error()
        }

        let rank = Operand.constant(Native.U32, cast(u64, kind == .SafetyPanic ? MessageKind.Safety : MessageKind.Panic))
        discard callLibrary(body, "__failWith", [host, rank, message, place], node)
        body.builder.trap(.Unreachable)
        return Operand.nothing()
    }
}

// ------------------------------------------------------------------------------------------------
// Compile time

// Holds what an evaluation at compile time asked the compiler for.
struct CompilerMemory
{
    blocks:   Array!{[..] u8}             // Memory of its allocator
    pages:    Array!{ExecutableMemory}     // Memory that it asked to Windows
    slots:    Array!{u64}                 // What it keeps for each thread, in Windows
    size:     u64     // Their size
    stop:     CompilerMessage             // What stopped it
    messages: Array!{CompilerMessage}     // What it said before it went on
    hasPanic: bool
    printed:  String     // What it printed
    hasClock: bool       // It asked for the time
    canPrint: bool
}

// Holds a message of the program at compile time and its place.
struct CompilerMessage
{
    text:   String
    file:   String
    line:   u32
    column: u32
    kind:   MessageKind
}

impl CompilerMemory
{
    // Returns whether the evaluation told nothing, and asked nothing that changes from one time to the next.
    mtd const isSilent()->bool => .printed.isEmpty() and .messages.isEmpty() and not .hasClock

    mtd release()
    {
        for block in .blocks
        {
            Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
        }

        .pages.clear()
        .slots.clear()
        .messages.clear()
        .printed.clear()
        .blocks.clear()
        .size     = 0
        .hasClock = false
    }
}

// Returns the bytes that the allocator of [[ContextText]] gave with `address`, or nothing.
func allocationOf(memory: maybe *const CompilerMemory, address: u64)->[..] const u8
{
    if memory == null
    {
        return []
    }

    // The header of a page: the size of its blocks, then the base and the size of the region of a large one.
    const Page = 0x1_0000_u64
    for block in memory.blocks
    {
        let base = cast(u64, block.buffer)
        if address - #wrap base >= block.count
        {
            continue
        }

        // A region holds one block, which ends with it.
        let first = cast([*] const u64, base + Page - 1 & ~(Page - 1))
        if first[1] == base and first[2] == block.count
        {
            return Swag.makeSlice(cast([*] const u8, base + block.count - first[0]), first[0])
        }

        let page  = address & ~(Page - 1)
        let size  = deref cast(*const u64, page)
        let start = page + (size > 64 and size & (size - 1) == 0 ? size : 64)
        if size == 0 or size > Page or address < start
        {
            break
        }

        return Swag.makeSlice(cast([*] const u8, start + (address - start) / size * size), size)
    }

    return []
}

// Returns where the module data holds a variable of [[ContextText]], or `U64.Max` when nothing uses it.
func contextPlace(program: *Program, name: string)->u64
{
    if program.library.processUnit == 0
    {
        return Swag.U64.Max
    }

    let space  = program.find(RootSymbol, program.names.intern("Swag"))
    let symbol = ref program.symbols[program.find(space, program.names.intern(name))]
    return symbol.state == .Done ? symbol.value.bits : Swag.U64.Max
}

// Tells a program that the compiler runs it.
func markInterpreter(program: *Program, interpreter: *Interpreter)
{
    let place = contextPlace(program, "__isCompiler")
    if place != Swag.U64.Max
    {
        interpreter.touch(place, 1)
        deref cast(*u8, interpreter.dataAddress(place)) = 1
    }
}

// Gives the interpreter the functions of [[ContextHostText]].
func bindContext(program: *Program, interpreter: *Interpreter, memory: *CompilerMemory)
{
    const MemoryLimit = 1024_u64 * 1024 * 1024

    if program.library.processUnit == 0
    {
        return
    }

    for ref host, i in program.module.hosts
    {
        let index = cast(u32, i)
        switch host.name.toString()
        {
        case "Swag.__ReserveMemory": interpreter.bindHost(index, func|memory|(call)
        {
            let size = call.arguments[1]
            if size > MemoryLimit - Math.min(memory.size, MemoryLimit)
            {
                return
            }

            let block = cast([*] u8, Memory.alloc(size, alignment: 16))
            memory.size += size
            memory.blocks.add(Swag.makeSlice(block, size))
            call.interpreter.allowMemory(block, size)
            call.result = cast(u64, block)
        })

        case "Swag.__ReleaseMemory": interpreter.bindHost(index, func|memory|(call)
        {
            for i in memory.blocks.count where cast(u64, memory.blocks[i].buffer) == call.arguments[1]
            {
                let block = memory.blocks[i]
                memory.size -= block.count
                memory.blocks.removeAt(i)
                call.interpreter.forbidMemory(block.buffer)
                Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
                return
            }
        })

        // The compiler has no arguments to give.
        case "Swag.__ReadArguments": interpreter.bindHost(index, func(_) {})

        case "Swag.__StopWithPanic": interpreter.bindHost(index, func|memory|(call)
        {
            var message = CompilerMessage{
                text: readText(call, 1),
                file: readText(call, 3),
                line: cast(u32, call.arguments[5]),
                column: cast(u32, call.arguments[6]),
                kind: messageKindOf(call.arguments[7])}
            if message.kind == .Warning
            {
                memory.messages.add(#move message)
                return
            }

            memory.stop     = #move message
            memory.hasPanic = true
            call.stops      = true
        })

        case "Swag.__ReportCheck": interpreter.bindHost(index, func|memory|(call)
        {
            memory.messages.add(CompilerMessage{
                text: readText(call, 1),
                file: readText(call, 3),
                line: cast(u32, call.arguments[5]),
                column: cast(u32, call.arguments[6]),
                kind: .Check})
            call.result = 1
        })

        default: break
        }
    }
}

// Copies the text that starts at one argument and has the size in the next one.
func readText(call: *const InterpreterHostCall, first: u64)->String
{
    let count = call.arguments[first + 1]
    let text  = call.interpreter.readable(call.arguments[first], count)
    return text == null ? {} : String.from(Swag.makeString(text, count))
}

// Reports the panic or the error that stopped an evaluation.
func reportPanic(body: *Body, memory: *const CompilerMemory, node: NodeId)->Operand
{
    reportMessage(body, memory.stop, node)
    return Operand.error()
}

// Reports a message of an evaluation at the place that the program gave.
func reportMessage(body: *Body, message: *const CompilerMessage, node: NodeId)
{
    let program = body.program
    var problem: DiagnosticId
    var text    = message.text
    switch message.kind
    {
    case .Panic:
        problem = .SemaErrCompilerPanic

    case .Error:
        problem = .SemaErrCompilerError

    case .Warning:
        problem = .SemaWarnCompilerWarning

    case .Safety:
        problem = .SafetyErrRuntime

    case .Assertion, .Check:
        problem = message.kind == .Check ? .SemaErrCheckFailed : .SemaErrAssertFailed
        text    = text.isEmpty() ? {} : String.join(": ", text)
    }

    for i in program.units.count where program.units[i].source.path == message.file and not program.units[i].isOwn
    {
        let unit   = cast(u32, i)
        let tokens = ref program.units[i].syntax.tokens
        let start  = (cast #unconst (*SourceFile, program.units[i].source)).offsetOf(message.line, message.column)
        for ref token, j in tokens.items where token.start == start
        {
            program.reportToken(unit, problem, cast(u32, j), {"because", text})
            return
        }
    }

    body.report(problem, node, {"because", text})
}
