#global internal
#global namespace Semantic

using Core

// Names the function of [[LinkText]] that only a program with an interface, or one that uses such a library, has.
const LinkName = "__linkVariables"

// Names those that only a program with [[Compiler.Semantic.Program.meetsOthers]] has.
const OtherNames = ["__viewElsewhere", "__textsElsewhere"]

// Finds the context of a thread that has none yet, in every file but a library that a program can load itself.
const OwnContextText = """
namespace Swag
{
    #[Swag.NoInline]
    func __findContext()->*Context
    {
        let known = Swag.atomicLoad(ref __contextSlot)
        let slot  = known != 0 ? known : __openContextSlot()
        return cast(*Context, unwrap __tlsGetPtr(slot - 1, ref __contextOffset))
    }
}
"""

// The same for a library that a program can load itself: it takes the contexts of the program that loads it, when this
// program lent them. The allocator comes with the context, so nothing that the program keeps goes away with the library.
//
// Another program, such as one written in C, lends nothing: the library then has a runtime of its own.
const LentContextText = """
namespace Swag
{
    var __lender: maybe func()->*Context

    #[Swag.NoInline]
    func __findContext()->*Context
    {
        if let find = __lender { return find() }
        let known = Swag.atomicLoad(ref __contextSlot)
        let slot  = known != 0 ? known : __openContextSlot()
        return cast(*Context, unwrap __tlsGetPtr(slot - 1, ref __contextOffset))
    }

    func __startLoaded()
    {
        let place = __hostProcessStorage(__LentContextKey, 8)
        let known = place == null ? 0_u64 : Swag.atomicLoad(cast(*u64, place))
        if place { __closeStorage(place, 8) }
        if known == 0
        {
            __startProgram()
            return
        }

        let loan = cast(*const __Loan, known)
        if loan.layout != __ContextLayout
        {
            // Going on with another allocator would corrupt the first block that crosses.
            __printString("error: a library and the program that loads it have different layouts of `Swag.Context`; build both with the same version of the compiler\\n")
            __exitError()
        }

        __lender = loan.find
        __hook   = ref __callHook
        let context = __findContext()
        __contextOffset = __hostTlsThreadOffset(context.runtimeTlsIdPlusOne - 1)
        Swag.atomicStore(ref __contextSlot, context.runtimeTlsIdPlusOne)
        __checkCpuBaseline(context.runtimeFlags)
        discard __hostSetupProcessArguments()
    }

    // The code goes away: its threads end first, and no thread may call it when it ends itself.
    func __stopLoaded()
    {
        if __lender == null
        {
            if __isLent != 0
            {
                // The next library must not find this one.
                if let place = __hostProcessStorage(__LentContextKey, 8)
                {
                    discard Swag.atomicCompareExchange(cast(*u64, place), cast(u64, ref __loan), 0)
                    __closeStorage(place, 8)
                }
            }

            __stopProgram()
            return
        }

        __shutdownScheduler()
        releaseAllocatorThreadCache()
        if defaultAllocator().installed() { defaultAllocator().release() }
        __closeAllocatorKeys()
    }
}
"""

