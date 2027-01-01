#global internal
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Main = func(u64, u64)->u64

private enum Reader
{
    Plain       // Reads what the closure captured
    Writer      // Changes the address of the function
    Keeper      // Gives the address of the closure to the other ones
    Counter     // Changes what the closure captured
}

private enum Setting
{
    Once
    Twice       // Two functions are stored, one after the other
    Partly      // Four bytes of the address are written again
    Shown       // A function that is not known receives the slot
    Shifted     // The slot is reached at an address that is computed
}

private const CapturedBytes = 24_u32

// Writes a function that calls a closure in a loop: `reader(n, 0, slot + 8)`, with the address of the
// function at the start of the slot.
private func buildClosure(reader: Reader, setting: Setting)->IrModule
{
    var module: IrModule
    var r    = IrWriter.start(ref module, "reader", .I64, [.I64, .I64, .I64])
    let kept = r.op(.GlobalAddress, .I64)
    switch reader
    {
    case .Plain:   break
    case .Writer:  r.store(.I64, r.op(.Sub, .I64, 2, r.integer(.I64, 8)), r.op(.FuncAddress, .I64, 1))
    case .Keeper:  r.store(.I64, kept, 2)
    case .Counter: r.store(.I64, 2, r.op(.Add, .I64, r.op(.Load, .I64, 2), r.integer(.I64, 1)))
    }

    r.ret(r.op(.Add, .I64, 0, r.op(.Load, .I64, 2)))
    var other = IrWriter.start(ref module, "other", .I64, [.I64, .I64, .I64])
    other.ret(other.op(.Mul, .I64, 0, other.integer(.I64, 3)))
    var show = IrWriter.start(ref module, "show", .Void, [.I64])
    show.store(.I64, 0, show.op(.FuncAddress, .I64, 1))
    show.retVoid()
    show.function().isKept = true

    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let slot  = b.op(.SlotAddress, .I64, b.slot(8 + CapturedBytes))
    let shift = b.op(.And, .I64, 1, b.integer(.I64, 0))
    let place = setting == .Shifted ? b.op(.Add, .I64, slot, shift) : slot
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, b.integer(.I64, 1))
    b.copy(index, b.integer(.I64, 0))
    b.store(.I64, slot, b.op(.FuncAddress, .I64, 0))
    b.store(.I64, b.op(.Add, .I64, slot, b.integer(.I64, 8)), 1)
    switch setting
    {
    case .Twice:   b.store(.I64, slot, b.op(.FuncAddress, .I64, 1))
    case .Partly:  b.store(.I32, slot, b.op(.Load, .I32, slot))
    case .Shown:   discard b.call(.Call, .Void, 2, [slot])
    case .Shifted: b.store(.I64, place, b.op(.FuncAddress, .I64, 1))
    default:       break
    }

    let loop = b.addBlock()
    let end  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let target = b.op(.Load, .I64, slot)
    b.copy(sum, b.call(.CallIndirect, .I64, target, [sum, b.integer(.I64, 0), b.op(.Add, .I64, slot, b.integer(.I64, 8))]))
    b.nextTurnBelow(index, 6, loop, end)
    b.ret(sum)
    module.data.resize(16)
    return module
}

// The closure is copied in the loop when nothing can change the function that it calls.
#test
{
    for reader in Reader
    {
        for setting in [Setting.Once, .Twice, .Partly, .Shown, .Shifted]
        {
            var module = buildClosure(reader, setting)
            var resolver: IndirectResolver
            var links:    CallOrder
            var names:    ModuleNames
            names.read(ref module)
            links.build(ref module, ref names, hasAddresses: true)
            var reads: Array!{u32}
            let isFound = resolver.run(ref module, ref module.functions[3], 3, ref links, ref reads)
            let isKnown = setting == .Once and reader == .Plain
            Swag.require(isFound == isKnown, Format.toString("% %", reader, setting).toString())
            var optimized = buildClosure(reader, setting)
            let plain  = expect JitProgram.compile(ref optimized)
            var plainMain: Main
            #[Swag.Trusted("IrWriter emits main with the Main signature and C calling convention")]
            {
                plainMain = cast(Main, plain.address(3))
            }
            let wanted = plainMain(5, 7)
            optimizeModule(ref optimized)
            let program = expect JitProgram.compile(ref optimized)
            var optimizedMain: Main
            #[Swag.Trusted("IrWriter emits main with the Main signature and C calling convention")]
            {
                optimizedMain = cast(Main, program.address(3))
            }
            Swag.require(optimizedMain(5, 7) == wanted, Format.toString("% %", reader, setting).toString())
            if isKnown
            {
                Swag.require(countOf(ref optimized, 3, .CallIndirect) + countOf(ref optimized, 3, .Call) == 0)
            }
        }
    }
}
