#global internal
#global namespace Semantic

using Core

private const ContextSource: [..] const u8 = #include("../../../../../runtime/context.swg")
private const ScratchSource: [..] const u8 = #include("../../../../../runtime/scratchallocator.swg")

// The functions of the host that [[ContextText]] needs, whatever runs the program.
//
// `ReserveMemory` gives the address of new memory, or zero. `ReadArguments` writes the arguments, each
// one followed by a zero, and returns their size, which can be more than `capacity`. `StopWithPanic`
// does not return. The first argument is [[Compiler.LoweringOptions.context]].
private const ContextHostText = """
namespace Swag
{
    func __ReserveMemory(host, size: u64)->u64;
    func __ReleaseMemory(host, address, size: u64);
    func __ReadArguments(host: u64, buffer: u64, capacity: u64)->u64;
    func __StopWithPanic(host, text, count, file, fileCount: u64, line, column: u32);
}
"""

// What the runtime declares elsewhere, and what stands behind `Swag.getContext` and the functions like it.
//
// A program has a single context: [[Compiler.Semantic.checkThreads]] refuses the ones that start threads.
//
// The allocator cuts pages of 64 KB in blocks of one size, which it keeps in a list once they are free.
// The start of the page tells the size, so that `free` needs nothing but an address. A block that is too
// large for a page has a region of its own. The last few ones freed wait for a block of about their size,
// as the system takes long to give memory and to clear it again, and the other ones go back to it.
private const ContextText = """
namespace Swag
{
    struct ErrorRecord {}
    struct ErrorCapture {}
    struct CancelScope {}
    #[Swag.EnumFlags]
    enum RuntimeFlags: u64 { Zero = 0, FromCompiler = 1 }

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
            if old != 0 { .freeBlock(old) }
            request.address = null
        }
    }

    var __isCompiler:     u64
    var __heap:           __Heap
    var __firstContext:   Context
    var __currentContext: maybe *Context
    var __process:        ProcessInfo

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
        return context
    }

    func __getContext(host: u64)->*Context
    {
        let context = __currentContext
        return context != null ? context : __openContext(host)
    }

    func __setContext(host: u64, context: *const Context)
    {
        discard __getContext(host)
        __currentContext = cast #unconst (*Context, context)
    }

    func __processInfo()->*ProcessInfo => ref __process

    func __jit(host: u64)->bool => __getContext(host).runtimeFlags & RuntimeFlags.FromCompiler != RuntimeFlags.Zero
    func __runtimeFlags(host: u64)->RuntimeFlags => __getContext(host).runtimeFlags

    // Splits the arguments, once. The list follows the texts in the same block.
    func __args(host: u64)->[..] const string
    {
        const None: [..] const string = []
        if let known = __process.arguments { return known }

        let size = __ReadArguments(host, 0, 0)
        if size == 0 { return None }
        discard __getContext(host)
        let start = (size + 15) & ~15_u64
        let block = __heap.newBlock(start + size * #sizeof(string), 16)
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

    // What `__StopWithPanic` reports: 0 for a panic, 1 for an error of the compiler, 2 for a warning.
    var __messageKind: u8

    func __compilerMessage(host: u64, kind: u8, message: string, loc: SourceCodeLocation)
    {
        if not __jit(host) { return; }
        let file = loc.fileName orelse ""
        __messageKind = kind
        __StopWithPanic(host, cast(u64, message.buffer), message.count, cast(u64, file.buffer), file.count, loc.lineStart, loc.colStart)
        __messageKind = 0
    }

    // The hook can leave by itself. One that comes back does not stop the panic.
    #[Swag.NoReturn]
    func __panic(host: u64, message: maybe string, loc: SourceCodeLocation)
    {
        let context = __currentContext
        if context != null
        {
            let hook = context.panic
            if hook != null { hook(message, loc) }
        }

        var text, file: string = ""
        if message != null { text = message }
        if loc.fileName != null { file = loc.fileName }
        __StopWithPanic(host, cast(u64, text.buffer), text.count, cast(u64, file.buffer), file.count, loc.lineStart, loc.colStart)
        unreachable
    }
}
"""

