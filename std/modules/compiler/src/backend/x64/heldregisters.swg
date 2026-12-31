#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Keep a caller's accumulator in the last allocatable vector register on System V.
// A short scalar leaf uses only the allocated registers and the two scratch registers.
// One block rules out vector loops. Stores, divisions and square roots could form packs, which
// assign their own registers.
const LeafFloatMask = 1_u32 << (FirstXmm + 13)

func keepsLeafRegister(function: *const IrFunction)->bool
{
    const MaxSize = 64
    if not function.isLocal or function.isReplaced or function.isWindows or
       not isFloat(function.returnType) or function.blocks.count != 1 or function.code.count > MaxSize
    {
        return false
    }

    for ref inst in function.code
    {
        switch inst.op
        {
        case .Nop, .Const, .Copy, .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS,
             .AddF, .SubF, .MulF, .NegF, .MulAddF, .FloatToFloat, .IntToFloatS, .IntToFloatU,
             .ExtendS, .ExtendU, .Truncate, .Load, .GlobalAddress, .Return:
            if inst.type >= .V128
            {
                return false
            }

        default:
            return false
        }
    }

    return true
}

// Parameters that stay in the registers where [[Compiler.IrFunction.carried]] puts them.
//
// A function that gives the same value to all the functions which receive something in such a register never writes it, and has
// nothing to save. Another one saves the register as any that calls keep, and those that it calls this way write it.
impl Body
{
    // Finds these registers.
    mtd findHeld(module: *const IrModule)
    {
        .held = 0
        let function = ref module.functions[.function]
        for parameter, i in function.carried where parameter != 0
        {
            .held |= 1_u32 << CarriedRegs[i]
        }

        if .held == 0
        {
            return
        }

        for ref inst in .insts
        {
            for parameter, i in function.carried where parameter != 0 and inst.dst == parameter - 1
            {
                .held &= ~(1_u32 << CarriedRegs[i])
            }

            if inst.op != .Call
            {
                continue
            }

            for given, i in module.functions[inst.a].carried where given != 0
            {
                let parameter = function.carried[i]
                if parameter == 0 or .sourceOf(.arguments[inst.b + given - 1]) != parameter - 1
                {
                    .held &= ~(1_u32 << CarriedRegs[i])
                }
            }
        }
    }

    // Returns the registers that a call writes to give its arguments, among those that calls keep.
    mtd const writtenByCall(module: *const IrModule, call: *const Inst)->u32
    {
        var result = 0_u32
        if call.op == .Call
        {
            for given, i in module.functions[call.a].carried where given != 0
            {
                result |= 1_u32 << CarriedRegs[i]
            }
        }

        return result & ~.held
    }

    // Returns the value that `value` is a copy of, when it is nothing else.
    private mtd sourceOf(value: u32)->u32
    {
        const MaxSteps = 4

        var result = value
        for _ in MaxSteps
        {
            let def = .onlyDef(result)
            if not def or def.op != .Copy
            {
                break
            }

            result = def.a
        }

        return result
    }
}
