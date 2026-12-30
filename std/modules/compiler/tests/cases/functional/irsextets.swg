#global private

// Read a triplet as a 24-bit word and translate each six-bit field through a table.
private func makeFields(module: *IrModule, size: u32, lowFirst: bool, table = 208_u64, dest = 96_u64, wrongMask = false, mutable = false)
{
    module.data.resize(288)
    for i in module.data.count
    {
        module.data[i] = cast(u8, (91 * i + i * i + 157) & 255)
    }

    var b      = IrWriter.start(module, "fields", .I64)
    let input  = b.op(.GlobalAddress, .I64, imm: 16)
    let output = b.op(.GlobalAddress, .I64, imm: dest)
    let lookup = b.op(.GlobalAddress, .I64, imm: table)
    if not mutable
    {
        b.function().code.backPtr().detail = 1
    }

    let bound = b.integer(.I64, size)
    let zero  = b.integer(.I64, 0)
    var step:   [5] u32
    var shifts: [4] u32
    for i in 5_u32
    {
        step[i] = b.integer(.I64, i)
        if i < 4
        {
            shifts[i] = b.integer(.I32, 18 - 6 * i)
        }
    }

    let mask   = b.integer(.I32, wrongMask ? 31 : 63)
    let byte   = b.integer(.I32, 8)
    let half   = b.integer(.I32, 16)
    let index  = b.value(.I64)
    let last   = b.value(.I64)
    let offset = b.value(.I64)
    let loop   = b.addBlock()
    let done   = b.addBlock()
    b.copy(index, zero)
    b.copy(last, step[2])
    b.copy(offset, zero)
    b.jump(loop)
    b.begin(loop)
    let middle = b.op(.Add, .I64, index, step[1])
    var parts: [3] u32
    for value, i in [index, middle, last]
    {
        let read = b.op(.Load, .I8, b.op(.Add, .I64, input, value))
        parts[i] = b.op(.ExtendU, .I32, read)
    }

    let high = b.op(.Shl, .I32, parts[lowFirst ? 2 : 0], half)
    let top  = b.op(.Or, .I32, high, b.op(.Shl, .I32, parts[1], byte))
    let word = b.op(.Or, .I32, top, parts[lowFirst ? 0 : 2])
    for i in 4_u32
    {
        let cursor = i == 0 ? offset : b.op(.Add, .I64, offset, step[i])
        let field  = i == 3 ? word : b.op(.ShrU, .I32, word, shifts[i])
        let key    = i == 0 ? field : b.op(.And, .I32, field, mask)
        let at     = b.op(.Add, .I64, lookup, b.op(.ExtendU, .I64, key))
        b.store(.I8, b.op(.Add, .I64, output, cursor), b.op(.Load, .I8, at))
    }

    b.emit({op: .Add, type: .I64, dst: offset, a: offset, b: step[4]})
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: step[3]})
    b.emit({op: .Add, type: .I64, dst: last, a: index, b: step[2]})
    b.branch(b.op(.LtS, .I64, last, bound), loop, done)
    b.begin(done)
    var sum = b.addTo(offset, last)
    for i in 88_u64
    {
        sum = b.addTo(sum, b.op(.ExtendU, .I64, b.op(.Load, .I8, output, imm: i)))
    }

    b.ret(sum)
}

private func packFields(module: *IrModule, tableSize = 64_u64)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: SextetPacker
    let places = [KeptPlace{16, 65}, {96, 89}, {208, tableSize + 1}]
    return packer.run(ref module.functions[0], ref graph, places)
}

#test
{
    for lowFirst in [false, true]
    {
        for size in [3_u32, 17, 18, 19, 20, 21, 24, 27, 30, 63]
        {
            var module: IrModule
            makeFields(ref module, size, lowFirst)
            Swag.require(verifyModule(ref module).isValid())
            let original = module
            Swag.require(packFields(ref module) == (size >= 18))
            Swag.require(verifyModule(ref module).isValid())
            let wanted = runOnce(ref original, 0, [])
            let got    = runOnce(ref module, 0, [])
            Swag.require(wanted.isFinished() and got.isFinished() and wanted.value == got.value)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias Fields = func()->u64
            let call = cast(Fields, program.address(0))
            Swag.require(call() == wanted.value)
        }
    }
}

#test
{
    // Aliased objects, a truncated or mutable table or a narrower field must keep the original loop.
    for i in 7_u32
    {
        var module: IrModule
        makeFields(ref module, 30, false, i == 0 ? 96 : i == 6 ? 16 : 208, i == 1 ? 16 : i == 2 ? 97 : 96, i == 3, i == 5)
        Swag.require(not packFields(ref module, i == 4 ? 63 : 64))
    }
}
