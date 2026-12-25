#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const StructBytes = 48_u32

// Adds a function that builds a structure from its default value, which is data, and from its parameters, then copies
// it to `copies` places. It returns a sum of what these places hold.
//
// The default value goes through another variable first when `isFar` is true, and the data can change when `isFixed` is
// false.
func addBuilder(module: *IrModule, dice: *IrDice, copies: u32, isFixed = true, isFar = false)
{
    var touch = IrWriter.start(module, "touch", .I64, [.I64])
    touch.ret(touch.op(.Load, .I64, 0))
    touch.function().isKept = true

    var b = IrWriter.start(module, "build", .I64, [.I64, .I64, .I64, .I64])
    for i in StructBytes
    {
        module.data.add(cast(u8, i * 7 + 1))
    }

    let memory = b.op(.SlotAddress, .I64, b.slot(StructBytes * copies))
    let value  = b.op(.SlotAddress, .I64, b.slot(StructBytes))
    let data   = b.op(.GlobalAddress, .I64)
    b.function().code[b.function().code.count - 1].detail = isFixed ? 1 : 0
    b.function().isKept = true
    var source = data
    if isFar
    {
        source = b.op(.SlotAddress, .I64, b.slot(StructBytes))
        copyBytes(ref b, source, data)
    }

    copyBytes(ref b, value, source)
    let types:  [6] IrType = [.I64, .I32, .I8, .I32, .I64, .I16]
    let places: [6] u32    = [0, 8, 13, 20, 24, 38]
    let first = dice.below(6)
    for i in 2 + dice.below(4)
    {
        let field = (first + i) % 6
        let param = dice.below(4)
        let type  = types[field]
        b.store(type, value, type == .I64 ? param : b.op(.Truncate, type, param), places[field])
    }

    for i in copies
    {
        copyBytes(ref b, b.op(.Add, .I64, memory, b.integer(.I64, i * StructBytes)), value)
    }

    // The copies are in memory for good.
    var sum = b.call(.Call, .I64, 0, [memory])
    for i in StructBytes * copies / 8
    {
        let word = b.op(.Load, .I64, b.op(.Add, .I64, memory, b.integer(.I64, i * 8)))
        sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), word)
    }

    b.ret(sum)
}

func copyBytes(b: *IrWriter, target, source: u32)
{
    b.emit({op: .MemCopy, dst: NoValue, a: target, b: source, imm: StructBytes})
}

func resultOf(module: *const IrModule)->u64
{
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    let result = interpreter.call(1, [0x1234_5678_9ABC_DEF0, 3, 0xFFFF_FFFF_FFFF_FF00, 77])
    Swag.require(result.status == .Finished)
    return result.value
}

// A structure that a function builds and copies once is written directly in its destination, with the same bytes.
#test
{
    for seed in seedCount(200)
    {
        for copies in [1_u32, 2]
        {
            var module: IrModule
            var dice = IrDice{seed}
            addBuilder(ref module, ref dice, copies)
            let source = module
            var promoter: SlotPromoter
            discard promoter.run(ref module.functions[1])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            Swag.require(resultOf(ref module) == resultOf(ref source), Format.toString("seed %", seed).toString())
            for ref inst in module.functions[1].code
            {
                Swag.require(inst.op != .MemCopy, Format.toString("seed %", seed).toString())
            }
        }
    }
}

// So is a structure that comes from memory that can change, whatever the variables it goes through.
#test
{
    for seed in seedCount(200)
    {
        for isFar in [false, true]
        {
            var module: IrModule
            var dice = IrDice{seed}
            addBuilder(ref module, ref dice, cast(u32, 1 + seed % 3), isFixed: seed % 2 == 0, isFar: isFar)
            let source = module
            var promoter: SlotPromoter
            discard promoter.run(ref module.functions[1])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            Swag.require(resultOf(ref module) == resultOf(ref source), Format.toString("seed %", seed).toString())
        }
    }
}

// Changing one field of a small copy leaves no copy through the stack.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "change", .Void, [.I64, .I64, .I32])
    let value = b.op(.SlotAddress, .I64, b.slot(24))
    b.emit({op: .MemCopy, dst: NoValue, a: value, b: 1, imm: 24})
    b.store(.I32, value, 2, 4)
    b.emit({op: .MemCopy, dst: NoValue, a: 0, b: value, imm: 24})
    b.retVoid()
    var promoter: SlotPromoter
    Swag.require(promoter.run(ref module.functions[0]))
    Swag.require(verifyModule(ref module).isValid())
    for ref inst in module.functions[0].code
    {
        Swag.require(inst.op != .MemCopy)
    }
}

// An address is marked when the value there never changes, in another way when it holds an address.
#test
{
    var module: IrModule
    module.data.resize(64)
    module.variables.add([{0, 16, 8, true}, {16, 16, 8, true}, {32, 16, 8, false}, {48, 16, 8, true}])
    module.relocations.add({offset: 24, target: 0})
    var b = IrWriter.start(ref module, "read", .I64, [])
    for offset in [0_u64, 8, 16, 32, 48]
    {
        discard b.op(.GlobalAddress, .I64, imm: offset)
    }

    b.ret(b.integer(.I64, 0))
    markConstants(ref module)
    let expected: [5] u8 = [1, 1, 2, 0, 1]
    for i in 5
    {
        Swag.require(module.functions[0].code[i].detail == expected[i])
    }
}

// The optimizer reads a table of texts: their sizes, then what their addresses lead to. Nothing else that holds an address.
#test
{
    enum Place
    {
        Size
        Text
        Function     // The address of a function
        Middle       // Four bytes of an address
        Part         // An address that the data has a part of
        Variable     // A table that the program can change
    }

    for place in Place
    {
        var module: IrModule
        module.data.resize(96)
        module.data[8]  = 5
        module.data[24] = 7
        module.data[72] = 'd'
        module.variables.add([{0, 32, 16, true}, {32, 16, 16, true}, {64, 16, 16, true}, {80, 16, 16, true}])
        module.relocations.add({offset: 32, target: 64, parts: 0x0F})
        module.relocations.add({offset: 16, target: 70})
        module.relocations.add({offset: 0, isFunction: place == .Function, target: place == .Function ? 0 : 64})
        module.variables[0].isConstant = place != .Variable
        var b     = IrWriter.start(ref module, "read", .I64, [])
        let table = b.op(.GlobalAddress, .I64, imm: place == .Part ? 32 : 0)
        switch place
        {
        case .Size:            b.ret(b.op(.Load, .I64, table, imm: 24))
        case .Middle:          b.ret(b.op(.ExtendU, .I64, b.op(.Load, .I32, table, imm: 20)))
        case .Text, .Variable: b.ret(b.op(.ExtendU, .I64, b.op(.Load, .I8, b.op(.Load, .I64, table, imm: 16), imm: 2)))
        case .Function, .Part: b.ret(b.op(.Load, .I64, table))
        }

        let source = module
        markConstants(ref module)
        optimizeModule(ref module, .Full)
        var loads = 0_u32
        for ref inst in module.functions[0].code
        {
            loads += inst.op == .Load ? 1 : 0
        }

        let expected = place == .Size or place == .Text ? 0_u32 : place == .Variable ? 2 : 1
        Swag.require(loads == expected, Format.toString("% %", place, loads).toString())
        if place == .Size or place == .Text
        {
            Swag.require(module.functions[0].code[0].imm == (place == .Size ? 7 : 'd'_u8), Format.toString("%", place).toString())
        }
    }
}
