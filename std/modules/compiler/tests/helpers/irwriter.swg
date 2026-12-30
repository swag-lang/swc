#global internal

// Writes one function of a module, one instruction per call.
struct IrWriter
{
    module: *IrModule
    index:  u32     // Function being written
    block:  u32     // Block being filled
}

impl IrWriter
{
    // Adds a function to `module` and begins its entry block.
    func start(module: *IrModule, name: string, returnType: IrType, params: [..] const IrType = [])->IrWriter
    {
        with var function: IrFunction
        {
            .name       = name
            .returnType = returnType
            .paramCount = cast(u32, params.count)
            .values.add(params)
        }

        module.functions.add(#move function)
        var result = IrWriter{module, cast(u32, module.functions.count - 1)}
        result.begin(result.addBlock())
        return result
    }

    mtd function()->*IrFunction  => ref .module.functions[.index]
    mtd addBlock()->u32          => .function().addBlock()
    mtd value(type: IrType)->u32 => .function().addValue(type)

    mtd slot(size: u32, align = 8_u32)->u32 => .function().addSlot(size, align)

    // Makes the next instructions fill `block`.
    mtd begin(block: u32)
    {
        .function().beginBlock(block)
        .block = block
    }

    mtd emit(inst: IrInst)
    {
        .function().emit(.block, inst)
    }

    // Adds `value`, an `I64`, to the hash that the variable `hash` holds.
    mtd mix(hash, value: u32)
    {
        let mixed = .op(.Mul, .I64, .op(.Xor, .I64, hash, value), .integer(.I64, 0x100000001B3))
        .copy(hash, .op(.Xor, .I64, mixed, .op(.ShrU, .I64, mixed, .integer(.I64, 29))))
    }

    // Returns the number that follows `state` in a sequence without a visible order.
    mtd nextNumber(state: u32)->u32
    {
        return .op(.Add, .I64, .op(.Mul, .I64, state, .integer(.I64, 0x5851F42D4C957F2D)), .integer(.I64, 0x14057B7EF767814F))
    }

    // Returns `sum` times 31 plus `value`, a hash that is quick to compute.
    mtd addTo(sum, value: u32)->u32 => .op(.Add, .I64, .op(.Mul, .I64, sum, .integer(.I64, 31)), value)

    // Adds an operation that writes a new value, and returns that value.
    mtd op(op: IrOp, type: IrType, a = 0_u32, b = 0_u32, imm = 0_u64)->u32
    {
        let result = .value(traitsOf(op) & .Compares ? .I8 : type)
        .emit({op: op, type: type, dst: result, a: a, b: b, imm: imm})
        return result
    }

    mtd integer(type: IrType, value: s64)->u32 => .op(.Const, type, imm: cast #bit (u64, value))
    mtd float(value: f64)->u32   => .op(.Const, .F64, imm: cast #bit (u64, value))
    mtd float32(value: f32)->u32 => .op(.Const, .F32, imm: cast #bit (u32, value))

    // Writes `source` in a value that exists.
    mtd copy(target, source: u32)
    {
        .emit({op: .Copy, type: .function().values[target], dst: target, a: source})
    }

    mtd store(type: IrType, address, value: u32, offset = 0_u64)
    {
        .emit({op: .Store, type: type, dst: NoValue, a: address, b: value, imm: offset})
    }

    // Adds a call and returns its result, or `NoValue` when `type` is `Void`.
    mtd call(op: IrOp, type: IrType, callee: u32, arguments: [..] const u32 = [])->u32
    {
        let first  = cast(u32, .function().arguments.count)
        let result = type == .Void ? NoValue : .value(type)
        .function().arguments.add(arguments)
        .emit({op: op, type: type, dst: result, a: callee, b: first, imm: arguments.count})
        return result
    }

    mtd jump(target: u32)
    {
        .emit({op: .Jump, dst: NoValue, a: target})
    }

    mtd branch(condition, yes, no: u32)
    {
        .emit({op: .Branch, dst: condition, a: yes, b: no})
    }

    // Starts a loop that counts its turns from zero, and fills its first block. The block `done` comes after the loop.
    mtd beginTurns()->struct {index, loop, done: u32}
    {
        let index = .value(.I64)
        .copy(index, .integer(.I64, 0))
        let loop = .addBlock()
        let done = .addBlock()
        .jump(loop)
        .begin(loop)
        return {index, loop, done}
    }

    // Ends a turn of the loop that starts at `loop`: adds one to `index`, goes back when it is below `count`, and
    // begins `done`.
    mtd nextTurn(index, count, loop, done: u32)
    {
        .copy(index, .op(.Add, .I64, index, .integer(.I64, 1)))
        .branch(.op(.LtU, .I64, index, count), loop, done)
        .begin(done)
    }

    // Does the same with a limit that is a constant, computed after the addition.
    mtd nextTurnBelow(index: u32, limit: s64, loop, done: u32)
    {
        .copy(index, .op(.Add, .I64, index, .integer(.I64, 1)))
        .branch(.op(.LtU, .I64, index, .integer(.I64, limit)), loop, done)
        .begin(done)
    }

    mtd ret(value: u32)
    {
        .emit({op: .Return, type: .function().returnType, dst: NoValue, a: value})
    }

    mtd retVoid()
    {
        .emit({op: .Return, dst: NoValue})
    }

    mtd trap(trap: IrTrap)
    {
        .emit({op: .Trap, dst: NoValue, imm: cast(u8, trap)})
    }
}

// Declares a function of the host.
func addHost(module: *IrModule, name: string, address: maybe *const void, returnType: IrType, params: [..] const IrType)
{
    var host: IrHostFunction
    host.name       = name
    host.address    = address
    host.returnType = returnType
    host.params.add(params)
    module.hosts.add(#move host)
}

// Adds `fib(n)`, the recursive Fibonacci function.
func addFib(module: *IrModule)->u32
{
    var b       = IrWriter.start(module, "fib", .I64, [.I64])
    let recurse = b.addBlock()
    let leaf    = b.addBlock()
    b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 2)), leaf, recurse)

    b.begin(recurse)
    let first  = b.call(.Call, .I64, b.index, [b.op(.Sub, .I64, 0, b.integer(.I64, 1))])
    let second = b.call(.Call, .I64, b.index, [b.op(.Sub, .I64, 0, b.integer(.I64, 2))])
    b.ret(b.op(.Add, .I64, first, second))

    b.begin(leaf)
    b.ret(0)
    return b.index
}

// Adds `sieve(n)`, which counts the primes below `n` in the `n` first bytes of the module data.
//
// It is written as a front end does: variables are values written several times, every loop tests its
// condition first and each index is converted and added to the base address.
func addSieve(module: *IrModule)->u32
{
    var b         = IrWriter.start(module, "sieve", .I32, [.I32])
    let clearTest = b.addBlock()
    let clearBody = b.addBlock()
    let outerInit = b.addBlock()
    let outerTest = b.addBlock()
    let outerBody = b.addBlock()
    let prime     = b.addBlock()
    let innerTest = b.addBlock()
    let innerBody = b.addBlock()
    let outerNext = b.addBlock()
    let done      = b.addBlock()

    let i     = b.value(.I32)
    let j     = b.value(.I32)
    let count = b.value(.I32)
    b.copy(i, b.integer(.I32, 0))
    b.jump(clearTest)

    b.begin(clearTest)
    b.branch(b.op(.LtS, .I32, i, 0), clearBody, outerInit)

    b.begin(clearBody)
    b.store(.I8, b.op(.Add, .I64, b.op(.GlobalAddress, .I64), b.op(.ExtendS, .I64, i)), b.integer(.I8, 0))
    b.copy(i, b.op(.Add, .I32, i, b.integer(.I32, 1)))
    b.jump(clearTest)

    b.begin(outerInit)
    b.copy(count, b.integer(.I32, 0))
    b.copy(i, b.integer(.I32, 2))
    b.jump(outerTest)

    b.begin(outerTest)
    b.branch(b.op(.LtS, .I32, i, 0), outerBody, done)

    b.begin(outerBody)
    let flag = b.op(.Load, .I8, b.op(.Add, .I64, b.op(.GlobalAddress, .I64), b.op(.ExtendS, .I64, i)))
    b.branch(b.op(.Eq, .I8, flag, b.integer(.I8, 0)), prime, outerNext)

    b.begin(prime)
    b.copy(count, b.op(.Add, .I32, count, b.integer(.I32, 1)))
    b.copy(j, b.op(.Add, .I32, i, i))
    b.jump(innerTest)

    b.begin(innerTest)
    b.branch(b.op(.LtS, .I32, j, 0), innerBody, outerNext)

    b.begin(innerBody)
    b.store(.I8, b.op(.Add, .I64, b.op(.GlobalAddress, .I64), b.op(.ExtendS, .I64, j)), b.integer(.I8, 1))
    b.copy(j, b.op(.Add, .I32, j, i))
    b.jump(innerTest)

    b.begin(outerNext)
    b.copy(i, b.op(.Add, .I32, i, b.integer(.I32, 1)))
    b.jump(outerTest)

    b.begin(done)
    b.ret(count)
    return b.index
}
