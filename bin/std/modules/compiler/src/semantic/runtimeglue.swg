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

    func __contextOf()->*Context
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

    func __errorOfRecord(record: *ErrorRecord)->any => unwrap record.value

    // Copies an error, whose texts are beside it on the stack. They go first where the runtime keeps those of
    // the messages: the record holds them as long as it needs.
    func __recordOfError(error: any)->*ErrorRecord
    {
        let words = cast([*] const u64, ref error)
        let texts = textsOf(words[1])
        let size  = cast([*] const u32, words[1])[8]
        if texts == 0 or size > 240 { return __copyErrRecord(error) }

        let context = Swag.getContext()
        if context.errorAllocator.capacity == 0
        {
            context.errorAllocator.setCapacity(cast(u64, __buildCfg.errorAllocatorCapacity), unwrap context.defaultAllocator)
        }

        let allocator = Swag.makeInterface(ref context.errorAllocator, ScratchAllocator, IAllocator)
        var fields: [30] u64
        Swag.memcpy(ref fields[0], cast(*const void, words[0]), size)
        for i in 30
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
