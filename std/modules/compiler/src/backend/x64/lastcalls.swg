#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Ends a function by a jump to the function that gives its result.
//
// `return f(x)` gives back the frame first, and `f` returns to the caller in its place. A function that only does this
// needs no frame at all.
impl Emitter
{
    // Marks these calls in the function that is being prepared.
    mtd findLastCalls()
    {
        let function = ref .module.functions[.function]
        if function.isWindows or
           function.words[0] != .Void or
           not function.shown.isEmpty() or
           .hasOpenSlots()
        {
            return
        }

        for block in .body.blocks where block.end - block.first > 1
        {
            let last = ref .body.insts[block.end - 1]
            if last.op != .Return
            {
                continue
            }

            var at = block.end - 1
            while at > block.first and
                  .body.insts[at - 1].op == .Nop and
                  not (.body.insts[at - 1].flags & .Vector)
            {
                at -= 1
            }

            if at == block.first
            {
                continue
            }

            let call = ref .body.insts[at - 1]
            if call.op == .Call and
               .body.writtenByCall(.module, call) == 0 and
               (last.a == NoValue or last.a == call.dst) and
               .takesRegisters(call)
            {
                call.form = .Last
                last.form = .Last
            }
        }
    }

    // Tells whether something else than the function can know where one of its stack variables is.
    private mtd const hasOpenSlots()->bool
    {
        // The addresses in other memory are computed by the same operation.
        for ref inst in .body.insts where inst.op == .SlotAddress and .body.addresses[inst.c].kind == .Slot
        {
            return true
        }

        return false
    }

    private mtd const takesRegisters(call: *const Inst)->bool
    {
        var cursor: ArgumentCursor
        cursor.start(ref .module.functions[call.a])
        for i in cast(u32, call.imm)
        {
            if cursor.next(ref .abi, .typeOf(.body.arguments[call.b + i])) == NoReg
            {
                return false
            }
        }

        return true
    }
}
