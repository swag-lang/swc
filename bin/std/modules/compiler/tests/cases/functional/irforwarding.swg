#global private

using Core

enum CopyShape: u8
{
    Read              // Only reads the copy
    Loop              // Copies and reads again at each turn
    WriteBefore       // Writes to the source before the copy
    WriteAfter        // Writes to the source once the copy is read for the last time
    Private           // Writes to another stack variable, which nothing else can reach
    Shared            // Writes to one that a function received, which the source cannot be
    Opening           // Calls a function that only writes what the program did not know
    WriteBetween      // Writes to memory between the copy and a read
    WriteInLoop       // The same, for the read of the next turn
    CallBetween       // Calls a function between the copy and a read
    Change            // Writes to the copy too
    Partial           // The copy does not fill the variable
    Expose            // Gives the address of the copy to a function
    Late              // A path reads the variable without a copy
    Moved             // The address of the source changes after the copy
}

const ByteZeros      = [0_u8, 0, 0, 0, 0, 0, 0, 0]
const FirstKeptShape = CopyShape.WriteBetween

// Writes a function that copies the 80 bytes at its first parameter, then reads the copy at the index
// in its second one.
func addCopyShape(module: *IrModule, shape: CopyShape)
{
    var b      = IrWriter.start(module, "copy", .I64, [.I64, .I64])
    let slot   = b.slot(80)
    let other  = b.slot(80)
    let copy   = b.op(.SlotAddress, .I64, slot)
    let offset = b.op(.Mul, .I64, 1, b.integer(.I64, 8))
    let place  = b.op(.Add, .I64, copy, offset)
    let around = b.op(.Add, .I64, 0, offset)
    let ten    = b.integer(.I64, 10)
    let result = b.value(.I64)
    b.copy(result, ten)
    let mark = IrInst{op: .MemCopy, dst: NoValue, a: copy, b: 0, imm: shape == .Partial ? 72 : 80}
    switch shape
    {
    case .Loop, .WriteInLoop:
        let turn = b.value(.I64)
        let loop = b.addBlock()
        let end  = b.addBlock()
        b.copy(turn, b.integer(.I64, 0))
        if shape == .WriteInLoop
        {
            b.emit(mark)
        }

        b.jump(loop)
        b.begin(loop)
        if shape == .Loop
        {
            b.emit(mark)
        }

        b.copy(result, b.op(.Add, .I64, b.op(.Mul, .I64, result, ten), b.op(.Load, .I64, place)))
        b.store(.I64, around, result)
        b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
        b.branch(b.op(.LtS, .I64, turn, b.integer(.I64, 3)), loop, end)
        b.begin(end)

    case .Late:
        let yes = b.addBlock()
        let end = b.addBlock()
        b.emit({op: .MemZero, dst: NoValue, a: b.op(.SlotAddress, .I64, other), imm: 80})
        b.branch(b.op(.LtS, .I64, 1, b.integer(.I64, 3)), yes, end)
        b.begin(yes)
        b.emit(mark)
        b.jump(end)
        b.begin(end)

        // What was never written can be anything: only the other path uses it.
        let read = b.op(.Load, .I64, place)
        b.copy(result, b.op(.Select, .I64, read, ten, imm: b.op(.LtS, .I64, 1, b.integer(.I64, 3))))

    case .Moved:
        let source = b.value(.I64)
        b.copy(source, 0)
        b.emit({op: .MemCopy, dst: NoValue, a: copy, b: source, imm: 80})
        b.copy(source, copy)
        b.copy(result, b.op(.Add, .I64, b.op(.Load, .I64, place), b.op(.Load, .I64, b.op(.Add, .I64, source, offset))))

    default:
        if shape == .WriteBefore
        {
            b.store(.I64, around, ten)
        }

        if shape != .Shared
        {
            b.emit(mark)
        }

        switch shape
        {
        case .WriteBetween:
            b.store(.I64, around, ten)

        case .CallBetween:
            discard b.call(.Call, .Void, 0, [around])

        case .Shared:
            discard b.call(.Call, .Void, 0, [b.op(.SlotAddress, .I64, other)])
            b.emit(mark)
            b.store(.I64, b.op(.Add, .I64, b.op(.SlotAddress, .I64, other), offset), ten)

        case .Opening:
            discard b.call(.Call, .Void, 2, [])

        case .Expose:
            discard b.call(.Call, .Void, 0, [place])

        case .Change:
            b.store(.I64, place, ten)

        case .Private:
            let local = b.op(.Add, .I64, b.op(.SlotAddress, .I64, other), offset)
            b.store(.I64, local, ten)
            b.copy(result, b.op(.Load, .I64, local))

        default:
            break
        }

        b.copy(result, b.op(.Add, .I64, b.op(.Load, .I64, place), result))
        if shape == .WriteAfter
        {
            b.store(.I64, around, result)
        }
    }

    b.ret(result)
}

