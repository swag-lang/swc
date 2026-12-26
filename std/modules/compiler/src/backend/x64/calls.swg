#global internal
#global namespace X64

using Core

// Calls a function, whose convention gives the places of the arguments and of the result.
private impl Emitter
{
    mtd emitCall(inst: *const Inst)
    {
        let asm   = ref .asm
        let count = cast(u32, inst.imm)
        asm.need((count * 3 + 32) * MaxInstruction)
        let target = inst.op == .CallIndirect ? .targetOf(inst, count) : regOperand(R11)
        if .isWindowsCall(inst)
        {
            // The address of the function goes after the arguments. The call keeps the registers that this
            // convention keeps, and more.
            .load(R11, .body.arguments[inst.b + count - 1])
            let abi = abiOf(.Windows)
            discard .passArguments(inst, count - 1, ref abi)
            asm.callOperand(regOperand(R11))
            .checkPending()
            .storeResult(inst)
            return
        }

        let floats = .passArguments(inst, count, ref .abi)
        if inst.op != .Call and .abi.kind == .SystemV
        {
            // A C function with a variable number of arguments reads the number of float registers there.
            asm.movImm(Rax, floats)
        }

        switch inst.op
        {
        case .Call:
            if inst.form == .Last
            {
                .emitEpilogue(inst.a)
                return
            }

            asm.callTo(.Function, inst.a)

        case .CallHost:

            // The address of a function that only the program knows waits before that of the result.
            let isIndirect = .module.hosts[inst.a].isIndirect
            let target     = isIndirect ? .lastWord(inst, count) : Mem{}
            if not .isNative and jumpsBack(.module.hosts[inst.a].name.toString())
            {
                asm.callTo(.Label, cast(u8, Routine.Forget))
            }

            asm.callOperand(memOperand(isIndirect ? Mem{base: Rsp, disp: target.disp - 8} : .hostMem(inst.a)))
            .storeWords(inst, count)
            .checkPending()

        default:
            if .isNative
            {
                asm.callOperand(target)
                break
            }

            // A function of this program needs no entry from the host: call its body.
            asm.lea(true, R10, Mem{fix: .Label, target: CodeStart})
            asm.mov(true, Rax, R11)
            asm.alu(.Sub, true, Rax, regOperand(R10))
            asm.byte(0x48)
            asm.byte(0x3D)
            asm.fixups.add(Fixup{asm.size(), 0, 0, .CodeSize})
            asm.dword(0)
            asm.lea(true, R10, Mem{base: R11, disp: cast(s32, StubSize)})
            asm.cmov(.Below, true, R11, regOperand(R10))
            asm.callOperand(regOperand(R11))
            .checkPending()
        }

        .storeResult(inst)
    }

    // Returns where the address of the function that an indirect call runs is once its arguments are ready: `R11`
    // when these can take the registers that tell it, or when the call reads the address first.
    mtd targetOf(inst: *const Inst, count: u32)->Operand
    {
        var taken = 1_u32 << Rax | 1_u32 << R10 | 1_u32 << R11
        for i in Math.min(count, .abi.intArgCount)
        {
            taken |= 1_u32 << .abi.intArgs[i]
        }

        if inst.flags & .MemA
        {
            let mem     = .addressOf(inst.c)
            let isTaken = (mem.base != NoReg and taken >> mem.base & 1) or (mem.index != NoReg and taken >> mem.index & 1)
            if .isNative and not isTaken
            {
                return memOperand(mem)
            }

            .asm.loadZero(3, R11, mem)
            return regOperand(R11)
        }

        let reg = .body.values[inst.a].remat ? NoReg : .regOf(inst.a)
        if .isNative and reg != NoReg and not (taken >> reg & 1)
        {
            return regOperand(reg)
        }

        .load(R11, inst.a)
        return regOperand(R11)
    }

    // Returns the function that a call names, if it is one of the module.
    mtd const calledBy(call: *const Inst)->maybe *const IrFunction => call.op == .Call ? ref .module.functions[call.a] : null

    // Returns whether a call follows the convention of Windows in a program for another system.
    mtd const isWindowsCall(inst: *const Inst)->bool => inst.op == .CallHost and .module.hosts[inst.a].isWindows

    mtd storeResult(inst: *const Inst)
    {
        if inst.dst != NoValue
        {
            .storePlace(inst.dst, isFloat(.typeOf(inst.dst)) ? Xmm0 : Rax)
        }
    }