// Tells where a program starts a thread.
struct ThreadStart
{
    unit: u32
    node: NodeId     // The call, or zero when there is none
}

// Reads the declarations of the context, unless they are already known. Returns whether it did.
func loadContext(program: *Program)->bool
{
    let library = ref program.library
    if library.contextUnit != 0 or program.hasRuntime
    {
        return false
    }

    discard loadReflection(program)
    let outer = enterDeclaration(program, RootSymbol)
    defer leaveDeclaration(program, outer)
    let first = program.postponed.count
    library.contextUnit = addLibrary(program, "context", cast(string, ContextSource), RootSymbol)
    discard addLibrary(program, "context.host", ContextHostText, RootSymbol, true)
    discard addLibrary(program, "context.text", ContextText, RootSymbol)
    discard addLibrary(program, "scratch", cast(string, ScratchSource), RootSymbol)
    if program.isFlushing
    {
        // The statement that is being applied can need the methods of these types.
        collectBlocks(program, first)
    }

    flushPostponed(program)
    return true
}

// Returns whether [[Compiler.Semantic.loadContext]] declares a name of the `Swag` namespace.
func isContextName(name: string)->bool
{
    switch name
    {
    case "Context", "ProcessInfo", "Module", "GlobalToDrop", "IAllocator",
         "AllocatorRequest", "ScratchAllocator", "RuntimeFlags", "ExceptionKind",
         "MaxTraces", "ErrorValue", "ErrorBlock", "ErrorInlineCount",
         "ErrorBlockCount", "ErrorRecord", "ErrorCapture", "CancelScope":
        return true

    default: return false
    }
}

// Returns whether a name that a scope does not have yet is one that [[Compiler.Semantic.loadContext]] adds to it.
func isMissingContext(program: *Program, place: SymbolId, name: NameId)->bool
{
    let symbol = ref program.symbols[place]
    return program.library.contextUnit == 0 and
           symbol.parent == RootSymbol and
           isContextName(program.names.get(name)) and
           program.names.get(symbol.name) == "Swag"
}

// Returns whether a field of `Swag.Context` holds what this compiler keeps elsewhere, or nowhere.
//
// The errors of a program are on its stack, and what would read these fields would find nothing.
func isForgotten(program: *const Program, layout: StructLayout, name: string)->bool
{
    let unit = program.library.contextUnit
    if unit == 0 or layout.symbol == 0 or program.symbols[layout.symbol].unit != unit
    {
        return false
    }

    switch name
    {
    case "traces", "errorLevels", "errorBlocks", "exceptionLoc",
         "exceptionParams", "curError", "errorIndex", "traceIndex", "hasError",
         "errorCaptures", "runtimeTlsIdPlusOne", "panicStack", "panicStackCount":
        return true

    default: return false
    }
}

// Evaluates one of the functions about the context and the process, whose arguments are computed.
func lowerContext(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let program = body.program
    discard loadContext(program)
    let host = Operand.constant(Native.U64, program.context)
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
        return callLibrary(body, "__jit", [host], node)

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

        return program.hasRuntime
               ? callLibrary(body, "__useContext", [context], node)
               : callLibrary(body, "__setContext", [host, context], node)

    case .CompilerError, .CompilerWarning:
        let text  = convert(body, values[0], Native.String, list[0])
        let place = convert(body, values[1], locationType(program), list[1])
        let rank  = Operand.constant(Native.U8, kind == .CompilerError ? 1 : 2)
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

        discard callLibrary(body, "__panic", [host, message, place], node)
        body.builder.trap(.Unreachable)
        return Operand.nothing()
    }
}

// Remembers the call of a foreign function that starts a thread.
func noteThread(body: *Body, function: u32, node: NodeId)
{
    let program = body.program
    let library = ref program.library
    let origin  = program.origins[program.function(function).attributes.foreign - 1]
    let symbol  = origin.symbol != 0 ? origin.symbol : program.symbols[program.function(function).symbol].name
    let name    = program.names.get(symbol)
    if library.thread.node == 0 and (name == "pthread_create" or name == "CreateThread")
    {
        library.thread = {body.unit, node}
    }
}

