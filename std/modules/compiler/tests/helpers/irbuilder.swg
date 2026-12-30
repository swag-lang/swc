#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

// Builds IR by hand, one function at a time.
struct IrBuilder
{
    module: IrModule
    index:  u32     // Function being built
    block:  u32     // Block being filled
}

impl IrBuilder
{
    mtd current()->*IrFunction => ref .module.functions[.index]

    // Starts a function and its first block. The parameters are the first values.
    mtd begin(name: string, returnType: IrType, params: [..] const IrType)->u32
    {
        .index = .declare(name, returnType, params)
        .beginBody(.index)
        return .index
    }

    // Reserves a function to be filled later with `beginBody`.
    mtd declare(name: string, returnType: IrType, params: [..] const IrType)->u32
    {
        with var function: IrFunction
        {
            .name       = name
            .returnType = returnType
            .paramCount = cast(u32, params.count)
            for type in params
            {
                discard .addValue(type)
            }
        }

        .module.functions.add(#move function)
        return cast(u32, .module.functions.count - 1)
    }

    mtd beginBody(function: u32)
    {
        .index = function
        .block = .current().addBlock()
        .current().beginBlock(.block)
    }

    mtd newBlock()->u32 => .current().addBlock()

    mtd enter(block: u32)
    {
        .block = block
        .current().beginBlock(block)
    }

    // Starts a loop that counts its turns from zero, and fills its first block. The block `done` comes after the loop.
    mtd beginTurns()->struct {index, loop, done: u32}
    {
        let index = .value(.I64)
        .copy(index, .constant(.I64, 0))
        let loop = .newBlock()
        let done = .newBlock()
        .jump(loop)
        .enter(loop)
        return {index, loop, done}
    }

    // Ends a turn of the loop that starts at `loop`: adds one to `index`, goes back when it is below `count`, and
    // begins `done`.
    mtd nextTurn(index, count, loop, done: u32)
    {
        .copy(index, .binary(.Add, .I64, index, .constant(.I64, 1)))
        .branch(.compare(.LtU, .I64, index, count), loop, done)
        .enter(done)
    }

    // Does the same with a limit that is a constant, computed after the addition.
    mtd nextTurnBelow(index: u32, limit: u64, loop, done: u32)
    {
        .copy(index, .binary(.Add, .I64, index, .constant(.I64, 1)))
        .branch(.compare(.LtU, .I64, index, .constant(.I64, limit)), loop, done)
        .enter(done)
    }

    mtd value(type: IrType)->IrValue => .current().addValue(type)

    mtd slot(size: u32, align = 8_u32)->u32 => .current().addSlot(size, align)

    mtd raw(op: IrOp, type: IrType, dst, a, b: u32, imm: u64)
    {
        .current().emit(.block, IrInst{op, type, dst, a, b, 0, imm: imm})
    }

    // Adds an instruction whose result is a new value of type `result`.
    mtd emit(op: IrOp, type, result: IrType, a = NoValue, b = NoValue, imm = 0_u64)->IrValue
    {
        let dst = .value(result)
        .raw(op, type, dst, a, b, imm)
        return dst
    }

    mtd binary(op: IrOp, type: IrType, a, b: IrValue)->IrValue        => .emit(op, type, type, a, b)
    mtd compare(op: IrOp, type: IrType, a, b: IrValue)->IrValue       => .emit(op, type, .I8, a, b)
    mtd unary(op: IrOp, type: IrType, a: IrValue)->IrValue            => .emit(op, type, type, a)
    mtd constant(type: IrType, bits: u64)->IrValue                    => .emit(.Const, type, type, imm: bits)
    mtd float64(value: f64)->IrValue                                  => .constant(.F64, cast #bit(u64, value))
    mtd float32(value: f32)->IrValue                                  => .constant(.F32, cast #bit(u32, value))
    mtd load(type: IrType, address: IrValue, offset = 0_u64)->IrValue => .emit(.Load, type, type, address, imm: offset)
    mtd copy(dst, src: IrValue) { .raw(.Copy, .current().values[dst], dst, src, NoValue, 0) }

    mtd store(type: IrType, address, value: IrValue, offset = 0_u64)
    {
        .raw(.Store, type, NoValue, address, value, offset)
    }

    mtd jump(block: u32) { .raw(.Jump, .Void, NoValue, block, NoValue, 0) }

    mtd branch(condition: IrValue, yes, no: u32) { .raw(.Branch, .I8, condition, yes, no, 0) }

    mtd ret(type: IrType, value: IrValue) { .raw(.Return, type, NoValue, value, NoValue, 0) }

    mtd retVoid() { .raw(.Return, .Void, NoValue, NoValue, NoValue, 0) }

    mtd trap(code: IrTrap) { .raw(.Trap, .Void, NoValue, NoValue, NoValue, cast(u64, code)) }

    mtd call(op: IrOp, type: IrType, target: u32, args: [..] const IrValue)->IrValue
    {
        let start = cast(u32, .current().arguments.count)
        .current().arguments.add(args)
        let dst = type == .Void ? NoValue : .value(type)
        .raw(op, type, dst, target, start, args.count)
        return dst
    }

    mtd host(name: string, address: maybe *const void, returnType: IrType, params: [..] const IrType)->u32
    {
        with var function: IrHostFunction
        {
            .name       = name
            .address    = address
            .returnType = returnType
            .params.add(params)
        }

        .module.hosts.add(#move function)
        return cast(u32, .module.hosts.count - 1)
    }
}

// Builds `func(a, b)->a op b`, whose operands can be constants.
func buildBinary(builder: *IrBuilder, op: IrOp, type, result: IrType, constA: maybe *const u64, constB: maybe *const u64)->u32
{
    let index = builder.begin("binary", result, [type, type])
    let a     = constA ? builder.constant(type, deref constA) : 0_u32
    let b     = constB ? builder.constant(type, deref constB) : 1_u32
    builder.ret(result, builder.emit(op, type, result, a, b))
    return index
}
