#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

#[Swag.CallingConvention(.C)]
private alias Scan = func(*const u8)->u64

// Writes `loop { if text[i] == '\\' { i += 1 }; i += 1; count += 1 }` until a quote. Without `isCursor`, the short side
// changes a number that no address needs.
private func buildScan(module: *IrModule, isCursor: bool)
{
    var b     = IrWriter.start(module, "scan", .I64, [.I64])
    let index = b.value(.I64)
    let count = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.copy(count, b.integer(.I64, 0))
    let loop = b.addBlock()
    let side = b.addBlock()
    let join = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let read = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
    b.branch(b.op(.Eq, .I8, read, b.integer(.I8, 92)), side, join)
    b.begin(side)
    let changed = isCursor ? index : count
    b.copy(changed, b.op(.Add, .I64, changed, b.integer(.I64, 1)))
    b.jump(join)
    b.begin(join)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.copy(count, b.op(.Add, .I64, count, b.integer(.I64, 1)))
    let next = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
    b.branch(b.op(.Eq, .I8, next, b.integer(.I8, 34)), done, loop)
    b.begin(done)
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, index, b.integer(.I64, 1000)), count))
}

// A selection would make each address wait for the load before it.
#test
{
    let text = "one \\\" two \\\\ three\" four"
    for isCursor in [true, false]
    {
        var module: IrModule
        buildScan(ref module, isCursor)
        requireValid(ref module)
        optimizeModule(ref module)
        Swag.require(countOf(ref module, 0, .Select) == (isCursor ? 0 : 1))

        var index, count = 0_u64
        while text[index] != 34 or index == 0
        {
            let isEscape = text[index] == 92
            index += isEscape and isCursor ? 2 : 1
            count += isEscape and not isCursor ? 2 : 1
        }

        let program = expect JitProgram.compile(ref module)
        var run: Scan
        #[Swag.Trusted("IrWriter emits scan with the Scan signature and C calling convention")]
        {
            run = cast(Scan, program.address(0))
        }
        Swag.require(run(cast(*const u8, text)) == index * 1000 + count)
    }
}