#test
{
    // A copy that is only read goes away, unless something can change its source before.
    for shape in CopyShape
    {
        var module: IrModule
        var touch = IrWriter.start(ref module, "touch", .Void, [.I64])
        touch.store(.I64, 0, touch.integer(.I64, 77))
        touch.emit({op: .Return, type: .Void, dst: NoValue, a: NoValue})
        module.functions[0].isKept = true
        addCopyShape(ref module, shape)
        var open = IrWriter.start(ref module, "open", .Void, [])
        open.store(.I64, open.op(.GlobalAddress, .I64), open.integer(.I64, 5))
        open.retVoid()
        module.data.add(ByteZeros)
        module.functions[2].isKept    = true
        module.functions[2].isOpening = true
        let original = module
        optimizeModule(ref module)
        let check = verifyModule(ref module)
        Swag.require(check.isValid())
        Swag.require((countOf(ref module, 1, .MemCopy) == 0) == (shape < FirstKeptShape))
        for index in 5_u64
        {
            var before: [10] u64
            var after:  [10] u64
            for i in 10
            {
                before[i] = i * 3 + 1
                after[i]  = i * 3 + 1
            }

            func runOn(module: *const IrModule, place: *[10] u64, index: u64)->u64
            {
                var interpreter: Interpreter
                requireLoaded(ref interpreter, module)
                interpreter.allowMemory(cast([*] const void, place), #sizeof([10] u64))
                let result = interpreter.call(1, [cast(u64, place), index])
                Swag.require(result.isFinished())
                return result.value
            }

            Swag.require(runOn(ref original, ref before, index) == runOn(ref module, ref after, index))
            for i in 10
            {
                Swag.require(before[i] == after[i])
            }
        }
    }
}

#test
{
    // The copy of a copy is read in the first source, and a function that copies its parameter becomes
    // small enough for its callers.
    var module: IrModule
    var b      = IrWriter.start(ref module, "read", .I64, [.I64, .I64])
    let first  = b.op(.SlotAddress, .I64, b.slot(4096))
    let second = b.op(.SlotAddress, .I64, b.slot(4096))
    b.emit({op: .MemCopy, dst: NoValue, a: first, b: 0, imm: 4096})
    b.emit({op: .MemCopy, dst: NoValue, a: second, b: first, imm: 4096})
    b.ret(b.op(.Load, .I64, b.op(.Add, .I64, second, 1), imm: 8))
    var caller = IrWriter.start(ref module, "caller", .I64, [.I64])
    caller.ret(caller.call(.Call, .I64, 0, [0, caller.integer(.I64, 16)]))
    optimizeModule(ref module)
    const Expected = """func caller(v0: I64)->I64
                        {
                            b0:
                                v1 = Load.I64 [v0 + 24]
                                Return.I64 v1
                        }
                        """
    requireFunction(ref module, 1, Expected)
}
