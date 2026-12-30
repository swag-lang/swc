#global private
#global #[Swag.Safety(.Overflow, false)]     // The numbers wrap

using Core

// Atomic operations, alone and between threads.

const UpdateOps: [6] IrOp   = [.AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare]
const Integers:  [4] IrType = [.I8, .I16, .I32, .I64]

func updated(op: IrOp, old, given, wanted: u64)->u64
{
    switch op
    {
    case .AtomicAdd:      return old + given
    case .AtomicAnd:      return old & given
    case .AtomicOr:       return old | given
    case .AtomicXor:      return old ^ given
    case .AtomicExchange: return given
    default:              return old == wanted ? given : old
    }
}

// Adds `func(address, value, wanted)`, which gives what was there, or nothing when `isUsed` is false.
func addUpdate(b: *IrBuilder, op: IrOp, type: IrType, isUsed: bool, constant: maybe *const u64)
{
    discard b.begin("update", .I64, [IrType.I64, IrType.I64, IrType.I64])
    let given  = constant != null ? b.constant(type, clip(type, deref constant)) : type == .I64 ? 1 : b.emit(.Truncate, type, type, 1)
    let wanted = type == .I64 ? 2_u32 : b.emit(.Truncate, type, type, 2)
    let old    = b.emit(op, type, type, 0, given, op == .AtomicCompare ? wanted : 0)
    b.ret(.I64, not isUsed ? b.constant(.I64, 7) : type == .I64 ? old : b.emit(.ExtendU, .I64, .I64, old))
}

// Changes an integer at an unaligned address, whatever its neighbors.
#test
{
    const Values: [6] u64 = [0, 1, 0x7F, 0x80FF_80FF_80FF_80FF, 0x1234_5678_9ABC_DEF0, Swag.U64.Max]

    var b: IrBuilder
    for op in UpdateOps
    {
        for type in Integers
        {
            addUpdate(ref b, op, type, true, null)
            addUpdate(ref b, op, type, false, null)
            for ref value in Values
            {
                addUpdate(ref b, op, type, true, value)
                addUpdate(ref b, op, type, false, value)
            }
        }
    }

    var interpreter: Interpreter
    Swag.require(interpreter.load(ref b.module).isValid())
    for v in VariantCount + 1
    {
        var memory: [32] u8
        let place = cast([*] u8, ref memory[11])
        interpreter.forbidMemory()
        interpreter.allowMemory(ref memory[0], memory.count)
        let isCompiled = v < VariantCount
        let compiled   = compileVariant(ref b.module, isCompiled ? v : 0)
        var index      = 0_u32
        for op in UpdateOps
        {
            for type in Integers
            {
                for form in 1 + Values.count
                {
                    for isUsed in [true, false]
                    {
                        for old in Values
                        {
                            for given in Values
                            {
                                for wanted in [old, given]
                                {
                                    Memory.set(ref memory[0], 0xA5, memory.count)
                                    Memory.copy(place, ref old, widthOf(type))
                                    let address = cast(u64, place)
                                    let result  = isCompiled
                                                  ? compiled.call(index, address, given, wanted, 0)
                                                  : interpreter.call(index, [address, given, wanted]).value
                                    Swag.require(result == (isUsed ? clip(type, old) : 7_u64))
                                    let number = clip(type, form == 0 ? given : Values[form - 1])
                                    let next   = updated(op, clip(type, old), number, clip(type, wanted))
                                    for i in cast(u32, memory.count)
                                    {
                                        let isInside = i >= 11 and i < 11 + widthOf(type)
                                        let byte     = isInside ? cast #wrap (u8, next >> cast(u32, (i - 11) * 8)) : 0xA5_u8
                                        Swag.require(memory[i] == byte)
                                    }
                                }
                            }
                        }

                        index += 1
                    }
                }
            }
        }
    }
}

