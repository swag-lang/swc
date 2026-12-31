#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Returns whether a function of the system goes on at a place that the program saved before, in a frame that is still there.
// Such a function takes the address of what was saved first.
func jumpsBack(name: string)->bool => name == "siglongjmp" or name == "longjmp" or name == "_longjmp" or name == "RtlRestoreContext"

impl Emitter
{
    // Writes the routine that comes before a jump to an earlier place, whose storage is the first argument.
    //
    // The jump can abandon calls that the host made to the program: a function that sorts, or a signal. The innermost call is
    // then the one that has the frame of the place, where the storage is: the closest call above it. A stack for signals is
    // elsewhere, so none of its calls comes between the two. The jump gives `rbx` and `r12` back.
    //
    // The calls of other threads keep their entry.
    mtd emitForget(vectorBytes: s32)
        where ends .asm.fixups
    {
        const EntryAt = cast(s32, #offsetof(Context.entry))

        let asm     = ref .asm
        let storage = regOperand(.abi.intArgs[0])
        asm.need(256)
        .routines[cast(u8, Routine.Forget)] = asm.size()
        let isAway = .isOpen ? .skipOtherThread(R10) : 0_u32
        asm.loadZero(3, R10, contextMem(EntryAt))
        asm.movImm(R11, Swag.U64.Max)
        let again = asm.size()
        asm.alu(.Cmp, true, R10, storage)
        let isBelow = asm.skipIf(.Below)
        asm.alu(.Cmp, true, R10, regOperand(R11))
        let isOuter = asm.skipIf(.AboveEqual)
        asm.mov(true, R11, R10)
        asm.bind(isBelow)
        asm.bind(isOuter)
        asm.loadZero(3, R10, Mem{base: R10, disp: vectorBytes})
        asm.testSelf(3, R10)
        asm.jumpBack(.NotEqual, again)
        asm.aluImm(.Cmp, true, regOperand(R11), -1)
        let isUnknown = asm.farSkipIf(.Equal)
        asm.store(3, contextMem(EntryAt), R11)
        .emitStackLimit(R11)
        asm.bindFar(isUnknown)
        if .isOpen
        {
            asm.bindFar(isAway)
        }

        asm.ret()
    }
}