// What the compiler writes itself where a program asks for the context of its thread or for what the compiler knows,
// over the functions of the runtime.
//
// The compiler writes the function that ends the global variables, so that the runtime has none to end.
const LinkText = """
namespace Swag
{
    var __contextSlot:   u64     // Key of the system that holds the context of each thread plus one
    var __contextOffset: u64
    const __LentContextKey = 8_u32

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

    // Where the system tells the place of the slot, reading it needs no call. What asks for a context mostly calls its
    // allocator, so one shared function costs little, and the code would take 40 bytes in each place.
    #[Swag.NoInline]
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

    // What a program lends. Every version of the compiler finds the layout of `Context` first.
    struct __Loan
    {
        layout: u64
        find:   maybe func()->*Context
    }

    var __loan: __Loan

    // Lends the context to the libraries that this program loads itself: they find this record in the memory that all
    // the copies of the runtime share. The program calls it before it loads one, so one that never does pays nothing.
    var __isLent: u32

    #[Swag.NoInline]
    func __lendContext()
    {
        if __isInterpreted != 0 or __isCompiler != 0 or Swag.atomicExchange(ref __isLent, 1) != 0 { return; }
        if let place = __hostProcessStorage(__LentContextKey, 8)
        {
            __loan = {__ContextLayout, ref __findContext}
            discard Swag.atomicCompareExchange(cast(*u64, place), 0, cast(u64, ref __loan))
            __closeStorage(place, 8)
        }
    }

    // What a program shares with the others of its process, which `runtime/links.swg` writes.
    struct __ProgramLinks
    {
        next:          maybe *__ProgramLinks
        variables:     [*] const __SharedVariable     // In the order of the keys
        variableCount: u64
        slots:         [*] const __SharedSlot
        slotCount:     u64
    }

    struct __SharedVariable { key, address: u64 }
    struct __SharedSlot { key: u64; place: *u64; offset: u64 }

    // Writes the addresses of the variables that the programs before this one own, then adds it to the chain.
    #[Swag.NoInline]
    func __linkVariables(links, chain: *__ProgramLinks)
    {
        for i in links.slotCount
        {
            let slot  = links.slots[i]
            var owner: maybe *__ProgramLinks = chain
            while owner != null
            {
                var first = 0_u64
                var last  = owner.variableCount
                while first < last
                {
                    let middle = (first + last) / 2
                    if owner.variables[middle].key < slot.key { first = middle + 1 } else { last = middle }
                }

                if first < owner.variableCount and owner.variables[first].key == slot.key
                {
                    deref slot.place = owner.variables[first].address + #wrap slot.offset
                    break
                }

                owner = owner.next
            }
        }

        if links == chain { return; }
        var tail = chain
        while tail.next != null { tail = tail.next }
        tail.next = links
    }

    // Finds a value in a dynamic one whose type this program does not describe itself.
    #[Swag.NoInline]
    func __viewElsewhere(kind: maybe typeinfo, address: maybe *void, target: typeinfo, view: maybe *Interface, readOnly: bool)->maybe *void
    {
        return __dynamicCastImpl(target, kind, address, view, false, null, true, readOnly)
    }

    // Tells which words of an error of another program are the address of a string, one bit each.
    #[Swag.NoInline]
    func __textsElsewhere(kind: maybe typeinfo)->u64 => kind == null ? 0_u64 : __textsInside(kind, 0)

    func __textsInside(kind: typeinfo, offset: u64)->u64
    {
        let type   = __concreteAlias(kind)
        var result = 0_u64
        if offset >= 496 { return 0; }
        switch type.kind
        {
        case .Native:
            let native = cast(*const TypeInfoNative, cast(*const void, type))
            if native.nativeKind == .String { result = 1_u64 << cast(u32, offset / 8) }

        case .Array:
            let array = cast(*const TypeInfoArray, cast(*const void, type))
            let count = array.count < 62 ? array.count : 62_u64
            for i in count
            {
                result |= __textsInside(array.pointedType, offset + i * array.pointedType.sizeof)
            }

        case .Struct:
            let record = cast(*const TypeInfoStruct, cast(*const void, type))
            for ref field in record.fields
            {
                if let inside = field.pointedType() { result |= __textsInside(inside, offset + field.offset) }
            }

        default:
            break
        }

        return result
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
    result.replace("(Error)", "(__Failure)")
    result.append(InfoText)
    result.append(LinkText)
    result.append(BorrowText)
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
    case .CompilerError, .CompilerWarning, .StringCmp, .Args, .Jit, .RtFlags, .Panic, .SafetyPanic where program.hasRuntime: break
    default: return 0
    }

    discard loadContext(program)
    let id = program.find(runtimeScope(program), program.names.intern(name))
    return id != 0 and program.symbols[id].kind == .Function ? id : 0_u32
}
