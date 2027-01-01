#global private
#global #[Swag.StrictSafety]

using Core

// Builds a valid function that uses most of the operations.
func buildValid()->IrModule
{
    var module: IrModule
    module.data.resize(16)
    module.relocations.add(IrRelocation{8, false, 16})
    var host: IrHostFunction
    host.name       = "host"
    host.returnType = .F64
    host.params.add(.F64)
    module.hosts.add(#move host)

    var b    = IrWriter.start(ref module, "valid", .I32, [.I32, .F64])
    let next = b.addBlock()
    let slot = b.op(.SlotAddress, .I64, b.slot(8), imm: 8)     // 2
    let sum  = b.op(.Add, .I32, 0, 0)     // 3
    b.store(.I32, slot, sum)
    let test = b.op(.LtS, .I32, sum, 0)     // 4
    b.branch(test, next, next)

    b.begin(next)
    discard b.call(.CallHost, .F64, 0, [1])       // 5
    discard b.op(.IntToFloatS, .F64, 0)           // 6
    discard b.op(.FloatToFloat, .F32, 1)          // 7
    discard b.op(.Select, .I32, 0, sum, test)     // 8
    discard b.call(.Call, .I32, 0, [0, 1])        // 9
    b.ret(0)
    return module
}

// Breaks one instruction of the valid function, and returns what the verifier says.
func messageAfter(change: func(function: *IrFunction))->String
{
    var module = buildValid()
    change(ref module.functions[0])
    var check = verifyModule(ref module)
    Swag.require(not check.isValid())
    return check.message
}

private func messageAfterNop()->String
{
    var module = buildValid()
    module.functions[0].code.add(IrInst{op: .Nop, dst: NoValue})
    var check = verifyModule(ref module)
    Swag.require(not check.isValid())
    return check.message
}

private func messageAfterBlock()->String
{
    var module = buildValid()
    discard module.functions[0].addBlock()
    var check = verifyModule(ref module)
    Swag.require(not check.isValid())
    return check.message
}

private func messageAfterSlot()->String
{
    var module = buildValid()
    discard module.functions[0].addSlot(8, 3)
    var check = verifyModule(ref module)
    Swag.require(not check.isValid())
    return check.message
}

#test
{
    var module = buildValid()
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(verifyFunction(ref module, 0).isValid())
    discard addFib(ref module)
    discard addSieve(ref module)
    Swag.require(verifyModule(ref module).isValid())
}

#test
{
    // The code of the valid function.
    const SlotAddress = 0
    const Add         = 1
    const Store       = 2
    const LtS         = 3
    const Branch      = 4
    const CallHost    = 5
    const IntToFloat  = 6
    const Convert     = 7
    const Select      = 8
    const Call        = 9
    const Return      = 10

    Swag.require(messageAfter(func(f) { f.code[Add].a = 99 }) ==
                 "function 0 `valid`, block 0, instruction 1 (Add): operand a is 99, there are 10 values")
    Swag.require(messageAfter(func(f) { f.code[Add].b = 1 }) ==
                 "function 0 `valid`, block 0, instruction 1 (Add): b is value 1 of type F64, not I32")
    Swag.require(messageAfter(func(f) { f.code[Add].dst = NoValue }) ==
                 "function 0 `valid`, block 0, instruction 1 (Add): dst is missing")
    Swag.require(messageAfter(func(f) { f.code[Add].type = .F64 }) ==
                 "function 0 `valid`, block 0, instruction 1 (Add): works on integers, not on F64")
    Swag.require(messageAfter(func(f) { f.code[Store].dst = 0 }) ==
                 "function 0 `valid`, block 0, instruction 2 (Store): writes no value, but dst is 0")
    Swag.require(messageAfter(func(f) { f.code[LtS].dst = 0 }) ==
                 "function 0 `valid`, block 0, instruction 3 (LtS): dst is value 0 of type I32, not I8")
    Swag.require(messageAfter(func(f) { f.code[Branch].b = 2 }) ==
                 "function 0 `valid`, block 0, instruction 4 (Branch): goes to block 2, there are 2 blocks")
    Swag.require(messageAfter(func(f) { f.code[SlotAddress].a = 1 }) ==
                 "function 0 `valid`, block 0, instruction 0 (SlotAddress): slot is 1, there are 1 slots")
    Swag.require(messageAfter(func(f) { f.code[SlotAddress].imm = 9 }) ==
                 "function 0 `valid`, block 0, instruction 0 (SlotAddress): refers to 9, which must be below 9")
    Swag.require(messageAfter(func(f) { f.code[CallHost].type = .F32
        f.code[CallHost].dst = NoValue }) ==
                 "function 0 `valid`, block 1, instruction 5 (CallHost): has type F32, but its callee returns F64")
    Swag.require(messageAfter(func(f) { f.code[CallHost].imm = 0 }) ==
                 "function 0 `valid`, block 1, instruction 5 (CallHost): gives 0 arguments to a callee with 1 parameters")
    Swag.require(messageAfter(func(f) { f.code[IntToFloat].a = 1 }) ==
                 "function 0 `valid`, block 1, instruction 6 (IntToFloatS): cannot convert F64 to F64")
    Swag.require(messageAfter(func(f) { f.code[Convert].op = .BitCast }) ==
                 "function 0 `valid`, block 1, instruction 7 (BitCast): cannot convert F64 to F32")
    Swag.require(messageAfter(func(f) { f.code[Select].imm = 0 }) ==
                 "function 0 `valid`, block 1, instruction 8 (Select): imm is value 0 of type I32, not I8")
    Swag.require(messageAfter(func(f) { f.code[Call].imm = 9 }) ==
                 "function 0 `valid`, block 1, instruction 9 (Call): arguments 1 to 10 are out of the 3 arguments of the function")
    Swag.require(messageAfter(func(f) { f.arguments[1] = 1 }) ==
                 "function 0 `valid`, block 1, instruction 9 (Call): argument 0 is value 1 of type F64, not I32")
    Swag.require(messageAfter(func(f) { f.code[Return].type = .Void }) ==
                 "function 0 `valid`, block 1, instruction 10 (Return): returns Void, but the function returns I32")
    Swag.require(messageAfter(func(f) { f.code[Return].op = .Nop
        f.code[Return].type = .Void }) ==
                 "function 0 `valid`, block 1, instruction 10 (Nop): does not end the block")
    Swag.require(messageAfter(func(f) { f.code[Add] = {op: .Jump, dst: NoValue} }) ==
                 "function 0 `valid`, block 0, instruction 1 (Jump): ends the block before its last instruction")
    Swag.require(messageAfter(func(f) { f.blocks[1] = {6, 5} }) ==
                 "function 0 `valid`, instruction 5 (CallHost): belongs to no block")
    Swag.require(messageAfterNop() ==
                 "function 0 `valid`, instruction 11 (Nop): belongs to no block")
    Swag.require(messageAfter(func(f) { f.blocks[1] = {4, 7} }) ==
                 "function 0 `valid`, block 1: starts at instruction 4, inside of block 0")
    Swag.require(messageAfter(func(f) { f.blocks[1].count = 7 }) ==
                 "function 0 `valid`, block 1: ends after the 11 instructions of the function")
    Swag.require(messageAfterBlock() ==
                 "function 0 `valid`, block 2: no instruction")
    Swag.require(messageAfterSlot() ==
                 "function 0 `valid`: slot 1 has alignment 3, not a power of two up to 16")
    Swag.require(messageAfter(func(f) { f.values[9] = .Void }) == "function 0 `valid`: value 9 has no type")
}

#test
{
    var module = buildValid()
    module.relocations[0].offset = 9
    Swag.require(verifyModule(ref module).message == "relocation 0 writes at offset 9 of 16 bytes of data")
    module.relocations[0] = {0, true, 1}
    Swag.require(verifyModule(ref module).message == "relocation 0 has target 1, which must be below 1")
}

#test
{
    // The addend of a fused operation is a value of its type too.
    func check(type: IrType, a, addend: u32)->String
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "fused", .Void, [.F32, .F64, .I32])
        discard b.op(.MulAddF, type, a, a, addend)
        b.emit({op: .Return, dst: NoValue})
        return verifyModule(ref module).message
    }

    Swag.require(check(.F32, 0, 0) == "")
    Swag.require(check(.F64, 1, 1) == "")
    Swag.require(check(.F32, 0, 1) == "function 0 `fused`, block 0, instruction 0 (MulAddF): imm is value 1 of type F64, not F32")
    Swag.require(check(.F32, 0, 99) == "function 0 `fused`, block 0, instruction 0 (MulAddF): operand imm is 99, there are 4 values")
    Swag.require(check(.I32, 2, 2) == "function 0 `fused`, block 0, instruction 0 (MulAddF): works on floats, not on I32")
}

// A structure of two registers comes back at an address, which is the last parameter.
#test
{
    var module = buildValid()
    module.hosts[0].words = [.I64, .F64]
    Swag.require(verifyModule(ref module).message == "host function 0 `host`: the registers of its result are not valid")
    module.hosts[0].returnType = .Void
    module.hosts[0].params.add(.I64)
    module.functions.clear()
    module.relocations.clear()
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(Utf8.startsWith(cast([..] const u8, printModule(ref module).toString()), "host 0 host(F64, I64)->{I64, F64}\n"))
}