// Holds what a thread of the next test does.
struct Worker
{
    program:     JitProgram
    interpreter: Interpreter
    isCompiled:  bool
    shared:      maybe *[8] u64
    turns:       u64
}

// Adds a function that updates integers with `turns` turns, some of them alone, one of them inside of a lock.
func addWork(b: *IrBuilder)
{
    discard b.begin("work", .I64, [IrType.I64, IrType.I64])
    let counter = b.value(.I64)
    b.copy(counter, b.constant(.I64, 0))
    let head = b.newBlock()
    let wait = b.newBlock()
    let body = b.newBlock()
    let next = b.newBlock()
    let done = b.newBlock()
    b.jump(head)
    b.enter(head)
    b.branch(b.compare(.LtU, .I64, counter, 1), wait, done)

    // Take the lock, which is the first integer.
    b.enter(wait)
    let old = b.emit(.AtomicCompare, .I32, .I32, 0, b.constant(.I32, 1), b.constant(.I32, 0))
    b.branch(b.compare(.Eq, .I32, old, b.constant(.I32, 0)), body, wait)
    b.enter(body)
    let plain = b.binary(.Add, .I64, 0, b.constant(.I64, 8))
    b.store(.I64, plain, b.binary(.Add, .I64, b.load(.I64, plain), b.constant(.I64, 1)))
    b.raw(.AtomicStore, .I32, NoValue, 0, b.constant(.I32, 0), 0)
    b.jump(next)

    b.enter(next)
    let one = b.constant(.I64, 1)
    discard b.emit(.AtomicAdd, .I64, .I64, b.binary(.Add, .I64, 0, b.constant(.I64, 16)), b.constant(.I64, 3))
    let bit = b.binary(.Shl, .I64, one, b.binary(.And, .I64, counter, b.constant(.I64, 63)))
    let was = b.emit(.AtomicXor, .I64, .I64, b.binary(.Add, .I64, 0, b.constant(.I64, 24)), bit)
    let up  = b.binary(.And, .I64, b.binary(.ShrU, .I64, was, b.binary(.And, .I64, counter, b.constant(.I64, 63))), one)

    // The bits found set are as many as those found clear, however the threads follow each other.
    discard b.emit(.AtomicAdd, .I64, .I64, b.binary(.Add, .I64, 0, b.constant(.I64, 32)), up)
    b.copy(counter, b.binary(.Add, .I64, counter, one))
    b.jump(head)
    b.enter(done)
    b.ret(.I64, counter)
}

func runWorker(thread: *const Threading.Thread)
{
    let worker  = cast(*Worker, unwrap thread.userParam)
    let address = cast(u64, worker.shared)
    if worker.isCompiled
    {
        #[Swag.CallingConvention(.C)]
        alias Work = func(u64, u64)->u64
        discard cast(Work, worker.program.address(0))(address, worker.turns)
    }
    else
    {
        discard worker.interpreter.call(0, [address, worker.turns])
    }
}

// Four threads, half of them with an interpreter, each with its own program.
#test
{
    const Turns = 20_000_u64

    var b: IrBuilder
    addWork(ref b)
    var shared:  [8] u64
    var workers: [4] Worker
    var threads: [4] Threading.Thread
    for ref worker, i in workers
    {
        worker.isCompiled = i < 2
        worker.shared     = ref shared
        worker.turns      = Turns
        worker.program    = expect JitProgram.compile(ref b.module)
        Swag.require(worker.interpreter.load(ref b.module).isValid())
        worker.interpreter.allowMemory(ref shared, #sizeof(shared))
        expect threads[i].init(ref runWorker, worker)
    }

    for ref thread in threads
    {
        expect thread.start()
    }

    for ref thread in threads
    {
        thread.wait()
    }

    Swag.require(shared[0] == 0 and shared[1] == Turns * 4 and shared[2] == Turns * 12)

    // Each bit was changed an even number of times.
    Swag.require(shared[3] == 0 and shared[4] == Turns * 2)
}
