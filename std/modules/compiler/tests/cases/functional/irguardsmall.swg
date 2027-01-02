#global private

using Core

// Only a constant, non-query guard for at most 65 bytes may use the short entry.
#test
{
    var module: IrModule
    var general = IrWriter.start(ref module, "Swag.__guardWrite", .I8, [.I64, .I64, .I64])
    general.ret(general.integer(.I8, 1))
    var short = IrWriter.start(ref module, "Swag.__guardWriteSmall", .I8, [.I64, .I64, .I64])
    short.ret(short.integer(.I8, 1))
    var caller = IrWriter.start(ref module, "writes", .I8, [.I64, .I64, .I64])
    var calls: Array!{u32}
    for size, index in [0_s64, 1, 65, 66, 128]
    {
        let bytes = caller.integer(.I64, size)
        discard caller.call(.Call, .I8, general.index, [0, bytes, 2])
        let code = ref caller.function().code
        calls.add(cast(u32, code.count - 1))
        code.backPtr().detail = index == 1 ? LoopGuardCall : GuardCall
    }

    // A runtime size and a loop-wide query must keep the general entry.
    discard caller.call(.Call, .I8, general.index, [0, 1, 2])
    let dynamicAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    let variable = caller.value(.I64)
    caller.copy(variable, caller.integer(.I64, 8))
    caller.copy(variable, 1)
    discard caller.call(.Call, .I8, general.index, [0, variable, 2])
    let variableAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    let bytes = caller.integer(.I64, 8)
    discard caller.call(.Call, .I8, general.index, [0, bytes, 2])
    let queryAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardQuery
    caller.ret(caller.integer(.I8, 1))

    specializeSmallWriteGuards(ref module, 1)
    let code = ref module.functions[caller.index].code
    for at, i in calls
    {
        Swag.require(code[at].a == (i < 3 ? short.index : general.index))
    }
    Swag.require(code[dynamicAt].a == general.index)
    Swag.require(code[variableAt].a == general.index)
    Swag.require(code[queryAt].a == general.index)
}

// A predecessor that cannot be reached must not prevent a local constant from being recognized.
#test
{
    var module: IrModule
    var general = IrWriter.start(ref module, "Swag.__guardWrite", .I8, [.I64, .I64, .I64])
    general.ret(general.integer(.I8, 1))
    var short = IrWriter.start(ref module, "Swag.__guardWriteSmall", .I8, [.I64, .I64, .I64])
    short.ret(short.integer(.I8, 1))
    var caller = IrWriter.start(ref module, "unreachable", .I8, [.I64])
    let dead = caller.addBlock()
    let join = caller.addBlock()
    caller.jump(join)
    caller.begin(dead)
    caller.jump(join)
    caller.begin(join)
    let size = caller.integer(.I64, 8)
    discard caller.call(.Call, .I8, general.index, [0, size, 0])
    let at = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    caller.ret(caller.integer(.I8, 1))

    specializeSmallWriteGuards(ref module, 1)
    Swag.require(module.functions[caller.index].code[at].a == short.index)
}

// A later definition or one branch's definition cannot prove the value at a call.
#test
{
    var module: IrModule
    var general = IrWriter.start(ref module, "Swag.__guardWrite", .I8, [.I64, .I64, .I64])
    general.ret(general.integer(.I8, 1))
    var short = IrWriter.start(ref module, "Swag.__guardWriteSmall", .I8, [.I64, .I64, .I64])
    short.ret(short.integer(.I8, 1))
    var caller = IrWriter.start(ref module, "missingDefinition", .I8, [.I64, .I8])
    let size = caller.value(.I64)
    discard caller.call(.Call, .I8, general.index, [0, size, 0])
    let early = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    let yes = caller.addBlock()
    let no = caller.addBlock()
    let join = caller.addBlock()
    caller.branch(1, yes, no)
    caller.begin(yes)
    caller.emit({op: .Const, type: .I64, dst: size, imm: 8})
    caller.jump(join)
    caller.begin(no)
    caller.jump(join)
    caller.begin(join)
    discard caller.call(.Call, .I8, general.index, [0, size, 0])
    let afterBranch = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    caller.ret(caller.integer(.I8, 1))

    specializeSmallWriteGuards(ref module, 1)
    let code = ref module.functions[caller.index].code
    Swag.require(code[early].a == general.index)
    Swag.require(code[afterBranch].a == general.index)
}

// A unique entry constant reaches later blocks; another write anywhere invalidates that proof.
#test
{
    var module: IrModule
    var general = IrWriter.start(ref module, "Swag.__guardWrite", .I8, [.I64, .I64, .I64])
    general.ret(general.integer(.I8, 1))
    var short = IrWriter.start(ref module, "Swag.__guardWriteSmall", .I8, [.I64, .I64, .I64])
    short.ret(short.integer(.I8, 1))
    var caller = IrWriter.start(ref module, "entrySizes", .I8, [.I64, .I8])
    let early = caller.value(.I64)
    discard caller.call(.Call, .I8, general.index, [0, early, 0])
    let beforeDefinition = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    caller.emit({op: .Const, type: .I64, dst: early, imm: 2})
    let size = caller.integer(.I64, 2)
    let limit = caller.integer(.I64, 65)
    let large = caller.integer(.I64, 66)
    let changed = caller.value(.I64)
    caller.emit({op: .Const, type: .I64, dst: changed, imm: 2})
    let yes = caller.addBlock()
    let no = caller.addBlock()
    let join = caller.addBlock()
    caller.branch(1, yes, no)
    caller.begin(yes)
    discard caller.call(.Call, .I8, general.index, [0, size, 0])
    let smallAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    discard caller.call(.Call, .I8, general.index, [0, limit, 0])
    let limitAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = LoopGuardCall
    discard caller.call(.Call, .I8, general.index, [0, large, 0])
    let largeAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    discard caller.call(.Call, .I8, general.index, [0, size, 0])
    let queryAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardQuery
    caller.jump(join)
    caller.begin(no)
    caller.copy(changed, caller.integer(.I64, 66))
    caller.jump(join)
    caller.begin(join)
    discard caller.call(.Call, .I8, general.index, [0, changed, 0])
    let changedAt = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    discard caller.call(.Call, .I8, general.index, [0, early, 0])
    let afterDefinition = cast(u32, caller.function().code.count - 1)
    caller.function().code.backPtr().detail = GuardCall
    caller.ret(caller.integer(.I8, 1))

    specializeSmallWriteGuards(ref module, 1)
    let code = ref module.functions[caller.index].code
    Swag.require(code[beforeDefinition].a == general.index)
    Swag.require(code[smallAt].a == short.index and code[limitAt].a == short.index)
    Swag.require(code[largeAt].a == general.index and code[queryAt].a == general.index)
    Swag.require(code[changedAt].a == general.index)
    Swag.require(code[afterDefinition].a == short.index)
}