    // Writes the two registers of the structure that a host function returned, at the address that is
    // its last stack argument.
    mtd storeWords(inst: *const Inst, count: u32)
    {
        let host = ref .module.hosts[inst.a]
        if host.words[0] == .Void
        {
            return
        }

        .asm.need(4 * MaxInstruction)
        .asm.loadZero(3, R10, .lastWord(inst, count))
        var ints, floats: u8
        for type, i in host.words
        {
            let mem = Mem{base: R10, disp: cast(s32, i * 8)}
            if type == .F64
            {
                .asm.storeFloat(true, mem, Xmm0 + floats)
                floats += 1
            }
            else
            {
                .asm.store(3, mem, ints ? Rdx : Rax)
                ints += 1
            }
        }
    }

    // Puts the structure whose address is in `rax` in the two registers where C expects it.
    mtd loadWords()
    {
        let words = .module.functions[.function].words
        if words[0] == .Void
        {
            return
        }

        .asm.need(3 * MaxInstruction)
        .asm.mov(true, R10, Rax)
        var ints, floats: u8
        for type, i in words
        {
            let mem = Mem{base: R10, disp: cast(s32, i * 8)}
            if type == .F64
            {
                .asm.movFloat(true, Xmm0 + floats, memOperand(mem))
                floats += 1
            }
            else
            {
                .asm.loadZero(3, ints ? Rdx : Rax, mem)
                ints += 1
            }
        }
    }

    // Returns the place of the last stack argument of a call.
    mtd const lastWord(inst: *const Inst, count: u32)->Mem
    {
        var cursor: ArgumentCursor
        for i in count
        {
            discard cursor.next(ref .abi, .typeOf(.body.arguments[inst.b + i]))
        }

        return {base: Rsp, disp: cast(s32, .abi.shadow + (cursor.stack - 1) * 8)}
    }

    // Goes back to the host when the program was stopped during a call out of it.
    mtd checkPending()
    {
        if .isNative
        {
            return
        }

        .asm.compareImm(2, memOperand(contextMem(cast(s32, #offsetof(Context.pending)))), 0)
        .asm.jumpTo(.NotEqual, .Label, cast(u8, Routine.Unwind))
    }

    // Puts each argument in the place that `abi` gives it, and returns how many are in float registers.
    mtd passArguments(inst: *const Inst, count: u32, abi: *const Abi)->u32
    {
        // The arguments on the stack come first, while every register still holds its value.
        let callee = .calledBy(inst)
        var cursor: ArgumentCursor
        var moves:  MoveList
        cursor.start(callee)
        for i in count
        {
            let value = .body.arguments[inst.b + i]
            let type  = .typeOf(value)
            let reg   = cursor.next(abi, type)
            if reg != NoReg
            {
                let source = .body.values[value].remat ? NoReg : .regOf(value)
                if source != NoReg
                {
                    addMove(ref moves, source, reg)
                }

                continue
            }

            let mem = Mem{base: Rsp, disp: cast(s32, abi.shadow + (cursor.stack - 1) * 8)}
            if isFloat(type)
            {
                .load(.abi.floatScratch, value)
                .asm.storeFloat(type == .F64, mem, .abi.floatScratch)
            }
            else
            {
                if .body.values[value].remat and .body.definition(value).op == .Const
                {
                    let bits = cast #bit(s64, .body.definition(value).imm & maskOf(type))
                    if fits32(bits)
                    {
                        .asm.storeImm(3, mem, cast(s32, bits))
                        continue
                    }
                }

                .loadExtended(R10, value, false)
                .asm.store(3, mem, R10)
            }
        }

        .moveAll(ref moves)

        // What is not in a register can be read once the moves are done.
        cursor.start(callee)
        for i in count
        {
            let value   = .body.arguments[inst.b + i]
            let type    = .typeOf(value)
            let reg     = cursor.next(abi, type)
            let isRemat = .body.values[value].remat
            if reg == NoReg
            {
                continue
            }

            if isRemat and .body.definition(value).op == .Const and not isFloat(type)
            {
                // No call reads the flags.
                .asm.movImm(reg, .body.definition(value).imm)
            }
            else if isRemat or .regOf(value) == NoReg
            {
                .load(reg, value)
            }

            // The C convention expects small integers to fill 32 bits.
            if inst.op != .Call and (type == .I8 or type == .I16) and not isRemat
            {
                .asm.extend(false, sizeLog2(type), false, reg, regOperand(reg))
            }
        }

        return Math.min(cursor.floats, abi.floatArgCount)
    }
}
