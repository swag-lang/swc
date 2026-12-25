#global internal
#global namespace Semantic

using Core

// Gives each thread its copy of a `tls` variable, made of the initial value the first time.
//
// `slot` holds the key of the system for this variable plus one, or zero before the first thread asks. A
// program that has the runtime among its sources calls the function of the same name there. What an interpreter
// runs, at compile time or later, has one thread, which uses the initial value itself.
private const ThreadText = """

    #[Swag.Foreign("libc.so.6", callconv: Swag.CallConv.C)]
    {
    func pthread_key_create(key: *u32, release: u64)->s32;
    func pthread_key_delete(key: u32)->s32;
    func pthread_getspecific(key: u32)->maybe *void;
    func pthread_setspecific(key: u32, value: *const void)->s32;
    func aligned_alloc(alignment, size: u64)->maybe *void;
    func free(address: maybe *void);
    }

    func __tlsVarPtr(slot: *u64, size: u64, alignment: u32, initial: *const void)->maybe *void
    {
    if Swag.__isInterpreted != 0 { return cast(*void, cast(u64, initial)) }

    var key = Swag.atomicLoad(slot)
    if key == 0
    {
    var made: u32
    let released = ref free
    if pthread_key_create(ref made, cast(u64, released)) != 0 { return null }
    let known = Swag.atomicCompareExchange(slot, 0, cast(u64, made) + 1)
    if known != 0 { discard pthread_key_delete(made) }
    key = known != 0 ? known : cast(u64, made) + 1
    }

    let index = cast(u32, key - 1)
    let known = pthread_getspecific(index)
    if known != null { return known }

    // Both must be a multiple of what the system aligns to.
    let step    = Swag.max(cast(u64, alignment), 16)
    let created = aligned_alloc(step, (size + step) / step * step)
    if created == null { return null }
    Swag.memcpy(created, initial, size)
    if pthread_setspecific(index, created) != 0
    {
    free(created)
    return null
    }

    return created
    }

    """

// The same on Windows, where a block of the system is only aligned to 16. The key keeps the start of the block,
// which the system releases with the thread, and the variable is at the next aligned address.
private const WindowsThreadText = """

    #[Swag.Foreign("kernel32.dll", callconv: Swag.CallConv.C)]
    {
    func FlsAlloc(release: u64)->u32;
    func FlsFree(key: u32)->s32;
    func FlsGetValue(key: u32)->u64;
    func FlsSetValue(key: u32, value: u64)->s32;
    func LocalAlloc(flags: u32, size: u64)->u64;
    func LocalFree(address: u64)->u64;
    }

    func __tlsVarPtr(slot: *u64, size: u64, alignment: u32, initial: *const void)->maybe *void
    {
    if Swag.__isInterpreted != 0 { return cast(*void, cast(u64, initial)) }

    var key = Swag.atomicLoad(slot)
    if key == 0
    {
    let released = ref LocalFree
    let made     = FlsAlloc(cast(u64, released))
    if made == 0xFFFFFFFF { return null }
    let known = Swag.atomicCompareExchange(slot, 0, cast(u64, made) + 1)
    if known != 0 { discard FlsFree(made) }
    key = known != 0 ? known : cast(u64, made) + 1
    }

    let index = cast(u32, key - 1)
    let last  = cast(u64, alignment) - 1
    let known = FlsGetValue(index)
    if known != 0 { return cast(*void, (known + last) & ~last) }

    let block = LocalAlloc(0, size + last)
    if block == 0 { return null }
    let created = cast(*void, (block + last) & ~last)
    Swag.memcpy(created, initial, size)
    if FlsSetValue(index, block) == 0
    {
    discard LocalFree(block)
    return null
    }

    return created
    }

    """

// Prepares a `tls` variable, whose initial value is at `offset`, and returns what the variable keeps to find
// its key, or zero after an error.
func reserveThreadLocal(program: *Program, symbol: Symbol, type: TypeId)->u64
{
    if type != Native.Invalid and cast(bool, lifetimeOf(program, type) & .Drop)
    {
        program.reportToken(symbol.unit, .SemaErrTlsGlobalWithDrop, symbol.token, {"type", program.typeName(type)})
        return 0
    }

    return program.addData(8, 8, isVariable: true) + 1
}

// Reports the word `tls` or `groupshared` before the declaration `node`, which is not one of a global variable.
func rejectThreadLocal(body: *Body, node: NodeId)
{
    let isGroup         = body.tree().node(node).modifiers & NodeModifier.StoreGroup != 0
    let word: TokenKind = isGroup ? .KwdGroupShared : .KwdTls
    var token           = body.tree().node(node).token
    while token != 0 and body.program.tokenKind(body.unit, token) != word
    {
        token -= 1
    }

    body.program.reportToken(body.unit, .SemaErrTlsNotGlobal, token, {"word", isGroup ? "groupshared" : "tls"})
}

// Returns the copy that the running thread has of a `tls` variable.
func threadLocalPlace(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    let builder = ref body.builder
    let record  = deref body.typeOf(value.type)
    let index   = runtimeOr(program, ref program.library.threadScope, "thread", program.system == .Windows ? WindowsThreadText : ThreadText, "__tlsVarPtr")
    let result  = program.function(index).returnType
    noteInterpreted(program)
    let address = Operand.value(program.types.pointerTo(Native.U64), builder.compute(.GlobalAddress, .I64, imm: value.count - 1))
    let initial = Operand.value(program.types.pointerTo(Native.Void, .Const), builder.compute(.GlobalAddress, .I64, imm: value.bits))
    let size    = Operand.constant(Native.U64, record.size)
    let align   = Operand.constant(Native.U32, Math.max(record.align, 1))
    let found   = emitCall(body, .Call, targetOf(program, index), [address, size, align, initial], result, {}, node)
    return Operand.place(value.type, body.scalar(found), flags: value.flags)
}

// Tells the interpreter which word it sets.
func noteInterpreted(program: *Program)
{
    if program.hasRuntime or program.module.interpreted != 0
    {
        return
    }

    let symbol = program.find(runtimeScope(program), program.names.intern("__isInterpreted"))
    resolveSymbol(program, symbol)
    program.module.interpreted = program.symbols[symbol].value.bits + 1
}
