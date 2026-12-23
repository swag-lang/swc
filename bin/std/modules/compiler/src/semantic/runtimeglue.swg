#global internal
#global namespace Semantic

using Core

// What `swc` writes itself where a program asks for the context of its thread or for what the compiler knows,
// over the functions of the runtime.
//
// The compiler writes the function that ends the global variables, so that the runtime has none to end.
const LinkText = """
namespace Swag
{
    var __contextSlot:   u64     // Key of the system that holds the context of each thread plus one
    var __contextOffset: u64

    #[Swag.NoInline]
    func __openContextSlot()->u64
    {
        let made  = __tlsAlloc()
        let known = Swag.atomicCompareExchange(ref __contextSlot, 0, made + 1)
        if known == 0 { return made + 1 }
        __hostTlsFree(made)
        return known
    }

    // The compiler writes the code: it reads the memory of the thread.
    #[Swag.Inline]
    func __threadWord(offset: u64)->u64 => offset

    // Where the system tells the place of the slot, reading it needs no call.
    func __contextOf()->*Context
    {
        let offset = __contextOffset
        if offset > 1
        {
            let known = __threadWord(offset)
            if known != 0 { return cast(*Context, known) }
        }

        return __findContext()
    }

    #[Swag.NoInline]
    func __findContext()->*Context
    {
        let known = Swag.atomicLoad(ref __contextSlot)
        let slot  = known != 0 ? known : __openContextSlot()
        return cast(*Context, unwrap __tlsGetPtr(slot - 1, ref __contextOffset))
    }

    func __closeContextSlot()
    {
        let known = Swag.atomicExchange(ref __contextSlot, 0)
        if known != 0 { __hostTlsFree(known - 1) }
        __contextOffset = 0
    }

    func __useContext(context: *const Context)
    {
        let known = Swag.atomicLoad(ref __contextSlot)
        let slot  = known != 0 ? known : __openContextSlot()
        let used  = cast #unconst (*Context, context)
        used.runtimeTlsIdPlusOne = slot
        discard __tlsSetValue(slot - 1, used)
    }

    // Gives a failed assertion to the innermost `catchPanic`, when there is one.
    #[Swag.NoInline]
    func __failAssertion(message: maybe string, loc: SourceCodeLocation)
    {
        if Swag.getContext().panicCatch { Swag.panic(message, loc) }
    }

    // Where the messages made from now on go, for `__closeMessages`.
    func __messagePlace()->u64
    {
        let arena = ref Swag.getContext().errorAllocator
        return arena.block == null ? Swag.U64.Max : arena.used
    }
    func __messageBlock()->u64 => cast(u64, Swag.getContext().errorAllocator.firstLeak)

    // Frees the messages made since then: they are copied with the error, unless one was too long.
    #[Swag.NoInline]
    func __closeMessages(target: *Error, place, block: u64)
    {
        if textsOf(target.kind) != target.texts { return; }
        let arena = ref Swag.getContext().errorAllocator
        if arena.capacity == 0 { return; }
        let allocator = Swag.makeInterface(arena, ScratchAllocator, IAllocator)
        while cast(u64, arena.firstLeak) != block and arena.firstLeak != null
        {
            let leak = cast([*] ScratchAllocator.LeakHeader, arena.firstLeak)
            var request: AllocatorRequest
            request.address = cast(*void, leak + 1)
            request.size    = leak.userSize
            allocator.free(ref request)
        }
        if place == Swag.U64.Max and arena.block != null and arena.releaseHook == null
        {
            // It had no memory before.
            let capacity = arena.capacity
            let source   = arena.allocator
            arena.release()
            arena.setCapacity(capacity, unwrap source)
            return
        }

        if arena.used <= place { return; }

        // What goes from there to the end is freed as one block.
        var request: AllocatorRequest
        request.address = cast(*void, cast(u64, arena.block) + place)
        request.size    = arena.used - place
        allocator.free(ref request)
    }

    func __errorOfRecord(record: *ErrorRecord)->any => unwrap record.value

    // Copies an error, whose texts are beside it on the stack. They go first where the runtime keeps those of
    // the messages: the record holds them as long as it needs.
    func __recordOfError(error: any)->*ErrorRecord
    {
        let words = cast([*] const u64, ref error)
        let texts = textsOf(words[1])
        let size  = cast([*] const u32, words[1])[8]
        if texts == 0 or size > 496 { return __copyErrRecord(error) }

        let context = Swag.getContext()
        if context.errorAllocator.capacity == 0
        {
            context.errorAllocator.setCapacity(cast(u64, __buildCfg.errorAllocatorCapacity), unwrap context.defaultAllocator)
        }

        let allocator = Swag.makeInterface(ref context.errorAllocator, ScratchAllocator, IAllocator)
        var fields: [62] u64
        Swag.memcpy(ref fields[0], cast(*const void, words[0]), size)
        for i in 62
        {
            let count = (texts >> cast(u32, i)) & 1 != 0 ? fields[i + 1] : 0
            if count == 0 { continue }
            var request: AllocatorRequest
            request.size = count
            allocator.alloc(ref request)
            Swag.memcpy(request.address, cast(*const void, fields[i]), count)
            fields[i] = cast(u64, request.address)
        }

        var copied = error
        cast([*] u64, ref copied)[0] = cast(u64, ref fields[0])
        return __copyErrRecord(copied)
    }

    func __modulesOf()->maybe [..] const Module => null
    func __globalsOf()->maybe [..] const GlobalToDrop => null
}
"""

// What only the runtime needs when it is alone.
private const SelfText = """
namespace Swag
{
    var __process: ProcessInfo
    func __processOf()->*ProcessInfo => ref __process

    var __compilerConfig: Build.Config
    struct __Compiler { unused: u8 }
    impl ICompiler for __Compiler
    {
        mtd impl getBuildCfg()->maybe *Build.Config => ref __compilerConfig
    }
    var __compiler: __Compiler
    func __compilerOf()->ICompiler => Swag.makeInterface(ref __compiler, __Compiler, ICompiler)
}
"""

// Returns the source that the compiler adds to the runtime.
func glueText()->String
{
    // The errors in flight have their own type: `Swag.Error` is the one of the runtime.
    var result = String.from(FailureText)
    result.replace("*Error", "*__Failure")
    result.replace(" Error\n", " __Failure\n")
    result.append(InfoText)
    result.append(LinkText)
    result.append(SelfText)
    return result
}

// Writes the code of `Swag.__threadWord`, which no source can spell.
func writeThreadWord(function: *IrFunction)
{
    var code = IrFunction{name: #copy function.name, returnType: .I64, paramCount: 1, isInlined: true}
    discard code.addValue(.I64)
    let word  = code.addValue(.I64)
    let block = code.addBlock()
    code.beginBlock(block)
    code.emit(block, {op: .LoadThread, type: .I64, dst: word, a: 0, b: NoValue})
    code.emit(block, {op: .Return, type: .I64, dst: NoValue, a: word, b: NoValue})
    deref function = #move code
}

// Returns the first function of the runtime that does what an intrinsic asks for, or zero when the compiler
// writes the operation itself.
func runtimeFunction(program: *Program, kind: IntrinsicKind, name: string)->SymbolId
{
    switch kind
    {
    case .SafetyPanic: break
    case .CompilerError, .CompilerWarning, .StringCmp, .Args, .Jit, .RtFlags, .Panic where program.hasRuntime: break
    default: return 0
    }

    discard loadContext(program)
    let id = program.find(runtimeScope(program), program.names.intern(name))
    return id != 0 and program.symbols[id].kind == .Function ? id : 0_u32
}