// Refuses a program with a context that starts threads, as each one needs its own.
func checkThreads(program: *Program)
{
    let thread = program.library.thread
    if thread.node != 0 and program.library.contextUnit != 0
    {
        program.report(thread.unit, .SemaErrNotSupported, thread.node, {"what", "a thread in a program that uses `Swag.getContext`"})
    }
}

// ------------------------------------------------------------------------------------------------
// Compile time

// Holds what an evaluation at compile time asked the compiler for.
struct CompilerMemory
{
    blocks:   Array!{[..] u8}     // Memory of its allocator
    size:     u64     // Their size
    stop:     CompilerMessage     // What stopped it
    warnings: Array!{CompilerMessage}
    hasPanic: bool
}

// Holds a message of the program at compile time and its place.
struct CompilerMessage
{
    text:   String
    file:   String
    line:   u32
    column: u32
    kind:   u8     // What `__messageKind` says in [[ContextText]]
}

impl CompilerMemory
{
    mtd release()
    {
        for block in .blocks
        {
            Memory.free(cast #unconst ([*] u8, block.buffer), block.count)
        }

        .warnings.clear()
        .blocks.clear()
        .size = 0
    }
}

// Returns where the module data holds a variable of [[ContextText]], or `U64.Max` when nothing uses it.
func contextPlace(program: *Program, name: string)->u64
{
    if program.library.contextUnit == 0
    {
        return Swag.U64.Max
    }

    let space  = program.find(RootSymbol, program.names.intern("Swag"))
    let symbol = ref program.symbols[program.find(space, program.names.intern(name))]
    return symbol.state == .Done ? symbol.value.bits : Swag.U64.Max
}

// Gives the interpreter the functions of [[ContextHostText]].
func bindContext(program: *Program, interpreter: *Interpreter, memory: *CompilerMemory)
{
    const MemoryLimit = 1024_u64 * 1024 * 1024

    if program.library.contextUnit == 0
    {
        return
    }

    let kindAt = contextPlace(program, "__messageKind")
    let markAt = contextPlace(program, "__isCompiler")
    if markAt != Swag.U64.Max
    {
        // Tells the program that the compiler runs it.
        deref cast(*u8, interpreter.dataAddress(markAt)) = 1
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

        case "Swag.__StopWithPanic": interpreter.bindHost(index, func|memory, kindAt|(call)
        {
            var message = CompilerMessage{
                text: readText(call, 1),
                file: readText(call, 3),
                line: cast(u32, call.arguments[5]),
                column: cast(u32, call.arguments[6])}
            if kindAt != Swag.U64.Max
            {
                message.kind = deref cast(*const u8, call.interpreter.dataAddress(kindAt))
            }

            if message.kind == 2
            {
                memory.warnings.add(#move message)
                return
            }

            memory.stop     = #move message
            memory.hasPanic = true
            call.stops      = true
        })

        default: break
        }
    }
}

// Copies the text that starts at one argument and has the size in the next one.
private func readText(call: *const InterpreterHostCall, first: u64)->String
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
    let problem: DiagnosticId = message.kind == 0 ? .SemaErrCompilerPanic : message.kind == 1 ? .SemaErrCompilerError : .SemaWarnCompilerWarning
    for i in program.units.count where program.units[i].source.path == message.file and not program.units[i].isOwn
    {
        let unit   = cast(u32, i)
        let tokens = ref program.units[i].syntax.tokens
        let start  = (cast #unconst (*SourceFile, program.units[i].source)).offsetOf(message.line, message.column)
        for ref token, j in tokens.items where token.start == start
        {
            program.reportToken(unit, problem, cast(u32, j), {"because", message.text})
            return
        }
    }

    body.report(problem, node, {"because", message.text})
}
