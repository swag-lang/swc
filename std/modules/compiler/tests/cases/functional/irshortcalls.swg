#global private

using Core

// Writes a function that adds what it receives to a list of the module and counts it, and one that calls it `count` times.
//
// `extra` operations make the first function longer. The parameter of the second one is the number of turns of a loop, if any.
func addCalls(module: *IrModule, count, extra: u32, isLoop: bool)
{
    module.data.resize(16 + 8 + 4096)
    module.variables.add(IrVariable{16, 8, 8, false})
    module.variables.add(IrVariable{24, 4096, 8, false})
    var b     = IrWriter.start(module, "add", .Void, [.I64])
    let size  = b.op(.GlobalAddress, .I64, NoValue, NoValue, 16)
    let at    = b.op(.Load, .I64, size)
    let place = b.op(.Add, .I64, b.op(.GlobalAddress, .I64, NoValue, NoValue, 24), at)
    b.store(.I8, place, b.op(.Truncate, .I8, 0))
    var next = b.op(.Add, .I64, at, b.integer(.I64, 1))
    for _ in extra
    {
        next = b.op(.Mul, .I64, b.op(.Xor, .I64, next, 0), b.integer(.I64, 5))
    }

    b.store(.I64, size, next)
    b.retVoid()

    b = IrWriter.start(module, "calls", .I64, [.I64])
    let turn = b.value(.I64)
    let loop = b.addBlock()
    b.copy(turn, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    for _ in count
    {
        discard b.call(.Call, .Void, 0, [turn])
    }

    if isLoop
    {
        let end = b.addBlock()
        b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, turn, 0), loop, end)
        b.begin(end)
    }

    b.ret(b.op(.Load, .I64, b.op(.GlobalAddress, .I64, NoValue, NoValue, 16)))
}

// Returns how many calls the second function still makes.
func callsAfter(count, extra: u32, isLoop: bool)->u32
{
    var module: IrModule
    addCalls(ref module, count, extra, isLoop)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    let source = module
    optimizeModule(ref module)
    var calls = 0_u32
    for ref inst in module.functions[1].code
    {
        calls += inst.op == .Call ? 1 : 0
    }

    #[Swag.CallingConvention(.C)]
    alias Calls = func(u64)->u64

    let expected = expect JitProgram.compile(ref source)
    let found    = expect JitProgram.compile(ref module)
    Swag.require(cast(Calls, expected.address(1))(5) == cast(Calls, found.address(1))(5))
    return calls
}

// A loop makes no call to a function that costs as much as the call, however many there are. A longer function is copied while
// the caller can gain instructions, and so is a short one where it runs once.
#test
{
    Swag.require(callsAfter(80, 0, true) == 0)
    Swag.require(callsAfter(80, 1, true) > 0)
    Swag.require(callsAfter(80, 0, false) > 0)
}
