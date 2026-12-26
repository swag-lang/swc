#global internal
#global namespace X64

using Core

// Opcodes that put an element of 1, 2, 4 or 8 bytes in every lane.
private const SpreadCodes: [4] u8 = [0x78, 0x79, 0x58, 0x59]

// Lays out the state that compiled code shares with the host, just before the module data.
struct Context
{
    entry:      u64     // Stack pointer of the innermost call from the host, or zero
    stackLimit: u64     // Lowest stack address the outermost call may use
    stackSize:  u64     // Stack the outermost call may use
    pending:    u32     // Index of the trap that stopped the program plus one, or zero
    running:    u32     // Number of calls that other threads make
    owner:      u64     // Thread that calls the program, or zero
    stackBase:  u64     // Lowest address of the stack of the outermost call, where a nested call can start
    padding:    [16] u8
    threads:    [128] u64     // Stack pointers of the calls that other threads make, or zero
}

#assert(#sizeof(Context) == 64 + ThreadEntries * 8)

// States why compiled code stopped before returning.
enum StopReason: u8
{
    Trap     // It ran a `Trap`
    StackOverflow     // It used more stack than the host allows
}

// Tells where compiled code can stop.
struct TrapSite
{
    reason:   StopReason
    code:     u8     // Operand of the `Trap`
    function: u32
    position: u32     // Byte offset in the source
}

// Names the routines every program holds.
enum Routine: u8
{
    Enter      // Calls the function at `rax` for the host, with `r11` stack arguments
    Trap       // Stops with trap `eax`
    Unwind     // Goes back to the innermost call from the host
    Raise      // Tells the program about a trap, whose number, position and site are the arguments, then stops
    Await      // Waits for the function of slot `r11`, and keeps the arguments
    Equal      // Tells by the zero flag whether `rcx` bytes at `rsi` and `rdi` are the same
    Copy       // Copies `rcx` bytes, [[MaxInlineBytes]] or more, from `rsi` to `rdi`
    Clear      // Clears them at `rdi`
    Forget     // Forgets the calls from the host that a jump to an earlier place abandons
}

// The entry of a function for a caller of unknown origin takes this many bytes before its body.
const StubSize = 18_u32

const NoLabel = Swag.U32.Max

// Stands for the first byte of the program among the routines.
const CodeStart = Swag.U32.Max

// Bit masks at the start of the constant pool, which `xorps` reads to negate a float.
const NegateF32 = 0_s32
const NegateF64 = 16_s32

// Tells when a flag test holds. A float comparison also needs the parity flag, set by a NaN.
struct FlagTest
{
    cond:   Cond
    parity: ParityRule
}

// Holds the code of the comparison that the branch at the end of `block` tests.
private struct TestCode
{
    block: u32 = NoValue
    count: u32
    bytes: [MaxTestBytes] u8
}

private const MaxTestBytes = 8_u32

enum ParityRule: u8
{
    Ignored
    AndClear     // `cond` and no parity
    OrSet        // `cond` or parity
}

private struct BlockJump
{
    end:     u32     // Offset just past the displacement
    block:   u32
    isShort: bool
}

// Holds the use of the address of a table, written after the function too.
private struct TableUse
{
    end:   u32     // Offset just past the displacement
    table: u32
}

// Holds a constant that a part of the code needs. A displacement to the pool counts in requests then,
// after the bit masks.
struct PoolRequest
{
    parts: [4] u64
    count: u32     // Number of `parts` used
}

const RequestSize = cast(u32, #sizeof([4] u64))

// Holds a jump to code that stops the program, written after the function.
private struct ColdJump
{
    end:  u32
    site: u32
}

// Collects the register moves that must happen at once.
struct MoveList
{
    from:  [16] Reg
    dst:   [16] Reg
    count: u32
}

// Tells how much the code of a function uses a stack slot.
struct SlotUse
{
    slot:   u32
    size:   u32
    count:  u32      // Number of instructions
    isUsed: bool     // It needs a place
}

// Words of the frame where [[Emitter.frameReg]] can go.
private const FrameWords = 256_u32

// Tells whether address `c` of an instruction is a place that it uses.
func usesAddress(inst: *const Inst)->bool
{
    return inst.flags & (.MemA | .MemB) != .Zero or
           inst.op == .Load or
           inst.op == .Store or
           inst.op == .MemZero or
           inst.op == .SlotAddress
}

// Place in the pool of the address of the first host function, after the masks. Those of the others follow.
const FirstHost = 4_u32

// Writes the machine code of the functions of a module, one after the other.
//
// The code is for this process by default: it stops through the routines, and shares a [[Context]]
// with the host. With `isNative` it stands alone, and [[generateNative]] describes what it needs.
struct Emitter
{
    module:       *const IrModule
    abi:          Abi
    asm:          Assembler
    pool:         Array!{u64}     // Constants, 16-byte aligned
    isPart:       bool            // The constants are only listed in `requests`, for whoever joins the parts
    requests:     Array!{PoolRequest}
    sites:        Array!{TrapSite}
    functions:    Array!{u32}                       // Offset of the body of each function
    sizes:        Array!{u32}                       // Bytes of the body of each function
    split:        maybe *const JitSplit  = null     // How the program finds the functions that come later
    outer:        maybe *const JitPlaces = null     // Where the first part of the program is, for the second one
    routines:     [9] u32                           // Offset of each [[Routine]]
    byteRoutines: u32                               // Offset of the ones that work on bytes, which end where the functions start
    checkStack:   bool
    isNative:     bool
    hasPlaces:    bool               // Records in `map` where the code comes from
    isOpen:       bool               // Code for this process that foreign functions can call on other threads
    trap:         u32 = NoValue      // Function that native code calls to stop, if any
    dataReach:    DataReach          // Of the function that was prepared
    map:          Native.CodeMap     // Describes native code to a debugger, and the lines of any code

    private
    {
        body:      Body
        allocator: Allocator
        epilogue:  u32     // Place of the first return of the function, or `NoLabel`
        labels:    Array!{u32}
        jumps:     Array!{BlockJump}
        cold:      Array!{ColdJump}
        endings:   Array!{u32}      // For each block that only jumps to a function, this function; none when no block does
        isSkipped: Array!{bool}     // For each block, whether it only leads to another one; none when no block does
        tableUses: Array!{TableUse}
        tableAt:   Array!{u32}          // Offset of each table
        slots:     Array!{s32}          // Offset of each stack slot
        slotUses:  Array!{SlotUse}      // Those that have a place, in the order of the frame
        frameUses: [FrameWords] u32     // Uses of each word of the frame, from offset 128
        frameReg:  Reg                  // Register that reaches the far places of the frame, or `NoReg`
        frameBias: s32                  // Its distance from the stack pointer
        function:  u32
        block:     u32      // Block being written
        codeBlock: u32      // The one that the instructions come from
        longJumps: bool     // Write every forward jump with a 32-bit displacement
        jumpsFit:  bool
        reach:     Array!{u32}       // Bytes that the code before each instruction should take
        farJumps:  Array!{u32}       // Jumps that did not reach with a short displacement, in order
        nextFar:   u32               // First of them that is not written yet
        isCopying: bool              // The code of another block is being written
        isLate:    Array!{bool}      // Blocks that are written after all the others, if there are some
        fallsInto: u32 = NoValue     // Block written after the current one, when its index does not tell it

        regionFirst: u32     // Blocks of the loop whose values are in registers for now
        regionLast:  u32
        regionLocal: u32     // First of these values
        regionSlots: Array!{Place}     // Their places outside the loop

        firstConstant: u32     // Place in the pool of the first constant of the functions

        isHalfStep: bool     // The step of a vector loop works on half registers
        isFewer:    bool     // That step rather works on half of the registers of each wide value
        hasCalls:   bool
        atBody:     bool     // The prologue was just written
        moved:      bool     // The prologue moves the stack pointer by `frame`
        frame:      s32
        saved:      u32     // Callee-saved registers to restore
        saveBase:   s32     // Offset of the saved vector registers
        spillBase:  s32
        homeBase:   s32             // Offset of the vectors that a loop reads there
        incoming:   s32             // Offset of the first stack argument of the function
        flags:      FlagTest        // What the last comparison written left in the flags
        tested:     TestCode        // The last comparison of two registers before a branch
        arrivals:   Array!{u32}     // Ways to each block, once [[onlyFollows]] needs them
        zeroReg:    Reg             // Register whose value the zero flag tells, up to offset `zeroEnd` of the code
        zeroEnd:    u32
        equalValue: u32     // Result of the comparison of memory that the flags tell, or `NoValue`
        heldValue:  u32     // Value just written to the stack from `heldReg`, up to offset `heldEnd` of the code
        heldReg:    Reg
        heldEnd:    u32
        carryAt:    u32     // Sum or difference whose carry the flags tell, up to offset `carryEnd` of the code
        carryEnd:   u32
        isSum:      bool     // The instruction being written leaves the carry of its sum or difference
        current:    u32      // Index of that instruction
        lowDone:    u32      // Product that the instruction before it has written, or `NoValue`
        zeroSize:   u8
    }
}

impl Emitter
{
    // Writes the shared routines and forgets any earlier program.
    mtd begin()
    {
        .asm.clear()
        .pool.clear()
        .pool.add(0x8000_0000_u64)
        .pool.add(0_u64)
        .pool.add(0x8000_0000_0000_0000_u64)
        .pool.add(0_u64)
        .firstConstant = FirstHost
        if not .isNative
        {
            .firstConstant += cast(u32, .module.hosts.count)
            .pool.resize(.firstConstant)
        }

        .sites.clear()
        .map.clear()
        .functions.clear()
        .functions.resize(.module.functions.count)
        .sizes.clear()
        .sizes.resize(.module.functions.count)
        if not .isNative
        {
            .emitRoutines()
        }
        else
        {
            if .trap != NoValue
            {
                .emitNativeTrap()
            }

            .byteRoutines = .asm.size()
            .emitByteRoutines()
        }
    }

    // Writes function `index` of the module.
    mtd emit(index: u32)
        where ends .asm.fixups
        where ends .map.shownPlaces
        where ends .reach
    {
        .prepare(index)
        .write()
    }

    // Chooses the instructions and the registers of function `index`.
    mtd prepare(index: u32)
        where ends .isLate
        where ends .isSkipped
        where ends .slotUses
        where ends .slots
    {
        .function     = index
        .dataReach    = {}
        .body.isFixed = .asm.isFixed
        .body.build(.module, index)
        .body.findHeld(.module)
        .orderSlots(ref .module.functions[index])
        let entry = .ownAbi()
        var abi   = .abi
        if .needsFrameReg()
        {
            abi.reserved |= 1_u32 << Rbp
        }

        abi.reserved |= .body.held

        .findLastCalls()
        .allocator.run(.module, index, ref .body, ref abi, ref entry)
        .skipEmptyBlocks()
        .findLateBlocks()
    }

    // Writes the function that was prepared. It can be written several times.
    mtd write()
        where ends .asm.fixups
        where ends .map.shownPlaces
        where ends .reach
    {
        .emitStub()

        let entry = .asm.size()
        .functions[.function] = entry
        if .split != null and .emitLead()
        {
            .sizes[.function] = .asm.size() - entry
            .map.endFunction(.asm.size())
            return
        }

        let start  = .asm.size()
        let fixups = .asm.fixups.count
        let sites  = .sites.count
        let frames = .map.frames.count
        let lines  = .map.lines.count
        .longJumps = false
        .farJumps.clear()
        .guessSizes()
        .emitBody()

        // Write the few jumps that go too far with a longer displacement, then all of them.
        const MaxTries = 3
        for i in MaxTries where not .jumpsFit
        {
            .asm.truncate(start, fixups)
            .map.truncate(frames, lines)
            .sites.truncate(sites)
            .longJumps = i == MaxTries - 1
            .emitBody()
        }

        .sizes[.function] = .asm.size() - entry
        .map.endFunction(.asm.size())
        .noteShown()
    }

    // Tells a debugger where the variables of the function are.
    private mtd noteShown()
    {
        let function = ref .module.functions[.function]
        if not .isNative or function.shown.isEmpty()
        {
            return
        }

        let top = .incoming - cast(s32, .ownAbi().shadow)
        .map.shownPlaces.add(top)
        for ref it in function.shown
        {
            .map.shownPlaces.add(.slots[it.slot] + cast(s32, it.offset) - top)
        }
    }

    // Returns whether the function that was prepared has a loop that starts on a multiple of 32 bytes.
    mtd const hasLoop()->bool
    {
        for ref block in .body.blocks where block.isAligned and block.isShort
        {
            return true
        }

        return false
    }

    // Returns the offset of a constant in the pool, where it is added if needed.
    mtd poolOffset(bits: u64)->s32
        where ends .pool
    {
        // Only the recent entries are worth searching.
        var i = .pool.count
        while i > .firstConstant and i + 64 > .pool.count
        {
            i -= 1
            if .pool[i] == bits
            {
                return cast(s32, i * 8)
            }
        }

        .pool.add(bits)
        return cast(s32, (.pool.count - 1) * 8)
    }

    // Returns the offset of 32 bytes that go together.
    mtd poolOffset(parts: [4] u64)->s32
        where ends .pool
    {
        var i = .pool.count
        while i > .firstConstant and i + 64 > .pool.count
        {
            i -= 1
            if i + 4 <= .pool.count and
               .pool[i] == parts[0] and
               .pool[i + 1] == parts[1] and
               .pool[i + 2] == parts[2] and
               .pool[i + 3] == parts[3]
            {
                return cast(s32, i * 8)
            }
        }

        .pool.add(parts)
        return cast(s32, (.pool.count - 4) * 8)
    }

    // Returns the size of what comes before the body of a function.
    mtd const leadSize()->u32 => .isNative ? 0 : StubSize

    // Fills the code up to a place where the body of a function starts at a multiple of 16.
    mtd alignFunction()
    {
        .asm.need(64)
        while (.asm.size() + .leadSize()) & 15
        {
            .asm.byte(0xCC)
        }
    }

    // Returns the offset of the entry of `function` that any code can call.
    mtd const stubOf(function: u32)->u32 => .functions[function] - StubSize
}

// Program entry and exit.
private impl Emitter
{
    // What the host can use past the limit before it calls the program again.
    const StackMargin = 0x1_0000_s32

    func contextMem(offset: s32)->Mem => Mem{fix: .Context, disp: offset}

    // Sets the limit for the call from the host whose stack pointer is in `stack`. A handler of signals can run on a
    // stack of its own, which has no limit: the one of the outermost call says nothing about it. Changes `rbx` and `r12`,
    // which the entry has already saved.
    mtd emitStackLimit(stack: Reg)
    {
        let asm = ref .asm
        if not .checkStack
        {
            return
        }

        let base  = contextMem(cast(s32, #offsetof(Context.stackBase)))
        let limit = contextMem(cast(s32, #offsetof(Context.stackLimit)))
        asm.mov(true, R12, stack)
        asm.alu(.Sub, true, R12, memOperand(base))
        asm.loadZero(3, Rbx, contextMem(cast(s32, #offsetof(Context.stackSize))))
        asm.aluImm(.Add, true, regOperand(Rbx), StackMargin)
        asm.alu(.Cmp, true, R12, regOperand(Rbx))
        asm.movImm(Rbx, Swag.U64.Max)     // The sum below is then under any stack
        let isOther = asm.skipIf(.Above)
        asm.loadZero(3, Rbx, base)
        asm.bind(isOther)
        asm.aluImm(.Add, true, regOperand(Rbx), StackMargin)
        asm.store(3, limit, Rbx)
    }

    mtd emitRoutines()
    {
        const EntryAt   = cast(s32, #offsetof(Context.entry))
        const BaseAt    = cast(s32, #offsetof(Context.stackBase))
        const SizeAt    = cast(s32, #offsetof(Context.stackSize))
        const PendingAt = cast(s32, #offsetof(Context.pending))

        let asm         = ref .asm
        let savedInts   = .abi.calleeSaved & 0xFFFF
        let savedFloats = .abi.calleeSaved >> 16
        let vectorBytes = cast(s32, Math.countOnes(savedFloats)) * 16
        asm.need(3072)

        // Save what the host expects to find unchanged, and link this call to the enclosing one.
        .routines[cast(u8, Routine.Enter)] = asm.size()
        let resumption = .abi.shadow ? 0_u32 : .emitRepeatedFault()
        for i in 16 where savedInts & (1_u32 << i)
        {
            asm.push(cast(u8, i))
        }

        if Math.countOnes(savedInts) & 1
        {
            asm.push(Rax)
        }

        asm.loadZero(3, R10, contextMem(EntryAt))
        asm.push(R10)
        let isOther = .isOpen ? .skipUnlessOwner() : 0_u32
        if .isOpen
        {
            asm.loadZero(3, R10, contextMem(EntryAt))
        }

        asm.testSelf(3, R10)
        let nested = asm.skipIf(.NotEqual)
        asm.mov(true, R10, Rsp)
        asm.alu(.Sub, true, R10, memOperand(contextMem(SizeAt)))
        asm.aluImm(.Sub, true, regOperand(R10), StackMargin)
        asm.store(3, contextMem(BaseAt), R10)
        asm.storeImm(2, contextMem(PendingAt), 0)
        asm.bind(nested)
        .emitStackLimit(Rsp)
        .moveVectors(savedFloats, vectorBytes, true)
        asm.store(3, contextMem(EntryAt), Rsp)
        let saves = cast(s32, Math.countOnes(savedInts) + (Math.countOnes(savedInts) & 1)) * 8
        .emitEnterCall(vectorBytes, saves)

        let leave = asm.size()
        asm.loadZero(3, Rsp, contextMem(EntryAt))
        .moveVectors(savedFloats, vectorBytes, false)
        asm.pop(R10)
        asm.store(3, contextMem(EntryAt), R10)
        .emitStackLimit(R10)
        if .isOpen
        {
            .emitRelease()
        }

        .emitRestore()

        var leaveThread = 0_u32
        if .isOpen
        {
            asm.bindFar(isOther)
            .emitThreadEntry(savedFloats, vectorBytes, saves)
            leaveThread = asm.size()
            .emitThreadExit(savedFloats, vectorBytes)
        }

        if .module.trapped != NoValue
        {
            // The function that stops does not go on: its registers are free.
            asm.need(64)
            .routines[cast(u8, Routine.Raise)] = asm.size()
            asm.mov(true, Rbx, .abi.intArgs[2])
            asm.aluImm(.And, true, regOperand(Rsp), -16)
            if .abi.shadow
            {
                asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
            }

            asm.callTo(.Function, .module.trapped)
            asm.mov(true, Rax, Rbx)
        }

        // The first trap is the one to report.
        .routines[cast(u8, Routine.Trap)] = asm.size()
        asm.compareImm(2, memOperand(contextMem(PendingAt)), 0)
        let known = asm.skipIf(.NotEqual)
        asm.store(2, contextMem(PendingAt), Rax)
        asm.bind(known)
        .routines[cast(u8, Routine.Unwind)] = asm.size()
        if resumption != 0
        {
            asm.bindFar(resumption)
        }

        let isAway = .isOpen ? .skipOtherThread(R10) : 0_u32
        asm.movImm(Rax, 0)
        asm.clearFloat(Xmm0)
        asm.byte(0xE9)
        asm.dword(leave - #wrap (asm.size() + 4))
        .emitForget(vectorBytes)
        if .split != null
        {
            .emitAwait()
        }

        if not .isOpen
        {
            return
        }

        asm.bindFar(isAway)
        .emitFindEntry()
        asm.movImm(Rax, 0)
        asm.clearFloat(Xmm0)
        asm.byte(0xE9)
        asm.dword(leaveThread - #wrap (asm.size() + 4))
    }

    // Passes the stack arguments again, the last one first, and calls the function in `rax`.
    mtd emitEnterCall(vectorBytes, saves: s32)
    {
        let asm = ref .asm
        asm.testSelf(2, R11)
        let noStack = asm.skipIf(.Equal)
        asm.mov(true, R10, Rsp)
        asm.op(0, 0xF6, 0, 0, regOperand(R11), 1)
        asm.byte(1)
        let isEven = asm.skipIf(.Equal)
        asm.push(Rax)
        asm.bind(isEven)
        let loop = asm.size()
        asm.rm(0, 0xFF, 0, 6, Mem{base: R10, index: R11, scale: 3, disp: vectorBytes + 8 + saves + 8 + cast(s32, .abi.shadow) - 8})
        asm.aluImm(.Sub, false, regOperand(R11), 1)
        asm.byte(0x75)
        asm.byte(cast #wrap(u8, loop - #wrap (asm.size() + 1)))
        asm.bind(noStack)
        if .abi.shadow
        {
            asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
        }

        asm.callOperand(regOperand(Rax))
    }

    // Gives back the registers of the host and returns to it.
    mtd emitRestore()
    {
        let asm       = ref .asm
        let savedInts = .abi.calleeSaved & 0xFFFF
        if Math.countOnes(savedInts) & 1
        {
            asm.pop(R10)
        }

        for i in 16
        {
            let reg = cast(u8, 15 - i)
            if savedInts & (1_u32 << reg)
            {
                asm.pop(reg)
            }
        }

        asm.ret()
    }

    mtd moveVectors(mask: u32, bytes: s32, isSave: bool)
    {
        if not mask
        {
            return
        }

        if isSave
        {
            .asm.aluImm(.Sub, true, regOperand(Rsp), bytes)
        }

        var disp = 0_s32
        for i in 16 where mask & (1_u32 << i)
        {
            let mem = Mem{base: Rsp, disp: disp}
            let reg = FirstXmm + cast(u8, i)
            if isSave
            {
                .asm.storeVector(mem, reg)
            }
            else
            {
                .asm.loadVector(reg, mem)
            }

            disp += 16
        }

        if not isSave
        {
            .asm.aluImm(.Add, true, regOperand(Rsp), bytes)
        }
    }

    // Writes the call of the trap function of native code, with the code, the position and the function
    // of the trap in the first three integer arguments.
    mtd emitNativeTrap()
    {
        let asm = ref .asm
        asm.need(64)
        .routines[cast(u8, Routine.Trap)] = asm.size()

        // It is called, and keeps the frame of the function that stops for whoever looks at the stack.
        asm.push(Rbp)
        .noteFrame(16, saved: Rbp)
        asm.mov(true, Rbp, Rsp)
        .noteFrame(16, base: Rbp)
        asm.aluImm(.And, true, regOperand(Rsp), -16)
        if .abi.shadow
        {
            asm.aluImm(.Sub, true, regOperand(Rsp), cast(s32, .abi.shadow))
        }

        if .module.trapped != NoValue
        {
            // This one can go elsewhere, and what comes next never returns.
            asm.mov(true, Rbx, .abi.intArgs[0])
            asm.mov(true, R12, .abi.intArgs[1])
            asm.mov(true, R13, .abi.intArgs[2])
            asm.callTo(.Function, .module.trapped)
            asm.mov(true, .abi.intArgs[0], Rbx)
            asm.mov(true, .abi.intArgs[1], R12)
            asm.mov(true, .abi.intArgs[2], R13)
        }

        asm.callTo(.Function, .trap)
        asm.undefined()
    }

    // Writes the routines that native functions share to work on many bytes. They use the registers that the
    // instruction gives to them, and no stack. Only the ones that the module can need are there.
    mtd emitByteRoutines()
    {
        func isMove(inst: *const IrInst)->bool => inst.imm > MaxInlineBytes and inst.imm <= MaxVectorBytes

        var isUsed: [8] bool
        for ref function in .module.functions
        {
            // Most programs use all of them in their first functions.
            if isUsed[cast(u8, Routine.Equal)] and
               isUsed[cast(u8, Routine.Copy)] and
               isUsed[cast(u8, Routine.Clear)]
            {
                break
            }

            for ref inst in function.code
            {
                switch inst.op
                {
                case .MemEqual: isUsed[cast(u8, Routine.Equal)] = true
                case .MemCopy:  isUsed[cast(u8, Routine.Copy)] = isUsed[cast(u8, Routine.Copy)] or isMove(inst)
                case .MemZero:  isUsed[cast(u8, Routine.Clear)] = isUsed[cast(u8, Routine.Clear)] or isMove(inst)
                default:        break
                }
            }
        }

        let asm = ref .asm
        asm.need(1024)
        for routine in [Routine.Equal, .Copy, .Clear] where isUsed[cast(u8, routine)]
        {
            asm.alignCode()
            .routines[cast(u8, routine)] = asm.size()
            if routine == .Equal
            {
                .emitEqualBytes()
            }
            else
            {
                .emitMoveBytes(routine == .Copy)
            }

            asm.ret()
        }
    }

    // Writes the entry of the function for the host, which ends where the body starts.
    mtd emitStub()
    {
        if .isNative
        {
            .alignFunction()
            return
        }

        let function = ref .module.functions[.function]
        let abi      = .ownAbi()
        var cursor: ArgumentCursor
        for i in function.paramCount
        {
            discard cursor.next(ref abi, function.values[i])
        }

        // The bytes that the caller reserves are below its arguments.
        let isOther = cursor.stack != 0 and abi.kind != .abi.kind
        cursor.stack += isOther ? abi.shadow / 8 : 0

        .alignFunction()

        // lea rax, [body]; mov r11d, count; jmp Enter
        .asm.byte(0x48)
        .asm.byte(0x8D)
        .asm.byte(0x05)
        .asm.dword(StubSize - 7)
        .asm.byte(0x41)
        .asm.byte(0xBB)
        .asm.dword(cursor.stack)
        .asm.jumpTo(.Label, cast(u8, Routine.Enter))
    }
}

// Function frame.
private impl Emitter
{
    mtd emitBody()
    {
        .jumpsFit = true
        .nextFar  = 0
        .tested   = {}
        .arrivals.clear()
        .jumps.clear()
        .cold.clear()
        .tableUses.clear()
        .labels.clear()
        .labels.resize(.body.blocks.count)
        .labels.fill(NoLabel)
        .epilogue = NoLabel
        .layFrame()
        .findEndings()
        .atBody = false
        if .isNative
        {
            .notePrologue()
        }

        .emitPrologue()
        .atBody = true

        for i in cast(u32, .body.blocks.count) where not .isLeftOut(i) and not .isWrittenLate(i)
        {
            .emitBlock(i)
        }

        for i in cast(u32, .isLate.count) where .isLate[i] and not .isLeftOut(i)
        {
            .emitBlock(i)
        }

        .enterRegion(NoValue)
        .emitCold()
        .asm.frameReg = NoReg
        .emitTables()
        .bindJumps()
    }

    mtd emitBlock(index: u32)
    {
        let block = .body.blocks[index]
        .block     = index
        .codeBlock = index
        if block.isAligned
        {
            .asm.alignLoop(block.isShort ? 32 : 16)
        }

        .labels[index] = .asm.size()
        .zeroEnd       = 0
        .equalValue    = NoValue
        .carryEnd      = 0
        .heldEnd       = 0
        .lowDone       = NoValue
        .enterRegion(index)
        .moveLocals(index, false)
        for k in block.first until block.end
        {
            .noteLine(.body.insts[k].position)
            if k == block.end - 1
            {
                .moveLocals(index, true)
            }

            .emitInst(ref .body.insts[k], k)
        }
    }

    // Gives the values the places that they have in `block`.
    mtd enterRegion(block: u32)
    {
        if .allocator.regions.isEmpty() or block >= .regionFirst and block <= .regionLast
        {
            return
        }

        // Go back to the places outside the loops.
        for i in .regionSlots.count
        {
            .allocator.places[.allocator.locals[.regionLocal + i].value] = .regionSlots[i]
        }

        .regionSlots.clear()
        .regionFirst = 1
        .regionLast  = 0
        var low  = 0_u64
        var high = .allocator.regions.count
        while low < high
        {
            let middle = (low + high) / 2
            if .allocator.regions[middle].last < block
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low == .allocator.regions.count or block < .allocator.regions[low].first
        {
            return
        }

        let region = .allocator.regions[low]
        .regionFirst = region.first
        .regionLast  = region.last
        .regionLocal = region.firstLocal
        for i in region.localCount
        {
            let local = .allocator.locals[region.firstLocal + i]
            .regionSlots.add(.allocator.places[local.value])
            .allocator.places[local.value] = local.reg
        }
    }

    // Tells whether the block has values to write back on its way to `target`.
    mtd const hasExits(target: u32)->bool
    {
        if .allocator.leavings.isEmpty()
        {
            return false
        }

        let first = .allocator.leavingOf[.codeBlock]
        return first != NoValue and .allocator.leavings[first].target == target
    }

    // Writes back the values that change in the loop, on the way to `target`.
    mtd storeExits(target: u32)
    {
        if not .hasExits(target)
        {
            return
        }

        var at = .allocator.leavingOf[.codeBlock]
        while at != NoValue
        {
            let exit = .allocator.leavings[at]
            at = exit.next
            for i in .regionSlots.count where .allocator.locals[.regionLocal + i].value == exit.value
            {
                .asm.need(MaxInstruction)
                .allocator.places[exit.value] = .regionSlots[i]
                .storePlace(exit.value, exit.reg)
                .allocator.places[exit.value] = exit.reg
            }
        }
    }

    // Moves the values that have a register in a loop, before the end of `block` or at its start.
    mtd moveLocals(block: u32, isLoad: bool)
    {
        if .allocator.transfers.isEmpty()
        {
            return
        }

        var at = .allocator.transferOf[block]
        while at != NoValue
        {
            let transfer = .allocator.transfers[at]
            at = transfer.next
            if transfer.isLoad != isLoad
            {
                continue
            }

            .asm.need(MaxInstruction)
            if isLoad
            {
                let place = .allocator.places[transfer.value]
                .loadOperand(transfer.reg, memOperand(.homeOf(place)), .typeOf(transfer.value))
            }
            else
            {
                .storePlace(transfer.value, transfer.reg)
            }
        }
    }

    // Writes the values that call `at` destroys to the stack before it, or reads them back after it.
    mtd moveSaved(at: u32, isLoad: bool)
    {
        if .allocator.moves.isEmpty()
        {
            return
        }

        var index = .allocator.moveAt[at]
        while index != NoValue
        {
            let move = .allocator.moves[index]
            index = move.next
            if not (isLoad ? move.isLoad : move.isStore)
            {
                continue
            }

            let saved = .allocator.saved[move.saved]
            let home  = .homeOf(saved.home)
            .asm.need(MaxInstruction)
            if isLoad
            {
                .loadOperand(saved.reg, memOperand(home), saved.type)
            }
            else if saved.type >= .V128
            {
                .storeVector(saved.type, home, saved.reg)
            }
            else if isXmm(saved.reg)
            {
                .asm.storeFloat(saved.type == .F64, home, saved.reg)
            }
            else
            {
                .asm.store(3, home, saved.reg)
            }
        }
    }

    // Chooses what the stack frame holds, from the stack pointer up: the stack arguments of the
    // calls, the spilled values, the stack slots and the saved vector registers.
    mtd layFrame()
    {
        let function    = ref .module.functions[.function]
        var stack       = 0_u32
        var hasRoutines = false
        .hasCalls = false
        for ref inst in .body.insts where .callsRoutine(inst)
        {
            hasRoutines = true
        }

        for ref inst in .body.insts where (inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect) and inst.form != .Last
        {
            var cursor: ArgumentCursor
            cursor.start(.calledBy(inst))
            .hasCalls = true
            let isWindows = .isWindowsCall(inst)
            let abi       = isWindows ? abiOf(.Windows) : .abi
            for i in cast(u32, inst.imm) - (isWindows ? 1 : 0)
            {
                discard cursor.next(ref abi, .typeOf(.body.arguments[inst.b + i]))
            }

            stack = Math.max(stack, abi.shadow / 8 + cursor.stack)
        }

        var size = .hasCalls ? cast(s32, stack * 8) : 0
        .spillBase = size
        size       += cast(s32, .allocator.spillCount) * 8

        var align = .hasCalls ? 16_s32 : 8
        .slots.clear()
        .slots.resize(function.slots.count)
        for it in .slotUses
        {
            align = Math.max(align, cast(s32, function.slots[it.slot].align))
        }

        size = .placeSlots(size)
        let own = .ownAbi()
        .saved = .allocator.used & .abi.calleeSaved | own.calleeSaved & .abi.callerSaved
        .chooseFrameReg()
        size = (size + 7) & ~7_s32
        if .abi.kind == .Windows and .saved >> 16 != 0
        {
            // The descriptions of the frames count these places in blocks of 16 bytes.
            align = Math.max(align, 16)
            size  = (size + 15) & ~15_s32
        }

        // One loop at a time uses them.
        var homes = 0_u32
        for loop in .body.vectorLoops
        {
            homes = Math.max(homes, loop.homes)
        }

        .homeBase = size
        size      += cast(s32, homes) * VectorBytes

        .saveBase = size
        size      += cast(s32, Math.countOnes(.saved >> 16)) * 16

        // The return address and the saved registers are above the frame.
        let above = 8 + cast(s32, Math.countOnes(.saved & 0xFFFF)) * 8
        if align >= 16 and (size + above) & 15
        {
            size += 8
        }

        // A function that calls nothing, not even a routine, can use the 128 bytes below the stack pointer on System V.
        .frame = size
        .moved = size and (.hasCalls or hasRoutines or .abi.kind == .Windows or size > 128)
        if not .moved
        {
            .spillBase -= size
            .homeBase  -= size
            .saveBase  -= size
            for i in .slots.count
            {
                .slots[i] -= size
            }
        }

        .incoming = (.moved ? size : 0) + above + cast(s32, own.shadow)
    }

    // Gives the stack slots their offsets, from `first` up. Returns the end of the last one.
    mtd placeSlots(first: s32)->s32
    {
        let function = ref .module.functions[.function]
        var size     = first
        .slots.clear()
        .slots.resize(function.slots.count)
        for it in .slotUses
        {
            let slot   = ref function.slots[it.slot]
            let wanted = cast(s32, Math.max(slot.align, 1_u32))
            size = (size + wanted - 1) & ~(wanted - 1)
            .slots[it.slot] = size
            size += cast(s32, slot.size)
        }

        return size
    }

    // Tells whether the code uses the far places of the frame enough to give up a register for them.
    mtd needsFrameReg()->bool
    {
        const MinUses   = 12_u32
        const FirstSlot = 64_s32     // What usually comes before the slots
        if .slotUses.isEmpty() or .placeSlots(FirstSlot) <= 256
        {
            return false
        }

        .countFrameUses()
        return .bestFrameBias()[1] >= MinUses
    }

    // Takes a register that nothing else uses to reach more places of the frame with short instructions.
    mtd chooseFrameReg()
    {
        // Saving it, writing it and describing it takes about as much as five of these uses save.
        const MinUses = 6_u32
        .frameReg = NoReg
        let used = .saved & (1_u32 << Rbp) ? Rbx : Rbp
        if (.saved | .body.held) & (1_u32 << used)
        {
            return
        }

        .countFrameUses()
        for place, value in .allocator.places where place != NoPlace and place >= SpillBase and place < LoadedBase
        {
            let info = ref .body.values[value]
            .countFrameUse(.spillBase + cast(s64, place - SpillBase) * 8, info.uses + info.defs)
        }

        let best = .bestFrameBias()
        if best[1] >= MinUses
        {
            .frameReg  = used
            .frameBias = cast(s32, best[0])
            .saved     |= 1_u32 << used
        }
    }

    // Counts the uses of each word of the frame that is too far for a short displacement.
    mtd countFrameUses()
    {
        Memory.clear(ref .frameUses, #sizeof(.frameUses))
        for ref inst in .body.insts where inst.op != .Nop
        {
            if inst.op == .MemCopy
            {
                .countPlace(inst.a)
                .countPlace(inst.c)
            }
            else if usesAddress(inst)
            {
                .countPlace(inst.c)
            }
        }
    }

    mtd countPlace(index: u32)
    {
        if index < .body.addresses.count
        {
            let address = ref .body.addresses[index]
            if address.kind == .Slot
            {
                .countFrameUse(.slots[address.base] + address.disp, 1)
            }
        }
    }

    mtd countFrameUse(offset: s64, count: u32)
    {
        let word = (offset - 128) / 8
        if offset >= 128 and word < cast(s64, FrameWords)
        {
            .frameUses[word] += count
        }
    }

    // Returns the best distance from the stack pointer to the frame register, and the uses that it makes shorter.
    mtd const bestFrameBias()->[2] u32
    {
        const Reach = 32_u32     // Words that a displacement of one byte reaches
        var best: [2] u32
        var uses = 0_u32
        for i in FrameWords
        {
            uses += .frameUses[i]
            uses -= i >= Reach ? .frameUses[i - Reach] : 0
            if uses > best[1]
            {
                let first = i >= Reach ? i - Reach + 1 : 0
                best = [first * 8 + 256, uses]
            }
        }

        return best
    }

    // Lists the stack slots that the code uses, the ones with the most uses for their size first: the first offsets of
    // the frame are short.
    mtd orderSlots(function: *const IrFunction)
    {
        .slotUses.clear()
        if function.slots.isEmpty()
        {
            return
        }

        .slotUses.resize(function.slots.count)
        for ref it, i in .slotUses
        {
            deref it = {cast(u32, i), Math.max(function.slots[i].size, 1_u32), 0, false}
        }

        for ref it in .body.addresses where it.kind == .Slot
        {
            .slotUses[it.base].isUsed = true
        }

        // A debugger reads them too.
        for ref it in function.shown
        {
            .slotUses[it.slot].isUsed = true
        }

        for ref inst in .body.insts where inst.op != .Nop
        {
            if inst.op == .MemCopy
            {
                .countSlot(inst.a)
                .countSlot(inst.c)
            }
            else if usesAddress(inst)
            {
                .countSlot(inst.c)
            }
        }

        var kept = 0_u64
        for i in .slotUses.count where .slotUses[i].isUsed
        {
            .slotUses[kept] = .slotUses[i]
            kept += 1
        }

        .slotUses.resize(kept)
        .slotUses.sort(func(a, b)->s32
        {
            let left  = cast(u64, a.count) * b.size
            let right = cast(u64, b.count) * a.size
            return left != right ? right <=> left : a.slot <=> b.slot
        })
    }

    mtd countSlot(address: u32)
    {
        if address < .body.addresses.count and .body.addresses[address].kind == .Slot
        {
            .slotUses[.body.addresses[address].base].count += 1
        }
    }

    // Returns whether a routine does the work of an instruction.
    mtd const callsRoutine(inst: *const Inst)->bool
    {
        if not .isNative
        {
            return false
        }

        switch inst.op
        {
        case .MemEqual: return not (inst.flags & .ImmB)
        case .MemCopy, .MemZero: return inst.imm > MaxInlineBytes and inst.imm <= MaxVectorBytes
        default:        return false
        }
    }

    // Returns the convention that the callers of the function follow, which its own calls can differ from.
    mtd const ownAbi()->Abi => .module.functions[.function].isWindows ? abiOf(.Windows) : .abi

    mtd emitPrologue()
    {
        const PageSize = 4096_s32

        let asm = ref .asm
        asm.need(512)
        if .checkStack and (.hasCalls or .frame >= PageSize)
        {
            let limit = memOperand(contextMem(cast(s32, #offsetof(Context.stackLimit))))
            if .frame >= PageSize
            {
                asm.lea(true, R11, Mem{base: Rsp, disp: -.frame})
                asm.alu(.Cmp, true, R11, limit)
            }
            else
            {
                asm.alu(.Cmp, true, Rsp, limit)
            }

            .stopIf(.Below, .StackOverflow, 0, 0)
        }

        var offset = 8_s32
        for i in 16 where .saved & (1_u32 << i)
        {
            asm.push(cast(u8, i))
            offset += 8
            .noteFrame(offset, saved: cast(u8, i))
        }

        if .moved
        {
            // Touch each page in order: the system only grows the stack one page at a time.
            if .frame >= PageSize and .abi.kind == .Windows
            {
                // Windows describes a frame by a single move of the stack pointer, which comes after.
                asm.mov(true, R10, Rsp)
                asm.lea(true, R11, Mem{base: Rsp, disp: -(.frame & ~(PageSize - 1))})
                let loop = asm.size()
                asm.aluImm(.Sub, true, regOperand(R10), PageSize)
                asm.rm(0, 0x85, 0, R10, Mem{base: R10})
                asm.alu(.Cmp, true, R10, regOperand(R11))
                asm.byte(0x75)
                asm.byte(cast #wrap(u8, loop - #wrap (asm.size() + 1)))
            }
            else if .frame >= PageSize
            {
                asm.lea(true, R11, Mem{base: Rsp, disp: -(.frame & ~(PageSize - 1))})
                offset += .frame & ~(PageSize - 1)
                .noteFrame(offset, base: R11)
                let loop = asm.size()
                asm.aluImm(.Sub, true, regOperand(Rsp), PageSize)
                asm.rm(0, 0x85, 0, Rsp, Mem{base: Rsp})
                asm.alu(.Cmp, true, Rsp, regOperand(R11))
                asm.byte(0x75)
                asm.byte(cast #wrap(u8, loop - #wrap (asm.size() + 1)))
                .noteFrame(offset)
            }

            let rest = .frame >= PageSize and .abi.kind != .Windows ? .frame & (PageSize - 1) : .frame
            if rest
            {
                asm.aluImm(.Sub, true, regOperand(Rsp), rest)
                .noteFrame(offset + rest)
            }
        }

        if .frameReg != NoReg
        {
            asm.lea(true, .frameReg, Mem{base: Rsp, disp: .frameBias})
            asm.frameReg  = .frameReg
            asm.frameBias = .frameBias
        }

        .moveSavedVectors(true)
        .receiveParameters()
    }

    // Leaves the function. A second return goes back to what the first one wrote when a jump is shorter: the instructions
    // and their unwind rows are there once. One that comes without a call writes a few of them again, since the jump would
    // cost as much as they do. With `next`, it goes to this function instead.
    mtd emitEpilogue(next = NoValue)
    {
        const MinSharedSteps = 3_u32     // Registers and frame to give back
        const MinLongSteps   = 6_u32     // The same, when the return comes without a call
        const MinOwnCost     = 1_f32 / 16

        let steps = Math.countOnes(.saved) + (.moved ? 1_u32 : 0)
        if next == NoValue and
           .epilogue != NoLabel and
           steps >= MinSharedSteps and
           .allocator.costOf(.block) < MinOwnCost and
           (steps >= MinLongSteps or .body.hasCall(.block, .block))
        {
            .asm.jumpBack(.epilogue)
            return
        }

        .asm.frameReg = NoReg
        .epilogue     = next == NoValue ? .asm.size() : .epilogue
        .moveSavedVectors(false)
        var offset = 8 + cast(s32, Math.countOnes(.saved & 0xFFFF)) * 8
        let inside = offset + (.moved ? .frame : 0)
        if .moved
        {
            .asm.aluImm(.Add, true, regOperand(Rsp), .frame)
            .noteFrame(offset)
        }

        for i in 16
        {
            let reg = cast(u8, 15 - i)
            if .saved & (1_u32 << reg)
            {
                .asm.pop(reg)
                offset -= 8
                .noteFrame(offset)
            }
        }

        if next == NoValue
        {
            .asm.ret()
        }
        else
        {
            .asm.jumpTo(.Function, next)
        }

        if steps
        {
            .noteFrame(inside)
        }

        .asm.frameReg = .frameReg
        if next == NoValue and steps >= MinSharedSteps
        {
            .leaveFromReturns()
        }
    }

    // Records where the return address is from here on: `offset` bytes above `base`. `saved` is the
    // register that was just pushed, if any. A vector register was rather copied `offset` bytes above `base`.
    mtd noteFrame(offset: s32, saved = NoReg, base = Rsp)
    {
        // Windows wants to know them for the code in memory too.
        if .isNative or .abi.kind == .Windows
        {
            .map.addFrame(Native.FrameRow{.asm.size(), offset, base, saved})
        }
    }

    // Records that the next instructions come from byte `position` of the sources. Zero stands for what
    // the front end added, which goes with the instructions before it.
    mtd noteLine(position: u32)
    {
        if .hasPlaces and position
        {
            .map.addLine(Native.LineRow{.asm.size(), position, .atBody})
            .atBody = false
        }
    }

    // Gives the prologue the position of the first instruction that has one.
    mtd notePrologue()
    {
        for ref inst in .body.insts where inst.position and inst.position != NoValue
        {
            .noteLine(inst.position)
            return
        }

        .noteLine(NoValue)
    }

    mtd moveSavedVectors(isSave: bool)
    {
        var disp = .saveBase
        for i in 16 where .saved & (0x10000_u32 << i)
        {
            let mem = Mem{base: Rsp, disp: disp}
            let reg = FirstXmm + cast(u8, i)
            if isSave
            {
                .asm.storeVector(mem, reg)
                if .abi.kind == .Windows
                {
                    .noteFrame(disp, saved: reg)
                }
            }
            else
            {
                .asm.loadVector(reg, mem)
            }

            disp += 16
        }
    }

    // Moves the parameters from where the caller left them to where they live.
    mtd receiveParameters()
    {
        let function = ref .module.functions[.function]
        let abi      = .ownAbi()
        var cursor: ArgumentCursor
        var moves:  MoveList
        cursor.start(function)
        .asm.need(64 * MaxInstruction + function.paramCount * 2 * MaxInstruction)
        for i in function.paramCount
        {
            let type  = function.values[i]
            let reg   = cursor.next(ref abi, type)
            let place = .allocator.places[i]
            if reg == NoReg or place == NoPlace or not .allocator.isLiveAtEntry(i)
            {
                continue
            }

            if place < 32
            {
                addMove(ref moves, reg, cast(u8, place))
            }
            else
            {
                .storePlace(i, reg)
            }
        }

        .moveAll(ref moves)

        cursor.start(function)
        for i in function.paramCount
        {
            let type  = function.values[i]
            let reg   = cursor.next(ref abi, type)
            let place = .allocator.places[i]
            if reg == NoReg and place < 32 and .allocator.isLiveAtEntry(i)
            {
                let mem = Mem{base: Rsp, disp: .incoming + (cast(s32, cursor.stack) - 1) * 8}
                .loadOperand(cast(u8, place), memOperand(mem), type)
            }
        }
    }

    func addMove(moves: *MoveList, from, dst: Reg)
    {
        if from != dst
        {
            moves.from[moves.count] = from
            moves.dst[moves.count]  = dst
            moves.count += 1
        }
    }

    // Does all the moves as if at once, through a scratch register when they form a cycle.
    mtd moveAll(moves: *MoveList)
    {
        while moves.count
        {
            var sources = 0_u32
            for i in moves.count
            {
                sources |= 1_u32 << moves.from[i]
            }

            var hasMoved = false
            var i        = 0_u32
            while i < moves.count
            {
                let dst = moves.dst[i]
                if sources & (1_u32 << dst)
                {
                    i += 1
                    continue
                }

                .moveReg(dst, moves.from[i])
                moves.count   -= 1
                moves.from[i] = moves.from[moves.count]
                moves.dst[i]  = moves.dst[moves.count]
                hasMoved      = true
            }

            // Every destination is still to be read: set one aside.
            if not hasMoved and moves.count
            {
                let dst     = moves.dst[0]
                let scratch = isXmm(dst) ? .abi.floatScratch : R10
                .moveReg(scratch, dst)
                for k in moves.count where moves.from[k] == dst
                {
                    moves.from[k] = scratch
                }
            }
        }
    }

    mtd moveReg(dst, src: Reg)
    {
        if isXmm(dst)
        {
            .asm.movFloat(true, dst, regOperand(src))
        }
        else
        {
            .asm.mov(true, dst, src)
        }
    }

    // Records that the program stops when `cond` holds.
    mtd stopIf(cond: Cond, reason: StopReason, code: u8, position: u32)
    {
        .asm.byte(0x0F)
        .asm.byte(0x80 | cast(u8, cond))
        .asm.dword(0)
        .cold.add(ColdJump{.asm.size(), .addSite(reason, code, position)})
    }

    mtd addSite(reason: StopReason, code: u8, position: u32)->u32
    {
        .sites.add(TrapSite{reason, code, .function, position})
        return cast(u32, .sites.count)
    }

    mtd emitCold()
    {
        .asm.need(.cold.count * 32 + 64)
        for jump in .cold
        {
            .patch(jump.end, .asm.size())
            if .isOpen and .sites[jump.site - 1].reason == .StackOverflow
            {
                .emitThreadTest(jump.end)
            }

            .noteLine(.sites[jump.site - 1].position)
            .emitStop(jump.site)
        }
    }

    // Writes the distance from each table to its targets, after the code of the function.
    mtd emitTables()
    {
        .tableAt.clear()
        for table in .body.tables
        {
            .asm.need(table.entryCount * 4 + 4)
            while .asm.size() & 3
            {
                .asm.byte(0xCC)
            }

            let start = .asm.size()
            .tableAt.add(start)
            for k in table.entryCount
            {
                let target = .labels[.body.tableEntries[table.firstEntry + k]]
                Swag.assert(target != NoLabel)
                if .asm.isFixed
                {
                    .asm.fixups.add(Fixup{.asm.size(), 0, 0, .FixedCode})
                }

                .asm.dword(.asm.isFixed ? target : target - #wrap start)
            }
        }

        for use in .tableUses
        {
            .patch(use.end, .tableAt[use.table] + #wrap (.asm.isFixed ? use.end : 0))
        }
    }

    // Puts the number of a trap site in `target`. The parts of a module count from their own first site.
    mtd loadSite(target: Reg, site: u32)
    {
        .asm.movImm(target, site)
        if .isPart
        {
            .asm.fixups.add(Fixup{.asm.size() - 4, 0, 0, .Site})
        }
    }

    // Stops the program at trap site `site`, counted from one.
    mtd emitStop(site: u32)
    {
        let from = ref .sites[site - 1]
        if not .isNative and (.module.trapped == NoValue or from.reason == .StackOverflow)
        {
            .loadSite(Rax, site)
            .asm.jumpTo(.Label, cast(u8, Routine.Trap))
            return
        }

        .asm.movImm(.abi.intArgs[0], from.code)
        .asm.movImm(.abi.intArgs[1], from.position)
        if .isNative
        {
            .asm.movImm(.abi.intArgs[2], from.function)
            if .isPart and from.function != 0
            {
                .asm.fixups.add(Fixup{.asm.size() - 4, 0, 0, .Caller})
            }
        }
        else
        {
            .loadSite(.abi.intArgs[2], site)
        }

        if not .isNative
        {
            .asm.jumpTo(.Label, cast(u8, Routine.Raise))
        }
        else if .trap == NoValue
        {
            .asm.undefined()
        }
        else
        {
            .asm.callTo(.Label, cast(u8, Routine.Trap))
        }
    }

    // Makes the 32-bit displacement that ends at `end` reach `target`.
    mtd patch(end, target: u32)
    {
        deref cast(*u32, .asm.code.storage() + end - 4) = target - #wrap end
    }

    mtd bindJumps()
    {
        for jump, i in .jumps
        {
            let target = .labels[jump.block]
            Swag.assert(target != NoLabel)
            if not jump.isShort
            {
                .patch(jump.end, target)
            }
            else if target - jump.end > 127
            {
                .jumpsFit = false
                .farJumps.add(cast(u32, i))
            }
            else
            {
                .asm.code.storage()[jump.end - 1] = cast(u8, target - jump.end)
            }
        }

        if not .jumpsFit
        {
            .farJumps.sort()
        }
    }
}

// Operands.
private impl Emitter
{
    #[Swag.Inline]
    mtd const typeOf(value: u32)->IrType => .body.values[value].type

    // Returns the register of `value`, or `NoReg` when it is in memory or recomputed.
    #[Swag.Inline]
    mtd const regOf(value: u32)->Reg
    {
        let place = .allocator.places[value]
        return place < 32 ? cast(u8, place) : NoReg
    }

    mtd homeOf(place: Place)->Mem
    {
        if place >= LoadedBase and place < IncomingBase
        {
            return .addressOf(place - LoadedBase)
        }

        if place >= IncomingBase
        {
            return Mem{base: Rsp, disp: .incoming + cast(s32, place - IncomingBase) * 8}
        }

        return Mem{base: Rsp, disp: .spillBase + cast(s32, place - SpillBase) * 8}
    }

    // Returns where `value` is. A recomputed value is put in `scratch`, or read from the pool.
    mtd source(value: u32, scratch: Reg)->Operand
    {
        if .body.values[value].remat
        {
            let inst = .body.definition(value)
            if isInXmm(inst.type) and inst.op == .Const
            {
                return memOperand(.poolOf(inst.type, inst.imm))
            }

            .recompute(scratch, value)
            return regOperand(scratch)
        }

        let place = .allocator.places[value]
        return place < 32 ? regOperand(cast(u8, place)) : memOperand(.homeOf(place))
    }

    // Returns `operand`, where `value` is, or the scratch register that still holds it when it just went to the stack.
    //
    // Reading it back would wait for the memory. No instruction may come between this call and the use of the result.
    mtd const kept(operand: Operand, value: u32)->Operand
    {
        let isKept = operand.reg == NoReg and .heldEnd == .asm.size() and .heldValue == value
        return isKept ? regOperand(.heldReg) : operand
    }

    // Puts a recomputed value in `dst`, leaving the flags alone.
    mtd recompute(dst: Reg, value: u32)
    {
        let inst = .body.definition(value)
        switch inst.op
        {
        case .Const:       .loadConst(dst, inst.type, inst.imm)
        case .SlotAddress: .asm.lea(true, dst, .addressOf(inst.c))
        case .FuncAddress: .asm.lea(true, dst, Mem{fix: .Stub, target: inst.a})
        case .HostAddress: .asm.loadZero(3, dst, .hostMem(inst.a))
        default:           break
        }
    }

    mtd loadConst(dst: Reg, type: IrType, bits: u64)
    {
        if not isInXmm(type)
        {
            .asm.movImm(dst, bits, true)
        }
        else if type >= .V128
        {
            if bits
            {
                .moveVector(type, dst, memOperand(.poolOf(type, bits)))
            }
            else
            {
                .clearVector(dst)
            }
        }
        else if bits
        {
            .asm.movFloat(type == .F64, dst, memOperand(.poolMem(bits)))
        }
        else
        {
            .asm.clearFloat(dst)
        }
    }

    // Returns the place that holds the address of a host function.
    mtd hostMem(index: u32)->Mem
    {
        return Mem{fix: .Host, target: index}
    }

    // Returns the place of a constant in the pool.
    mtd poolMem(bits: u64)->Mem => .isPart ? .request({[bits, 0, 0, 0], 1}) : Mem{fix: .Pool, disp: .poolOffset(bits)}

    // Returns the place of a constant for a vector register.
    mtd poolOf(type: IrType, bits: u64)->Mem
    {
        return type >= .V128 ? .poolVector([bits, bits, bits, bits]) : .poolMem(bits)
    }

    // Returns the place of 32 bytes that go together.
    mtd poolVector(parts: [4] u64)->Mem => .isPart ? .request({parts, 4}) : Mem{fix: .Pool, disp: .poolOffset(parts)}

    // Lists a constant, and returns the place that stands for it until the parts are joined.
    mtd request(item: PoolRequest)->Mem
    {
        .requests.add(item)
        return Mem{fix: .Pool, disp: cast(s32, .requests.count * RequestSize)}
    }

    // Moves an operand to a register, over the width of `type`.
    mtd loadOperand(dst: Reg, operand: Operand, type: IrType)
    {
        if type >= .V128
        {
            .moveVector(type, dst, operand)
        }
        else if isXmm(dst)
        {
            .asm.movFloat(type == .F64, dst, operand)
        }
        else if operand.reg == NoReg
        {
            .asm.loadZero(type == .I64 ? 3 : 2, dst, operand.mem)
        }
        else if operand.reg != dst
        {
            .asm.mov(type == .I64, dst, operand.reg)
        }
    }

    // Puts `value` in `dst`, leaving the flags alone.
    mtd load(dst: Reg, value: u32)
    {
        if .body.values[value].remat
        {
            .recompute(dst, value)
        }
        else if .heldEnd == .asm.size() and .heldValue == value and isXmm(.heldReg) == isXmm(dst)
        {
            // Reading back what the last instruction wrote waits for the memory.
            .moveReg2(dst, .heldReg, .typeOf(value))
        }
        else
        {
            .loadOperand(dst, .source(value, dst), .typeOf(value))
        }
    }

    // Puts `src` where `value` lives.
    mtd storePlace(value: u32, src: Reg)
    {
        let place = .allocator.places[value]
        if place == NoPlace
        {
            return
        }

        if place < 32
        {
            .moveReg2(cast(u8, place), src, .typeOf(value))
        }
        else if .typeOf(value) >= .V128
        {
            .storeVector(.typeOf(value), .homeOf(place), src)
        }
        else if isXmm(src)
        {
            .asm.storeFloat(.typeOf(value) == .F64, .homeOf(place), src)
        }
        else
        {
            .asm.store(.typeOf(value) == .I64 or .allocator.isWidened(value) ? 3 : 2, .homeOf(place), src)
        }

        if place >= 32
        {
            .heldValue = value
            .heldReg   = src
            .heldEnd   = .asm.size()
        }
    }

    mtd moveReg2(dst, src: Reg, type: IrType)
    {
        if dst != src
        {
            .loadOperand(dst, regOperand(src), type)
        }
    }

    // Tells whether the address `disp` bytes after the start of the module data can be in an instruction with an index:
    // it must fit there.
    mtd isInModule(disp: s64)->bool
    {
        const LowestCode = 0x1_0000_s64
        if not .asm.isFixed or disp < -LowestCode
        {
            return false
        }

        let result = disp <= cast(s64, .module.data.count)
        if result
        {
            .dataReach.farthest = Math.max(.dataReach.farthest, disp)
        }
        else
        {
            .dataReach.nearest = Math.min(.dataReach.nearest, disp)
        }

        return result
    }

    // Returns the memory operand for an address of the body.
    //
    // It may need r11, and r10 too when [[needsBothScratch]] says so. The result only holds r10 when `isLast`
    // tells that nothing else needs it.
    mtd addressOf(index: u32, isLast = false)->Mem
    {
        let address = ref .body.addresses[index]
        var mem: Mem
        if not fits32(address.disp)
        {
            // Only a plain value has such an offset.
            .asm.movImm(R11, cast #bit(u64, address.disp), true)
            .asm.alu(.Add, true, R11, .source(address.base, R10))
            return Mem{base: R11}
        }

        mem.disp = cast(s32, address.disp)
        switch address.kind
        {
        case .Slot:
            mem.base = Rsp
            mem.disp += .slots[address.base]

        case .Data:
            mem.fix = .Data
            if address.index != NoValue and not .isInModule(address.disp)
            {
                .asm.lea(true, R11, mem)
                mem = Mem{base: R11}
            }

        case .Value:
            mem.base = .regOf(address.base)
            if mem.base == NoReg
            {
                .load(R11, address.base)
                mem.base = R11
            }
        }

        if address.index == NoValue
        {
            return mem
        }

        let isBase = mem.fix == .Data and not address.scale     // No register holds a base then
        let held   = .regOf(address.index)
        if isBase
        {
            mem.base = held
            if held == NoReg
            {
                .load(R11, address.index)
                mem.base = R11
            }

            return mem
        }

        mem.scale = address.scale
        mem.index = held
        if mem.index != NoReg
        {
            return mem
        }

        if mem.base != R11
        {
            .load(R11, address.index)
            mem.index = R11
            return mem
        }

        .load(R10, address.index)
        mem.index = R10
        if isLast
        {
            return mem
        }

        .asm.lea(true, R11, mem)
        return Mem{base: R11}
    }

    // Returns whether [[addressOf]] also destroys r10.
    mtd const needsBothScratch(index: u32)->bool
    {
        let address = ref .body.addresses[index]
        if not fits32(address.disp)
        {
            return true
        }

        return address.index != NoValue and
               .regOf(address.index) == NoReg and
               (address.kind == .Data or (address.kind == .Value and .regOf(address.base) == NoReg))
    }

    func reads(operand: Operand, reg: Reg)->bool
    {
        return operand.reg == reg or (operand.reg == NoReg and (operand.mem.base == reg or operand.mem.index == reg))
    }
}

// Instructions.
private impl Emitter
{
    // Writes `inst`, and keeps track of what the zero flag tells.
    mtd emitInst(inst: *const Inst, at: u32)
    {
        let isKnown  = .zeroEnd == .asm.size()
        let hasCarry = .carryEnd == .asm.size()
        .isSum   = false
        .current = at
        .writeInst(inst, at)
        if .isSum
        {
            .carryAt  = at
            .carryEnd = .asm.size()
        }
        else if hasCarry and .carryEnd != .asm.size() and .body.keepsFlags(inst)
        {
            // What it was computed from must stay too.
            let sum    = ref .body.insts[.carryAt]
            let isLost = inst.dst != NoValue and (inst.dst == sum.dst or inst.dst == sum.a or inst.dst == sum.b)
            .carryEnd = isLost ? 0_u32 : .asm.size()
        }

        if isKnown and .zeroEnd != .asm.size() and (.body.keepsFlags(inst) or .isLea(inst))
        {
            let isLost = inst.dst != NoValue and .allocator.places[inst.dst] == .zeroReg
            .zeroEnd = isLost ? 0_u32 : .asm.size()
        }
    }

    // Returns whether the flags tell what `inst` compares: a sum with one of its terms, or the terms of a difference.
    mtd const isCarryTest(inst: *const Inst)->bool
    {
        return .carryEnd == .asm.size() and .carryEnd != 0 and .testsCarry(inst, ref .body.insts[.carryAt])
    }

    mtd const testsCarry(inst, sum: *const Inst)->bool
    {
        if inst.op != .LtU or
           inst.form != .None or
           inst.type != sum.type or
           inst.flags & (.MemA | .MemB)
        {
            return false
        }

        // An exchanged comparison has the smaller side in `b`.
        let isSwapped = inst.flags & .Swapped != .Zero
        if inst.flags & .ImmB
        {
            return not isSwapped and
                   sum.op == .Add and
                   inst.a == sum.dst and
                   sum.flags & .ImmB != .Zero and
                   inst.imm == sum.imm
        }

        let less = isSwapped ? inst.b : inst.a
        let more = isSwapped ? inst.a : inst.b
        if sum.flags & .ImmB
        {
            return sum.op == .Add and less == sum.dst and more == sum.a and more != sum.dst
        }

        if sum.op == .Sub
        {
            return less == sum.a and more == sum.b and sum.dst != sum.a and sum.dst != sum.b
        }

        // The carry says nothing of a term that the sum counts several times.
        return less == sum.dst and
               more != sum.dst and
               (more == sum.a or more == sum.b and sum.form != .Scaled)
    }

    // Returns whether what follows the sum at `at` wants its carry.
    mtd const wantsCarry(sum: *const Inst, at: u32)->bool
    {
        const MaxDistance = 4_u32
        for i in at + 1 until Swag.min(at + 1 + MaxDistance, cast(u32, .body.insts.count))
        {
            let inst = ref .body.insts[i]
            if inst.op == .Branch
            {
                return (inst.flags & .Fused) and .testsCarry(ref .body.insts[inst.c], sum)
            }

            if .testsCarry(inst, sum)
            {
                return true
            }

            if not .body.keepsFlags(inst)
            {
                return false
            }
        }

        return false
    }

    // Returns whether [[emitAlu]] writes the sum `inst` as an address, which leaves the flags alone.
    mtd const isLea(inst: *const Inst)->bool
    {
        if inst.op != .Add or not (inst.flags & .ImmB) or inst.form == .Checked
        {
            return false
        }

        let dst  = .regOf(inst.dst)
        let left = .regOf(inst.a)
        return dst != NoReg and left != NoReg and dst != left
    }

    // States that the instruction just written, over 32 or 64 bits, set the zero flag as `reg` is.
    mtd noteZeroFlag(reg: Reg, wide: bool)
    {
        .zeroReg  = reg
        .zeroSize = wide ? 3 : 2
        .zeroEnd  = .asm.size()
    }

    // Returns whether the zero flag tells whether `value`, which `reg` holds, is zero.
    mtd const hasZeroFlag(value: u32, reg: Reg)->bool
    {
        let size = sizeLog2(.typeOf(value))
        return .zeroEnd == .asm.size() and
               .zeroReg == reg and
               (size == .zeroSize or (size < 2 and .zeroSize == 2 and not .body.values[value].dirty))
    }

    mtd writeInst(inst: *const Inst, at: u32)
    {
        if inst.op == .Nop
        {
            if inst.flags & .Vector
            {
                .emitVector(inst)
            }

            return
        }

        if (inst.flags & .Fused) and inst.op != .Branch and inst.op != .Select
        {
            return
        }

        .asm.need(40 * MaxInstruction)
        switch inst.op
        {
        case .Nop:
            return

        case .Const:
            let reg = .regOf(inst.dst)
            if reg != NoReg
            {
                if isInXmm(inst.type)
                {
                    .loadConst(reg, inst.type, inst.imm)
                }
                else
                {
                    .asm.movImm(reg, inst.imm)
                }
            }
            else
            {
                .emitSpilledConst(inst)
            }

        case .Copy:
            .emitCopy(inst.dst, inst.a)

        case .Add:
            if inst.form == .Scaled
            {
                .emitScaledSum(inst)
            }
            else
            {
                .emitAlu(inst, .Add)
            }

        case .Sub:
            .emitAlu(inst, .Sub)

        case .And:
            if inst.form == .AndNot
            {
                .emitAndNot(inst)
            }
            else if inst.form == .LowHalf
            {
                let target = .intTarget(inst.dst)
                .asm.op(0, 0x8B, 0, target, .source(inst.a, target))
                .storePlace(inst.dst, target)
            }
            else if inst.form == .LowBits
            {
                .emitLowBits(inst)
            }
            else if inst.form == .LowestBit or inst.form == .NoLowestBit
            {
                .emitLowestBit(inst)
            }
            else if inst.form == .Field
            {
                .emitField(inst)
            }
            else
            {
                .emitAlu(inst, .And)
            }

        case .Or:
            .emitAlu(inst, .Or)

        case .Xor:
            .emitAlu(inst, .Xor)

        case .Mul:
            if .lowDone == at
            {
                .lowDone = NoValue
            }
            else
            {
                .emitMul(inst)
            }

        case .MulHigh:
            .emitMulHigh(inst, at)

        case .DivS, .DivU, .RemS, .RemU:
            if inst.flags & .ImmB
            {
                .emitDivideByConst(inst)
            }
            else
            {
                .emitDivide(inst)
            }

        case .Shl:
            if inst.form == .Rotate
            {
                .emitRotate(inst)
            }
            else
            {
                .emitShift(inst, .Shl)
            }

        case .ShrS:
            .emitShift(inst, .Sar)

        case .ShrU:
            if inst.form == .Rotate
            {
                .emitRotate(inst)
            }
            else
            {
                .emitShift(inst, .Shr)
            }

        case .Neg:
            .emitUnary(inst, 3)

        case .Not:
            .emitUnary(inst, 2)

        case .CountOnes, .LeadingZeros, .TrailingZeros:
            .emitCountBits(inst)

        case .SwapBytes:
            let target = .intTarget(inst.dst)
            .load(target, inst.a)
            .asm.swapBytes(sizeLog2(inst.type), target)
            .storePlace(inst.dst, target)

        case .AddF, .MulAddF:
            .emitFloat(inst, 0x58)

        case .MulF:
            .emitFloat(inst, 0x59)

        case .SubF:
            .emitFloat(inst, 0x5C)

        case .DivF:
            .emitFloat(inst, 0x5E)

        case .NegF:
            .emitNegateFloat(inst)

        case .FloorF, .CeilF, .TruncF, .RoundF:
            .emitRound(inst)

        case .SqrtF:
            let target = .floatTarget(inst.dst)
            .emitUnaryFloat(inst.type == .F64, 0x51, target, inst.a)
            .storePlace(inst.dst, target)

        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU, .EqF, .NeF, .LtF, .LeF:
            .emitTruth(inst)

        case .Select:
            .emitSelect(inst, at)

        case .ExtendS:
            .emitExtendSigned(inst)

        case .ExtendU:
            .emitExtendUnsigned(inst)

        case .Truncate:
            .emitTruncate(inst)

        case .IntToFloatS, .IntToFloatU:
            .emitIntToFloat(inst)

        case .FloatToIntS, .FloatToIntU:
            .emitFloatToInt(inst)

        case .FloatToFloat:
            let target = .floatTarget(inst.dst)
            if .typeOf(inst.a) == inst.type
            {
                .load(target, inst.a)
            }
            else
            {
                .emitUnaryFloat(inst.type == .F32, 0x5A, target, inst.a)
            }

            .storePlace(inst.dst, target)

        case .BitCast:
            .emitBitCast(inst)

        case .Load:
            .emitLoad(inst)

        case .Store:
            .emitStore(inst)

        case .SlotAddress, .GlobalAddress:
            .emitAddress(inst)

        case .FuncAddress, .HostAddress:

            // A value written only once is recomputed: this one has several definitions.
            let target = .intTarget(inst.dst)
            if inst.op == .FuncAddress
            {
                .asm.lea(true, target, Mem{fix: .Stub, target: inst.a})
            }
            else
            {
                .asm.loadZero(3, target, .hostMem(inst.a))
            }

            .storePlace(inst.dst, target)

        case .MemCopy:
            .emitMemCopy(inst)

        case .MemZero:
            .emitMemZero(inst)

        case .MemEqual:
            .emitMemEqual(inst, at)

        case .Vector:
            .emitPacked(inst)

        case .Packed:
            .emitPackedValue(inst)

        case .Each, .Extract, .Insert, .Spread, .Shuffle, .Compute, .Device, .ResourceAddress:

            // They are for a device.
            unreachable

        case .LoadThread:
            let target = .intTarget(inst.dst)
            .asm.loadThread(target, .registerOf(inst.a, R11))
            .storePlace(inst.dst, target)

        case .Prefetch:
            .asm.rm(0, 0x118, 0, 1, Mem{base: .registerOf(inst.a, R11)})

        case .Breakpoint:
            if .isNative
            {
                .asm.byte(0xCC)
                break
            }

            // The debugger of the program would be that of the compiler.
            .emitStop(.addSite(.Trap, cast(u8, IrTrap.Breakpoint), inst.position))

        case .AtomicLoad:
            let target = .intTarget(inst.dst)
            .asm.loadZero(sizeLog2(inst.type), target, Mem{base: .registerOf(inst.a, R11)})
            .storePlace(inst.dst, target)

        case .AtomicStore:
            let place = Mem{base: .registerOf(inst.a, R11)}
            .asm.store(sizeLog2(inst.type), place, .registerOf(inst.b, R10))

        case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            .emitAtomic(inst)

        case .Call, .CallHost, .CallIndirect:

            // A jump can end with a copy of the block it goes to, so `at` is not the place of the call.
            let index = cast(u32, cast([*] const Inst, inst) - .body.insts.storage())
            .moveSaved(index, false)
            if .body.hasWide and .body.wideBlocks[.block]
            {
                .asm.clearHighVectors()
            }

            .emitCall(inst)
            if inst.form != .Last
            {
                .moveSaved(index, true)
            }

        case .Jump:
            if inst.form == .Table
            {
                .emitTableJump(inst, at)
            }
            else
            {
                .storeExits(inst.a)
                .emitJump(inst.a, at)
            }

        case .Branch:
            .emitBranch(inst, at)

        case .Return:
            if inst.form == .Last
            {
                break
            }

            if .body.hasWide and .body.wideBlocks[.block]
            {
                .asm.clearHighVectors()
            }

            if inst.a != NoValue
            {
                .load(isFloat(.typeOf(inst.a)) ? Xmm0 : Rax, inst.a)
            }

            .loadWords()
            .emitEpilogue()

        case .Trap:
            .emitStop(.addSite(.Trap, cast(u8, inst.imm), inst.position))
        }
    }

    // Returns a register that holds the integer `value`: its own, or `scratch`.
    mtd registerOf(value: u32, scratch: Reg)->Reg
    {
        let reg = .body.values[value].remat ? NoReg : .regOf(value)
        if reg != NoReg
        {
            return reg
        }

        .load(scratch, value)
        return scratch
    }

    // Changes an integer in memory and gives what was there. `rax` is free, except for the value expected.
    mtd emitAtomic(inst: *const Inst)
    {
        let size = sizeLog2(inst.type)
        let mem  = Mem{base: .registerOf(inst.a, R11)}
        var what = Alu.Add
        switch inst.op
        {
        case .AtomicAnd:
            what = .And

        case .AtomicOr:
            what = .Or

        case .AtomicXor:
            what = .Xor

        case .AtomicExchange:
            .load(R10, inst.b)
            .asm.rm(size == 1 ? 0x66 : 0, size ? 0x87 : 0x86, size == 3 ? 0x48 : 0, R10, mem)
            .storePlace(inst.dst, R10)
            return

        case .AtomicCompare:
            let value = .registerOf(inst.b, R10)
            .load(Rax, inst.c)
            .asm.locked(size, 0x1B1, mem, value)
            .storePlace(inst.dst, Rax)
            return

        default:
            break
        }

        if inst.dst == NoValue
        {
            .asm.locked(size, 0x01 | (cast(u32, what) << 3), mem, .registerOf(inst.b, R10))
            return
        }

        if what == .Add
        {
            .load(R10, inst.b)
            .asm.locked(size, 0x1C1, mem, R10)
            .storePlace(inst.dst, R10)
            return
        }

        // Try again as long as another thread changes the integer in the meantime.
        .asm.loadZero(size, Rax, mem)
        let retry = .asm.size()
        .load(R10, inst.b)
        .asm.alu(what, size == 3, R10, regOperand(Rax))
        .asm.locked(size, 0x1B1, mem, R10)
        .asm.byte(0x75)
        .asm.byte(cast #wrap(u8, retry - #wrap (.asm.size() + 1)))
        .storePlace(inst.dst, Rax)
    }

    // Returns the register to compute `value` in.
    mtd const intTarget(value: u32)->Reg
    {
        let reg = .regOf(value)
        return reg == NoReg ? R10 : reg
    }

    mtd const floatTarget(value: u32)->Reg
    {
        let reg = .regOf(value)
        return reg == NoReg ? .abi.floatScratch : reg
    }

    mtd emitSpilledConst(inst: *const Inst)
    {
        let place = .allocator.places[inst.dst]
        if place == NoPlace
        {
            return
        }

        if inst.type >= .V128
        {
            let target = .abi.floatScratch
            .loadConst(target, inst.type, inst.imm)
            .storeVector(inst.type, .homeOf(place), target)
            return
        }

        let isWidened = inst.type == .I32 and .allocator.isWidened(inst.dst)
        let wide      = sizeLog2(inst.type) == 3 or isWidened
        let value     = isWidened ? cast(s64, inst.imm & 0xFFFF_FFFF) : wide ? cast #bit(s64, inst.imm) : signExtend(.I32, inst.imm)
        if fits32(value)
        {
            .asm.storeImm(wide ? 3 : 2, .homeOf(place), cast(s32, value))
        }
        else
        {
            .asm.movImm(R10, inst.imm)
            .asm.store(3, .homeOf(place), R10)
        }
    }

    mtd emitCopy(dst, src: u32)
    {
        let isRemat = .body.values[src].remat
        if not isRemat and .allocator.places[dst] == .allocator.places[src]
        {
            return
        }

        let srcReg = isRemat ? NoReg : .regOf(src)
        if srcReg != NoReg
        {
            .storePlace(dst, srcReg)
            return
        }

        let target = isInXmm(.typeOf(dst)) ? .floatTarget(dst) : .intTarget(dst)
        .load(target, src)
        .storePlace(dst, target)
    }

    // Reads the second operand of a binary operation.
    mtd second(inst: *const Inst)->Operand
    {
        if inst.flags & .MemB
        {
            return memOperand(.addressOf(inst.c))
        }

        return .source(inst.b, isFloat(inst.type) ? .abi.floatScratch + 1 : R11)
    }

    mtd emitAlu(inst: *const Inst, what: Alu)
    {
        let wide  = inst.type == .I64
        let dst   = .regOf(inst.dst)
        let left  = .regOf(inst.a)
        let place = .allocator.places[inst.dst]
        .isSum = (what == .Add or what == .Sub) and inst.type >= .I32
        let same = place == .allocator.places[inst.a] and
                   not .body.values[inst.a].remat and
                   (dst != NoReg or wide or not .allocator.isWidened(inst.dst))
        if inst.flags & .ImmB
        {
            let imm = cast(s32, cast #bit(s64, inst.imm))
            if same
            {
                // The high half of the result is clear.
                .asm.aluImm(what, wide and (what != .And or dst == NoReg or imm < 0), .placeOperand(place), imm)
                .noteZeroFlag(dst, wide)
                return
            }

            if what == .Add and
               left != NoReg and
               inst.form != .Checked and
               not .wantsCarry(inst, .current)
            {
                .isSum = false
                let target = .intTarget(inst.dst)
                .asm.lea(wide, target, Mem{base: left, disp: imm})
                .storePlace(inst.dst, target)
                return
            }

            let target = .intTarget(inst.dst)
            if what == .And and (imm == 0xFF or imm == 0xFFFF) and not .body.values[inst.a].remat
            {
                .asm.extend(false, imm == 0xFF ? 0 : 1, false, target, .source(inst.a, R11))
            }
            else
            {
                .load(target, inst.a)
                .asm.aluImm(what, wide and (what != .And or imm < 0), regOperand(target), imm)
                .noteZeroFlag(target, wide)
            }

            .storePlace(inst.dst, target)
            return
        }

        let right = .second(inst)
        if same and dst == NoReg and right.reg != NoReg
        {
            .asm.aluStore(what, wide, .homeOf(place), right.reg)
            return
        }

        if dst != NoReg and right.reg == dst and what != .Sub and not same
        {
            .asm.alu(what, wide, dst, .kept(.source(inst.a, R11), inst.a))
            .noteZeroFlag(dst, wide)
            return
        }

        if what == .Add and
           left != NoReg and
           right.reg != NoReg and
           not same and
           inst.form != .Checked and
           not .wantsCarry(inst, .current)
        {
            .isSum = false
            let sum = .intTarget(inst.dst)
            .asm.lea(wide, sum, Mem{base: left, index: right.reg})
            .storePlace(inst.dst, sum)
            return
        }

        let target = dst != NoReg and (same or not reads(right, dst)) ? dst : R10
        let held   = inst.flags & .MemB ? right : .kept(right, inst.b)
        let isHeld = held.reg == R10 and right.reg == NoReg and (same or left != NoReg)
        if isHeld and target == R10 and left != NoReg and what != .Sub
        {
            // The second operand is already there.
            .asm.alu(what, wide, R10, regOperand(left))
            .noteZeroFlag(R10, wide)
            .storePlace(inst.dst, R10)
            return
        }

        .load(target, inst.a)
        let isDouble = right.reg == NoReg and inst.a == inst.b and not (inst.flags & .MemB)
        .asm.alu(what, wide, target, isDouble ? regOperand(target) : isHeld and target != R10 ? held : right)
        .noteZeroFlag(target, wide)
        .storePlace(inst.dst, target)
    }

    // Adds a value with a few zeros after it.
    mtd emitScaledSum(inst: *const Inst)
    {
        let wide  = inst.type == .I64
        let shift = cast(u8, inst.imm)
        let index = .registerOf(inst.b, R11)
        if .wantsCarry(inst, .current)
        {
            // The instruction that computes addresses leaves the flags alone.
            .isSum = true
            .asm.lea(wide, R11, Mem{index: index, scale: shift})
            .load(R10, inst.a)
            .asm.alu(.Add, wide, R10, regOperand(R11))
            .storePlace(inst.dst, R10)
            return
        }

        let target = .intTarget(inst.dst)
        .asm.lea(wide, target, Mem{base: .registerOf(inst.a, R10), index: index, scale: shift})
        .storePlace(inst.dst, target)
    }

    // Writes the high half of a product, and the low one too when the next instruction is the one that wants it.
    mtd emitMulHigh(inst: *const Inst, at: u32)
    {
        // One factor goes to rdx.
        let isMemory = inst.flags & .MemB != .Zero
        let isTurned = not isMemory and .regOf(inst.b) == Rdx and not .body.values[inst.b].remat
        var factor   = isTurned ? .source(inst.a, R11) : .second(inst)
        if isMemory and reads(factor, Rdx)
        {
            .asm.loadZero(3, R11, factor.mem)
            factor = regOperand(R11)
        }

        .load(Rdx, isTurned ? inst.b : inst.a)
        let target = .intTarget(inst.dst)
        var low    = target

        // The place of an instruction is not known in the copy of a block.
        if not .isCopying and at + 1 < .body.insts.count
        {
            let next      = ref .body.insts[at + 1]
            let isProduct = next.op == .Mul and
                            next.form == .None and
                            next.type == .I64 and
                            next.flags == inst.flags and
                            next.dst != NoValue
            if isProduct and
               (next.a == inst.a and next.b == inst.b or next.a == inst.b and next.b == inst.a) and
               not isMemory and
               .regOf(next.dst) != target
            {
                low      = .regOf(next.dst) != NoReg ? .regOf(next.dst) : R11
                .lowDone = at + 1
            }
        }

        .asm.vex(false, .PF2, .Op0F38, 0xF6, target, low, factor, w: true)
        .storePlace(inst.dst, target)
        if .lowDone == at + 1
        {
            .storePlace(.body.insts[at + 1].dst, low)
        }
    }

    mtd placeOperand(place: Place)->Operand
    {
        return place < 32 ? regOperand(cast(u8, place)) : memOperand(.homeOf(place))
    }

    mtd emitMul(inst: *const Inst)
    {
        let wide = inst.type == .I64
        let dst  = .regOf(inst.dst)
        if inst.flags & .ImmB
        {
            let imm    = cast(s32, cast #bit(s64, inst.imm))
            let target = .intTarget(inst.dst)
            let left   = .kept(.source(inst.a, R11), inst.a)
            var shift: u32
            let small  = inst.form == .Checked or left.reg == NoReg ? 0_u64 : splitFactor(inst.imm, ref shift)
            if small != 0
            {
                // Two instructions of one cycle, instead of one of three.
                .asm.lea(wide, target, Mem{base: left.reg, index: left.reg, scale: small == 3 ? 1 : small == 5 ? 2 : 3})
                if shift != 0
                {
                    .asm.shiftImm(Shift.Shl, wide, regOperand(target), cast(u8, shift))
                }
            }
            else if inst.form != .Checked and left.reg != NoReg and (left.reg != R10 or target != R10) and isNearPower(inst.imm)
            {
                // The factor is a power of two, plus or minus one.
                let isAbove = Math.isPowerOf2(inst.imm - 1)
                let power   = isAbove ? inst.imm - 1 : inst.imm + 1
                let whole   = target == left.reg ? R10 : left.reg
                .asm.mov(wide, target == left.reg ? R10 : target, left.reg)
                .asm.shiftImm(Shift.Shl, wide, regOperand(target), cast(u8, Math.trailingZeros(power)))
                .asm.alu(isAbove ? Alu.Add : Alu.Sub, wide, target, regOperand(whole))
            }
            else
            {
                .asm.imulImm(wide, target, left, imm)
            }

            .storePlace(inst.dst, target)
            return
        }

        let right = .second(inst)
        if dst != NoReg and right.reg == dst
        {
            .asm.imul(wide, dst, .kept(.source(inst.a, R11), inst.a))
            return
        }

        let left   = .regOf(inst.a)
        let same   = dst != NoReg and left == dst
        let target = dst != NoReg and (same or not reads(right, dst)) ? dst : R10
        let held   = inst.flags & .MemB ? right : .kept(right, inst.b)
        let isHeld = held.reg == R10 and right.reg == NoReg and left != NoReg
        if isHeld and target == R10
        {
            .asm.imul(wide, R10, regOperand(left))
            .storePlace(inst.dst, R10)
            return
        }

        .load(target, inst.a)
        let isSquare = right.reg == NoReg and inst.a == inst.b and not (inst.flags & .MemB)
        .asm.imul(wide, target, isSquare ? regOperand(target) : isHeld ? held : right)
        .storePlace(inst.dst, target)
    }

    // Loads a value of 8 or 16 bits as one of 32, or a wider one as it is.
    mtd loadExtended(dst: Reg, value: u32, sign: bool)
    {
        let type = .typeOf(value)
        if type == .I8 or type == .I16
        {
            .asm.extend(sign, sizeLog2(type), false, dst, .source(value, dst))
        }
        else
        {
            .load(dst, value)
        }
    }

    // Only the low byte of the count matters, and it must be less than the width: a shift takes it modulo the width.
    mtd emitShift(inst: *const Inst, what: Shift)
    {
        let wide = inst.type == .I64
        let dst  = .regOf(inst.dst)
        if inst.flags & .ImmB
        {
            let left   = .regOf(inst.a)
            let amount = cast(u8, inst.imm)
            if what == .Shl and amount <= 3 and dst != NoReg and left != NoReg and dst != left
            {
                .asm.lea(wide, dst, amount == 1 ? Mem{base: left, index: left} : Mem{index: left, scale: amount})
                return
            }

            let target = .intTarget(inst.dst)
            .loadShifted(target, inst, what)
            .asm.shiftImm(what, wide, regOperand(target), amount)
            .storePlace(inst.dst, target)
            return
        }

        let count  = .registerOf(inst.b, R11)
        let target = .intTarget(inst.dst)
        if what != .Shl and (inst.type == .I8 or inst.type == .I16)
        {
            .loadShifted(R10, inst, what)
            .asm.shiftBy(what, wide, target, regOperand(R10), count)
        }
        else
        {
            .asm.shiftBy(what, wide, target, .source(inst.a, R10), count)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitRotate(inst: *const Inst)
    {
        let wide   = inst.type == .I64
        let target = .intTarget(inst.dst)
        if not (inst.flags & .ImmB)
        {
            // The count goes in the only register that can hold it, once the value has left it.
            let place = target == Rcx or .livesIn(inst.b, target) ? R10 : target
            .load(place, inst.a)
            .load(Rcx, inst.b)
            .asm.rotateBy(inst.op == .Shl ? .Rol : .Ror, wide, place)
            .storePlace(inst.dst, place)
            return
        }

        let source = .kept(.source(inst.a, target), inst.a)
        let amount = cast(u8, inst.imm)
        if source.reg == target
        {
            .asm.shiftImm(.Rol, wide, regOperand(target), amount)
        }
        else
        {
            .asm.rotateRight(wide, target, source, (wide ? 64_u8 : 32) - amount)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitAndNot(inst: *const Inst)
    {
        let target = .intTarget(inst.dst)
        .asm.andNot(inst.type == .I64, target, .registerOf(inst.a, R10), .second(inst))
        .noteZeroFlag(target, inst.type == .I64)
        .storePlace(inst.dst, target)
    }

    // Keeps the lowest bit that is set, or removes it.
    mtd emitLowestBit(inst: *const Inst)
    {
        let wide   = inst.type == .I64
        let target = .intTarget(inst.dst)
        let code   = inst.form == .LowestBit ? 3_u8 : 1
        .asm.vex(false, .None, .Op0F38, 0xF3, code, target, .source(inst.a, R10), w: wide)
        .noteZeroFlag(target, wide)
        .storePlace(inst.dst, target)
    }

    mtd emitLowBits(inst: *const Inst)
    {
        let wide   = inst.type == .I64
        let target = .intTarget(inst.dst)
        .load(R10, inst.b)
        .asm.aluImm(.And, false, regOperand(R10), wide ? 63 : 31)
        .asm.vex(false, .None, .Op0F38, 0xF5, target, R10, .source(inst.a, R11), w: wide)
        .noteZeroFlag(target, wide)
        .storePlace(inst.dst, target)
    }

    mtd emitField(inst: *const Inst)
    {
        let size   = (inst.imm & 0xFFFF) == 0xFF ? 0_u8 : 1
        let shift  = cast(u8, inst.imm >> 16)
        let target = .intTarget(inst.dst)
        var source = .source(inst.a, R11)
        if source.reg == NoReg
        {
            source.mem.disp += cast(s32, shift) / 8
            .asm.loadZero(size, target, source.mem)
        }
        else
        {
            // The upper half of the register of a 32-bit integer is not read.
            let isWide = inst.type == .I64
            if target != source.reg
            {
                .asm.mov(isWide, target, source.reg)
            }

            // Nothing is above the last field.
            .asm.shiftImm(.Shr, isWide, regOperand(target), shift)
            if shift + (8_u8 << size) != (isWide ? 64 : 32)
            {
                .asm.extend(false, size, false, target, regOperand(target))
            }
        }

        .storePlace(inst.dst, target)
    }

    mtd loadShifted(target: Reg, inst: *const Inst, what: Shift)
    {
        if what == .Shl
        {
            .load(target, inst.a)
        }
        else
        {
            .loadExtended(target, inst.a, what == .Sar)
        }
    }

    mtd emitUnary(inst: *const Inst, extension: u8)
    {
        let target = .intTarget(inst.dst)
        .load(target, inst.a)
        .asm.unary(extension, inst.type == .I64, regOperand(target))
        .storePlace(inst.dst, target)
    }

    mtd emitCountBits(inst: *const Inst)
    {
        let target = .intTarget(inst.dst)
        let source = inst.flags & .MemA ? memOperand(.addressOf(inst.c)) : .source(inst.a, target)

        // Many processors wait for the old value of the target, unless it is cleared.
        if source.reg == NoReg ? source.mem.base != target and source.mem.index != target : source.reg != target
        {
            .asm.movImm(target, 0)
        }

        let opcode: u8 = inst.op == .CountOnes ? 0xB8 : inst.op == .TrailingZeros ? 0xBC : 0xBD
        .asm.countBits(opcode, inst.type == .I64, target, source)
        .storePlace(inst.dst, target)
    }

    mtd emitDivide(inst: *const Inst)
    {
        let asm        = ref .asm
        let isSigned   = inst.op == .DivS or inst.op == .RemS
        let isQuotient = inst.op == .DivS or inst.op == .DivU
        let isNarrow   = inst.type == .I8 or inst.type == .I16
        let wide       = inst.type == .I64

        // The divisor lives through the instruction, so it is not in rax or rdx.
        var divisor = regOperand(R11)
        if isNarrow
        {
            .loadExtended(R11, inst.b, isSigned)
        }
        else
        {
            divisor = .source(inst.b, R11)
            if divisor.reg == NoReg
            {
                .load(R11, inst.b)
                divisor = regOperand(R11)
            }
        }

        .loadExtended(Rax, inst.a, isSigned)
        if not (inst.flags & .NonZero)
        {
            asm.test(wide, divisor.reg, divisor.reg)
            .stopIf(.Equal, .Trap, cast(u8, IrTrap.DivideByZero), inst.position)
        }

        // Dividing 32-bit integers takes a fraction of the time, and most are.
        var isShort = 0_u32
        if wide
        {
            asm.mov(true, R10, Rax)
            asm.alu(.Or, true, R10, divisor)
            asm.shiftImm(.Shr, true, regOperand(R10), 32)
            let isLong = asm.skipIf(.NotEqual)
            asm.movImm(Rdx, 0)
            asm.unary(6, false, divisor)
            isShort = asm.skip()
            asm.bind(isLong)
        }

        if not isSigned
        {
            asm.movImm(Rdx, 0)
            asm.unary(6, wide, divisor)
        }
        else
        {
            // The machine faults on the smallest integer divided by minus one, which wraps here.
            var done = 0_u32
            if not isNarrow
            {
                asm.aluImm(.Cmp, wide, divisor, -1)
                let divide = asm.skipIf(.NotEqual)
                asm.unary(3, wide, regOperand(Rax))
                asm.movImm(Rdx, 0)
                done = asm.skip()
                asm.bind(divide)
            }

            if wide
            {
                asm.byte(0x48)
            }

            asm.byte(0x99)
            asm.unary(7, wide, divisor)
            if done
            {
                asm.bind(done)
            }
        }

        if isShort
        {
            asm.bind(isShort)
        }

        .storePlace(inst.dst, isQuotient ? Rax : Rdx)
    }

    mtd emitDivideByConst(inst: *const Inst)
    {
        let isSigned = inst.op == .DivS or inst.op == .RemS
        if isSigned
        {
            let divisor = signExtend(inst.type, inst.imm)
            let size    = divisor < 0 ? 0 - #wrap cast #bit(u64, divisor) : cast #bit(u64, divisor)
            if Math.isPowerOf2(size)
            {
                .emitDividePower(inst, cast(u32, Math.trailingZeros(size)), divisor < 0)
                return
            }
        }

        .emitDivideMagic(inst)
    }

    // Divides a signed integer by a power of two, or by the opposite of one.
    mtd emitDividePower(inst: *const Inst, power: u32, isNegative: bool)
    {
        let asm        = ref .asm
        let wide       = inst.type == .I64
        let bits       = wide ? 64_u32 : 32
        let isQuotient = inst.op == .DivS
        let shift      = cast(u8, power)
        .loadExtended(R10, inst.a, true)
        if not power
        {
            // Plus or minus one.
            if isQuotient
            {
                asm.unary(3, wide, regOperand(R10))
            }
            else
            {
                asm.movImm(R10, 0)
            }

            .storePlace(inst.dst, R10)
            return
        }

        // Rounding toward zero needs `2^power - 1` more when the dividend is negative.
        asm.mov(wide, R11, R10)
        if power > 1
        {
            asm.shiftImm(.Sar, wide, regOperand(R11), cast(u8, bits - 1))
        }

        asm.shiftImm(.Shr, wide, regOperand(R11), cast(u8, bits - power))
        if isQuotient
        {
            asm.alu(.Add, wide, R10, regOperand(R11))
            asm.shiftImm(.Sar, wide, regOperand(R10), shift)
            if isNegative
            {
                asm.unary(3, wide, regOperand(R10))
            }
        }
        else if power < 32
        {
            asm.alu(.Add, wide, R10, regOperand(R11))
            asm.aluImm(.And, wide, regOperand(R10), cast #wrap(s32, (1_u64 << power) - 1))
            asm.alu(.Sub, wide, R10, regOperand(R11))
        }
        else
        {
            asm.alu(.Add, wide, R11, regOperand(R10))
            asm.shiftImm(.Shr, wide, regOperand(R11), shift)
            asm.shiftImm(.Shl, wide, regOperand(R11), shift)
            asm.alu(.Sub, wide, R10, regOperand(R11))
        }

        .storePlace(inst.dst, R10)
    }

    // Writes a fused operation, which has to replace one of its operands.
    mtd emitMulAdd(inst: *const Inst)
    {
        let double  = inst.type == .F64
        let scratch = .abi.floatScratch
        let opcode  = cast(u8, MulAddCode) + (inst.flags & .Invert ? 5_u8 : 1) + (inst.flags & .Swapped ? 2_u8 : 0)
        let dst     = .regOf(inst.dst)
        var factor  = (inst.flags & .MemB) ? memOperand(.addressOf(inst.c)) : .source(inst.c, scratch + 1)
        var a       = .source(inst.a, scratch + 1)
        var b       = .source(inst.b, scratch)
        if .heldReg == scratch
        {
            b = .kept(b, inst.b)
        }

        if a.reg == NoReg and factor.reg != NoReg
        {
            // The instruction can read the second factor in memory.
            swap(ref a, ref factor)
        }

        if dst != NoReg and a.reg == dst and b.reg != NoReg
        {
            // dst = dst * factor + b
            if not (inst.flags & .MemB)
            {
                factor = .kept(factor, inst.c)
            }

            .asm.vex(false, .P66, .Op0F38, opcode - 0x10, dst, b.reg, factor, w: double)
            return
        }

        if dst != NoReg and a.reg == dst and factor.reg != NoReg
        {
            // dst = factor * dst + b
            .asm.vex(false, .P66, .Op0F38, opcode, dst, factor.reg, b, w: double)
            return
        }

        if dst != NoReg and factor.reg == dst and a.reg != NoReg
        {
            .asm.vex(false, .P66, .Op0F38, opcode, dst, a.reg, b, w: double)
            return
        }

        // target = a * factor + target
        let isTaken = dst != NoReg and b.reg != dst and (a.reg == dst or factor.reg == dst)
        let target  = isTaken or dst == NoReg ? scratch : dst
        if a.reg == NoReg
        {
            .asm.movFloat(double, scratch + 1, a)
            a = regOperand(scratch + 1)
        }

        .asm.movFloat(double, target, b)
        .asm.vex(false, .P66, .Op0F38, opcode + 0x10, target, a.reg, factor, w: double)
        .storePlace(inst.dst, target)
    }

    mtd emitUnaryFloat(double: bool, opcode: u8, target: Reg, value: u32)
    {
        var reg = .body.values[value].remat ? NoReg : .regOf(value)
        if reg == NoReg
        {
            .load(target, value)
            reg = target
        }

        .asm.scalar(double, opcode, target, reg, regOperand(reg))
    }

    mtd emitFloat(inst: *const Inst, opcode: u8)
    {
        if inst.form != .None
        {
            .emitMulAdd(inst)
            return
        }

        let double  = inst.type == .F64
        let scratch = .abi.floatScratch
        let target  = .floatTarget(inst.dst)
        var right   = .second(inst)
        var left    = .kept(.source(inst.a, scratch), inst.a)
        if left.reg != NoReg and not (inst.flags & .MemB)
        {
            right = .kept(right, inst.b)
        }

        if left.reg == NoReg and right.reg != NoReg and (traits(inst.op) & .Commutes)
        {
            .asm.scalar(double, opcode, target, right.reg, left)
        }
        else
        {
            if left.reg == NoReg
            {
                .asm.movFloat(double, scratch, left)
                left = regOperand(scratch)
            }

            .asm.scalar(double, opcode, target, left.reg, right)
        }

        .storePlace(inst.dst, target)
    }

    // Rounds to a whole number.
    //
    // The machine has no way to round halves away from zero. Adding the greatest number below one half,
    // with the sign of the operand, and dropping the fraction does it: only from one half on does the sum
    // reach the next whole number, and an operand without fraction stays the nearest number of the sum.
    mtd emitRound(inst: *const Inst)
    {
        let double  = inst.type == .F64
        let scratch = .abi.floatScratch
        let target  = .floatTarget(inst.dst)
        var source  = .source(inst.a, scratch)
        if inst.op == .RoundF
        {
            let sign = memOperand(Mem{fix: .Pool, disp: double ? NegateF64 : NegateF32})
            let half = repeatLane(inst.type, belowHalfOf(inst.type))
            if source.reg == NoReg
            {
                .asm.movFloat(double, scratch, source)
            }

            .asm.vex(false, .None, .Op0F, 0x54, scratch, source.reg == NoReg ? scratch : source.reg, sign)
            .asm.vex(false, .None, .Op0F, 0x56, scratch, scratch, memOperand(.poolVector([half, half, half, half])))
            .asm.scalar(double, 0x58, scratch, scratch, source)
            source = regOperand(scratch)
        }

        .asm.vex(false, .P66, .Op0F3A, double ? 0x0B : 0x0A, target, source.reg == NoReg ? scratch : source.reg, source, trail: 1)
        .asm.byte(roundModeOf(inst.op))
        .storePlace(inst.dst, target)
    }

    mtd emitNegateFloat(inst: *const Inst)
    {
        let target = .floatTarget(inst.dst)
        if inst.form == .FlipSign
        {
            let sign = .abi.floatScratch + 1
            .asm.movToFloat(inst.type == .F64, sign, .source(inst.b, R10))

            // Memory would need the sixteen bytes of a vector.
            var from = .source(inst.a, target)
            if from.reg == NoReg
            {
                .load(target, inst.a)
                from = regOperand(target)
            }

            .asm.vex(false, .None, .Op0F, 0x57, target, sign, from)
            .storePlace(inst.dst, target)
            return
        }

        .load(target, inst.a)
        .asm.vex(false, .None, .Op0F, 0x57, target, target, memOperand(Mem{fix: .Pool, disp: inst.type == .F64 ? NegateF64 : NegateF32}))
        .storePlace(inst.dst, target)
    }
}

// Conditions.
private impl Emitter
{
    func invertTest(test: FlagTest)->FlagTest
    {
        switch test.parity
        {
        case .Ignored:  return {invert(test.cond), .Ignored}
        case .AndClear: return {invert(test.cond), .OrSet}
        case .OrSet:    return {invert(test.cond), .AndClear}
        }
    }

    // Writes comparison `inst` and returns the flags that tell its result. An equality of floats swaps its operands when
    // `isReversed` is set.
    mtd emitCompare(inst: *const Inst, isReversed = false)->FlagTest
    {
        const LastImmediates: [4] s32 = [0x7F, 0x7FFF, 0x7FFF_FFFF, 0x7FFF_FFFF]

        if traits(inst.op) & .Float
        {
            return .emitCompareFloat(inst, isReversed)
        }

        if inst.form == .Carry
        {
            return FlagTest{inst.op == .Ne ? .Below : .AboveEqual, .Ignored}
        }

        if inst.form == .Overflow
        {
            return FlagTest{inst.op == .Ne ? .Overflow : .NoOverflow, .Ignored}
        }

        if inst.form == .Bit
        {
            .asm.testBit(sizeLog2(inst.type), .registerOf(inst.a, R10), .registerOf(inst.b, R11))
            return FlagTest{inst.op == .Ne ? .Below : .AboveEqual, .Ignored}
        }

        if .isCarryTest(inst)
        {
            return FlagTest{.Below, .Ignored}
        }

        let size = sizeLog2(inst.type)
        let swap = (inst.flags & .Swapped) == .Swapped
        var left = (inst.flags & .MemA) ? memOperand(.addressOf(inst.c)) : .source(inst.a, R10)
        if inst.flags & .ImmB
        {
            let imm = cast(s32, cast #bit(s64, inst.imm))
            if inst.form == .None and
               inst.op == (swap ? .LtU : .LeU) and
               imm >= 0 and
               imm != 0x7F and
               imm != LastImmediates[size]
            {
                // `x <= 9` is `x < 10`, which only reads the carry: a select or a truth value then costs one step less.
                .asm.compareImm(size, left, imm + 1)
                return FlagTest{swap ? .AboveEqual : .Below, .Ignored}
            }

            if inst.form == .Mask
            {
                .asm.testImm(size, .registerOf(inst.a, R10), imm)
            }
            else if not imm and left.reg != NoReg
            {
                let isEquality = inst.op == .Eq or inst.op == .Ne
                if not isEquality or not .hasZeroFlag(inst.a, left.reg)
                {
                    .asm.testSelf(size, left.reg)
                }
            }
            else
            {
                .asm.compareImm(size, left, imm)
            }
        }
        else if inst.form == .Mask
        {
            .asm.testBoth(size, .registerOf(inst.a, R10), .registerOf(inst.b, R11))
        }
        else if inst.flags & .MemA
        {
            // The address needs r11 at most, once it is known.
            .asm.compareStore(size, left.mem, .registerOf(inst.b, R10))
        }
        else
        {
            var right = .second(inst)
            left = .kept(left, inst.a)
            if left.reg != NoReg and not (inst.flags & .MemB)
            {
                right = .kept(right, inst.b)
            }

            if left.reg == NoReg and right.reg != NoReg
            {
                .asm.compareStore(size, left.mem, right.reg)
            }
            else
            {
                if left.reg == NoReg
                {
                    .load(R10, inst.a)
                    left = regOperand(R10)
                }

                .asm.compare(size, left.reg, right)
            }
        }

        return FlagTest{swap ? swappedCond(inst.op) : condOf(inst.op), .Ignored}
    }

    func condOf(op: IrOp)->Cond
    {
        switch op
        {
        case .Eq:  return .Equal
        case .Ne:  return .NotEqual
        case .LtS: return .Less
        case .LeS: return .LessEqual
        case .LtU: return .Below
        default:   return .BelowEqual
        }
    }

    func swappedCond(op: IrOp)->Cond
    {
        switch op
        {
        case .Eq:  return .Equal
        case .Ne:  return .NotEqual
        case .LtS: return .Greater
        case .LeS: return .GreaterEqual
        case .LtU: return .Above
        default:   return .AboveEqual
        }
    }

    mtd emitCompareFloat(inst: *const Inst, isReversed: bool)->FlagTest
    {
        let double  = inst.type == .F64
        let scratch = .abi.floatScratch
        if inst.op == .LtF or inst.op == .LeF
        {
            // `a < b` is `b` above `a`, which a NaN never makes true.
            let left  = (inst.flags & .MemA) ? memOperand(.addressOf(inst.c)) : .source(inst.a, scratch)
            var right = .body.values[inst.b].remat ? NoReg : .regOf(inst.b)
            if right == NoReg
            {
                right = scratch + 1
                .load(right, inst.b)
            }

            .asm.ucomis(double, right, left)
            return FlagTest{inst.op == .LtF ? .Above : .AboveEqual, .Ignored}
        }

        let right = .second(inst)
        var left  = .body.values[inst.a].remat ? NoReg : .regOf(inst.a)
        if left == NoReg
        {
            left = scratch
            .load(left, inst.a)
        }

        if isReversed
        {
            .asm.ucomis(double, right.reg, regOperand(left))
        }
        else
        {
            .asm.ucomis(double, left, right)
        }

        return inst.op == .EqF ? FlagTest{.Equal, .AndClear} : FlagTest{.NotEqual, .OrSet}
    }

    // Forgets the comparison written since `start` when the only branch that leads to its block did the same one.
    //
    // The code of both must be equal, so the flags are. `a < b` before `a == b` only takes one comparison then.
    mtd reuseTest(inst: *const Inst, start: u32)
    {
        let compare = ref .body.insts[inst.c]
        let count   = .asm.size() - start
        if .isCopying or
           compare.flags & (.MemA | .MemB) or
           count == 0 or
           count > MaxTestBytes or
           not .isInRegister(compare.a) or
           not (compare.flags & .ImmB) and
           not .isInRegister(compare.b)
        {
            return
        }

        // A copy of the previous branch can come just after an operation that gives the zero flag, and compare nothing.
        if compare.flags & .ImmB and not compare.imm
        {
            return
        }

        var code: TestCode
        code.block = .block
        code.count = count
        Memory.copy(ref code.bytes[0], .asm.code.storage() + start, count)
        if start == .labels[.block] and
           count == .tested.count and
           Memory.compare(ref code.bytes[0], ref .tested.bytes[0], count) == 0 and
           .onlyFollows(.block, .tested.block)
        {
            .asm.truncate(start, .asm.fixups.count)
        }

        if inst.op == .Branch
        {
            .tested = code
        }
    }

    // Tells whether the branch at the end of `previous` is the only way to `block`.
    mtd onlyFollows(block, previous: u32)->bool
    {
        let branch = ref .body.insts[.body.blocks[previous].end - 1]
        if branch.op != .Branch or (branch.a == block) == (branch.b == block)
        {
            return false
        }

        if .arrivals.isEmpty()
        {
            .arrivals.resize(.body.blocks.count)
            .arrivals[0] = 1
            for ref it in .body.blocks
            {
                let last = ref .body.insts[it.end - 1]
                if last.op == .Branch or last.op == .Jump and last.form != .Table
                {
                    .arrivals[last.a] += 1
                }

                if last.op == .Branch
                {
                    .arrivals[last.b] += 1
                }
            }

            for target in .body.tableEntries
            {
                .arrivals[target] += 1
            }
        }

        return .arrivals[block] == 1
    }

    // Tells whether a block after the equality that `branch` tests starts by asking which float is the smallest. The
    // machine compares the second one with the first for this, so the equality does it too.
    mtd const isReversed(branch: *const Inst)->bool
    {
        const MaxDistance = 4_u32

        let equality = ref .body.insts[branch.c]
        if (equality.op != .EqF and equality.op != .NeF) or equality.flags & (.MemA | .MemB)
        {
            return false
        }

        for target in [branch.a, branch.b]
        {
            let block = ref .body.blocks[target]
            if block.predecessors != 1
            {
                continue
            }

            for at in block.first until Math.min(block.end, block.first + MaxDistance)
            {
                let inst = ref .body.insts[at]
                if (inst.op != .Select and inst.op != .Branch) or not (inst.flags & .Fused)
                {
                    continue
                }

                let order = ref .body.insts[inst.c]
                if (order.op == .LtF or order.op == .LeF) and
                   not (order.flags & (.MemA | .MemB)) and
                   order.a == equality.a and
                   order.b == equality.b
                {
                    return .isInRegister(order.a) and .isInRegister(order.b)
                }

                break
            }
        }

        return false
    }

    // Writes the test of the condition of a `Branch` or of a `Select`.
    mtd emitCondition(inst: *const Inst)->FlagTest
    {
        var test = FlagTest{.NotEqual, .Ignored}
        if inst.form == .SameFlags
        {
            test = .flags
        }
        else if inst.flags & .Fused
        {
            let start = .asm.size()
            test   = .emitCompare(ref .body.insts[inst.c], inst.op == .Branch and .isReversed(inst))
            .flags = test
            .reuseTest(inst, start)
        }
        else if inst.c == .equalValue
        {
            test        = FlagTest{.Equal, .Ignored}
            .equalValue = NoValue
        }
        else
        {
            let value = .source(inst.c, R10)
            if value.reg != NoReg
            {
                if not .hasZeroFlag(inst.c, value.reg)
                {
                    .asm.testSelf(0, value.reg)
                }
            }
            else
            {
                .asm.compareImm(0, value, 0)
            }
        }

        return (inst.flags & .Invert) ? invertTest(test) : test
    }

    // Writes a comparison whose result is kept as a value.
    mtd emitTruth(inst: *const Inst)
    {
        let dst = .regOf(inst.dst)
        if dst != NoReg and
           not .readsPlace(inst, dst) and
           not (traits(inst.op) & .Float) and
           not .isCarryTest(inst)
        {
            .asm.movImm(dst, 0)
            .flags = .emitCompare(inst)
            .asm.setcc(.flags.cond, dst)
            return
        }

        let test   = .emitCompare(inst)
        let target = .intTarget(inst.dst)
        .flags = test
        .asm.setcc(test.cond, target)
        if test.parity != .Ignored
        {
            let isAnd = test.parity == .AndClear
            .asm.setcc(isAnd ? .NoParity : .Parity, R11)
            .asm.alu(isAnd ? .And : .Or, false, target, regOperand(R11))
        }

        .asm.extend(false, 0, false, target, regOperand(target))
        .storePlace(inst.dst, target)
    }

    // Returns whether `inst` reads a value that lives in `reg`.
    mtd const readsPlace(inst: *const Inst, reg: Reg)->bool
    {
        var uses: UseList
        .body.collectUses(inst, ref uses)
        for i in uses.count
        {
            if .allocator.places[uses.items[i]] == reg
            {
                return true
            }
        }

        return false
    }

    // Adds a condition to an integer.
    mtd emitCount(inst: *const Inst)
    {
        let wide       = inst.type == .I64
        let target     = .intTarget(inst.dst)
        let isInverted = (inst.flags & .Invert) == .Invert
        if inst.flags & .Fused
        {
            let test = .emitCondition(inst)
            if target != .regOf(inst.b)
            {
                .load(target, inst.b)
            }

            if test.cond == .Below
            {
                .asm.aluImm(.Adc, wide, regOperand(target), 0)
            }
            else if test.cond == .AboveEqual
            {
                .asm.aluImm(.Sbb, wide, regOperand(target), -1)
            }
            else
            {
                .asm.setcc(test.cond, R11)
                .asm.extend(false, 0, false, R11, regOperand(R11))
                .asm.alu(.Add, wide, target, regOperand(R11))
            }

            .storePlace(inst.dst, target)
            return
        }

        // The truth value fills its register, unless something else left bits there.
        let truth = .registerOf(inst.c, R11)
        if isInverted
        {
            // The carry tells that it is zero.
            .asm.compareImm(0, regOperand(truth), 1)
            .load(target, inst.b)
            .asm.aluImm(.Adc, wide, regOperand(target), 0)
            .storePlace(inst.dst, target)
            return
        }

        if .body.values[inst.c].dirty
        {
            .asm.extend(false, 0, false, R11, regOperand(truth))
        }

        let added = .body.values[inst.c].dirty ? R11 : truth
        if added == target
        {
            .asm.alu(.Add, wide, target, .source(inst.b, R10))
        }
        else
        {
            .load(target, inst.b)
            .asm.alu(.Add, wide, target, regOperand(added))
        }

        .storePlace(inst.dst, target)
    }

    mtd emitSelect(inst: *const Inst, at: u32)
    {
        if inst.form == .Count
        {
            .emitCount(inst)
            return
        }

        if isFloat(inst.type)
        {
            if not .emitMaskedSelect(inst, at)
            {
                .emitSelectFloat(inst, .emitCondition(inst))
            }

            return
        }

        var test = .emitCondition(inst)

        // A test that needs both flags is false when either move applies.
        var chosen = inst.a
        var other  = inst.b
        if test.parity == .AndClear
        {
            test   = invertTest(test)
            chosen = inst.b
            other  = inst.a
        }

        let wide  = inst.type == .I64
        let dst   = .regOf(inst.dst)
        var from  = chosen
        var start = other
        if test.parity == .Ignored and dst != NoReg and .livesIn(chosen, dst)
        {
            test  = invertTest(test)
            from  = other
            start = chosen
        }

        let right  = .source(from, R11)
        let target = dst == NoReg or right.reg == dst ? R10 : dst
        .load(target, start)
        .asm.cmov(test.cond, wide, target, right)
        if test.parity == .OrSet
        {
            .asm.cmov(.Parity, wide, target, right)
        }

        .storePlace(inst.dst, target)
    }

    #[Swag.Inline]
    mtd const livesIn(value: u32, reg: Reg)->bool => .allocator.places[value] == reg and not .body.values[value].remat

    // Chooses between two floats without a jump, when the condition compares floats of the same type.
    mtd emitMaskedSelect(inst: *const Inst, at: u32)->bool
    {
        if inst.form == .SameFlags or not (inst.flags & .Fused)
        {
            return false
        }

        let compare = ref .body.insts[inst.c]
        if not (traits(compare.op) & .Float) or compare.type != inst.type
        {
            return false
        }

        // The scratch registers hold the mask and one value.
        let double     = inst.type == .F64
        let scratch    = .abi.floatScratch
        let target     = .floatTarget(inst.dst)
        let isInverted = (inst.flags & .Invert) == .Invert
        let yes        = isInverted ? inst.b : inst.a
        let no         = isInverted ? inst.a : inst.b
        let isPlain    = not (compare.flags & (.MemA | .MemB))
        let isMin      = yes == compare.a and no == compare.b
        let isMax      = yes == compare.b and no == compare.a
        let isExtreme  = compare.op == .LtF and isPlain and (isMin or isMax)
        if not isExtreme and not .isInRegister(yes) and not .isInRegister(no)
        {
            return false
        }

        // Another test can read the flags of this one. `at` is not in the block that is copied.
        if .isCopying or .sharesFlags(at)
        {
            discard .emitCondition(inst)
        }

        // `a < b ? a : b` is the minimum of the machine, which gives its second operand with a NaN or two
        // zeros. The maximum does the same for `b > a ? b : a`.
        if isExtreme
        {
            let left = .registerOf(yes, scratch)
            .asm.scalar(double, isMin ? 0x5D : 0x5F, target, left, .source(no, scratch + 1))
            .storePlace(inst.dst, target)
            return true
        }

        // Fill the scratch register with ones or zeros, then take the bits of either value.
        var code: u8
        switch compare.op
        {
        case .EqF: code = 0
        case .NeF: code = 4
        case .LtF: code = 1
        default:   code = 2
        }

        var left = scratch
        if compare.flags & .MemA
        {
            .asm.movFloat(double, scratch, memOperand(.addressOf(compare.c)))
        }
        else
        {
            left = .registerOf(compare.a, scratch)
        }

        let right = (compare.flags & .MemB) ? memOperand(.addressOf(compare.c)) : .source(compare.b, scratch + 1)
        .asm.vex(false, double ? .PF2 : .PF3, .Op0F, 0xC2, scratch, left, right, trail: 1)
        .asm.byte(code)
        let first  = .registerOf(no, scratch + 1)
        let second = .registerOf(yes, scratch + 1)
        .asm.vex(false, .P66, .Op0F3A, double ? 0x4B : 0x4A, target, first, regOperand(second))
        .asm.byte((scratch - FirstXmm) << 4)
        .storePlace(inst.dst, target)
        return true
    }

    mtd const isInRegister(value: u32)->bool => not .body.values[value].remat and .regOf(value) != NoReg

    // Returns whether an instruction after `at` reads the flags that the one there tests.
    mtd const sharesFlags(at: u32)->bool
    {
        const MaxDistance = 8_u32

        let end = .body.blocks[.block].end
        for i in at + 1 until Math.min(end, at + 1 + MaxDistance)
        {
            let next = ref .body.insts[i]
            if (next.op == .Select or next.op == .Branch) and next.form == .SameFlags
            {
                return true
            }

            if not .body.keepsFlags(next)
            {
                return false
            }
        }

        return true
    }

    mtd emitSelectFloat(inst: *const Inst, test: FlagTest)
    {
        let dst      = .regOf(inst.dst)
        let isSecond = dst != NoReg and .livesIn(inst.b, dst)
        let target   = isSecond ? .abi.floatScratch : .floatTarget(inst.dst)

        // Load the first value, and the second over it when the test fails.
        .load(target, inst.a)
        switch test.parity
        {
        case .Ignored:
            let done = .asm.skipIf(test.cond)
            .load(target, inst.b)
            .asm.bind(done)

        case .OrSet:
            let done = .asm.skipIf(test.cond)
            let nan  = .asm.skipIf(.Parity)
            .load(target, inst.b)
            .asm.bind(done)
            .asm.bind(nan)

        case .AndClear:
            let nan  = .asm.skipIf(.Parity)
            let done = .asm.skipIf(test.cond)
            .asm.bind(nan)
            .load(target, inst.b)
            .asm.bind(done)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitJump(target: u32, at: u32)
    {
        if target == .following()
        {
            return
        }

        // Test the condition of a loop at its end, unless it is a call, which costs much more than a jump. Return in place.
        let block = .body.blocks[target]
        let last  = .body.insts[block.end - 1].op
        let limit = last == .Branch and target <= .block and target ? 8_u32 : last == .Return ? 3 : 0
        if limit and
           not .isCopying and
           .codeCount(ref block, limit) <= limit and
           not .body.hasCall(target, target)
        {
            .copyBlock(target, at)
        }
        else if .isCopying or not .copyDispatch(target, at)
        {
            if .isLoopEnd(target)
            {
                .copyBlock(target, at)
            }
            else
            {
                .jumpTo(target, at)
            }
        }
    }

    // Writes `block` in place of a jump to it.
    mtd copyBlock(block, at: u32)
    {
        let info = .body.blocks[block]
        .isCopying = true
        .codeBlock = block
        .enterRegion(block)
        .moveLocals(block, false)
        for i in info.first until info.end
        {
            if i == info.end - 1
            {
                .moveLocals(block, true)
            }

            .emitInst(ref .body.insts[i], at)
        }

        .enterRegion(.block)
        .codeBlock = .block
        .isCopying = false
    }

    // Tells whether `block`, which comes later, is the short end of a loop around the current one that calls nothing.
    //
    // Each way through the loop then goes back to its start with one jump, which the processor foresees apart.
    mtd const isLoopEnd(block: u32)->bool
    {
        const MaxInsts = 5_u32
        let info = ref .body.blocks[block]
        let last = ref .body.insts[info.end - 1]
        if .isCopying or block <= .block or last.op != .Branch
        {
            return false
        }

        let start = Math.min(last.a, last.b)
        return start <= .block and
               Math.max(last.a, last.b) > block and
               .codeCount(info, MaxInsts) <= MaxInsts and
               not .body.hasCall(start, block)
    }

    // Counts the instructions of `block` that write code, up to a little more than `limit`.
    mtd const codeCount(block: *const Block, limit: u32)->u32
    {
        var count = 0_u32
        for i in block.first until block.end where .body.insts[i].op != .Nop or (.body.insts[i].flags & .Vector)
        {
            count += 1
            if count > limit
            {
                break
            }
        }

        return count
    }

    // Writes in place the few instructions that lead from `target` to a jump through a table in a loop,
    // and tells whether it did.
    //
    // An interpreter goes from one operation to the next without a jump between them, and the
    // processor predicts the operation that follows each one apart.
    mtd copyDispatch(target, at: u32)->bool
    {
        const MaxBlocks = 3_u64
        const MaxInsts  = 16_u32
        const MaxCopies = 64_u64

        if not .body.tables.count or .tableUses.count >= MaxCopies
        {
            return false
        }

        var chain: [MaxBlocks] u32
        var count = 0_u64
        var insts = 0_u32
        var block = target
        while true
        {
            if count == MaxBlocks or not .body.blocks[block].depth
            {
                return false
            }

            let info = .body.blocks[block]
            chain[count] = block
            count        += 1
            insts        += .codeCount(ref info, MaxInsts)
            if insts > MaxInsts
            {
                return false
            }

            for i in info.first until info.end where isCall(.body.insts[i].op) or .body.insts[i].op == .MemCopy
            {
                return false
            }

            let last = ref .body.insts[info.end - 1]
            if last.op == .Jump
            {
                if last.form == .Table
                {
                    break
                }

                block = last.a
            }
            else if last.op == .Branch
            {
                // The way that goes on in the loop is the one that ends it.
                block = .body.blocks[last.a].depth > .body.blocks[last.b].depth ? last.a : last.b
            }
            else
            {
                return false
            }
        }

        // Each block of the copy falls into the next one.
        .isCopying = true
        for i in count
        {
            let info = .body.blocks[chain[i]]
            .fallsInto = i + 1 < count ? chain[i + 1] : NoValue
            for k in info.first until info.end
            {
                .emitInst(ref .body.insts[k], at)
            }
        }

        .fallsInto = NoValue
        .isCopying = false
        return true
    }

    // Jumps where a table tells for an integer.
    mtd emitTableJump(inst: *const Inst, at: u32)
    {
        let asm   = ref .asm
        let table = .body.tables[inst.b]
        let size  = sizeLog2(inst.type)
        asm.need(128)
        let value = .registerOf(inst.c, R10)
        if table.first
        {
            asm.lea(size == 3, R10, Mem{base: value, disp: cast(s32, 0 - #wrap signExtend(inst.type, table.first))})
        }

        // The register can hold anything above the type.
        var index = table.first ? R10 : value
        if table.first or .body.values[inst.c].dirty
        {
            if size < 2
            {
                asm.extend(false, size, false, R10, regOperand(index))
            }
            else if index != R10
            {
                asm.mov(size == 3, R10, index)
            }

            index = R10
        }

        asm.aluImm(.Cmp, size == 3, regOperand(index), cast(s32, table.entryCount))
        .jumpIf(.AboveEqual, inst.a, at)

        // Where the table is will be known at the end of the function.
        if asm.isFixed
        {
            asm.loadZero(2, R10, Mem{index: index, scale: 2, fix: .FixedCode})
            .tableUses.add({asm.size(), inst.b})
            asm.rr(0, 0xFF, 0, 4, R10)
            return
        }

        asm.lea(true, R11, Mem{fix: .Label})
        discard asm.fixups.popBack()
        .tableUses.add({asm.size(), inst.b})
        asm.extendDword(R10, memOperand(Mem{base: R11, index: index, scale: 2}))
        asm.alu(.Add, true, R10, regOperand(R11))
        asm.rr(0, 0xFF, 0, 4, R10)
    }

    mtd emitBranch(inst: *const Inst, at: u32)
    {
        if inst.a == inst.b
        {
            .storeExits(inst.a)
            .emitJump(inst.a, at)
            return
        }

        var test = .emitCondition(inst)
        var yes  = inst.a
        var no   = inst.b
        let next = .following()

        // Fall into the next block, or else take a single jump to go around a loop.
        let hasExits = .hasExits(yes) or .hasExits(no)
        if hasExits ? .hasExits(yes) : yes == next or no != next and .isReturn(yes)
        {
            test = invertTest(test)
            yes  = inst.b
            no   = inst.a
        }

        switch test.parity
        {
        case .Ignored:
            .jumpIf(test.cond, yes, at)

        case .OrSet:
            .jumpIf(test.cond, yes, at)
            .jumpIf(.Parity, yes, at)

        case .AndClear:
            if hasExits
            {
                let nan = .asm.skipIf(.Parity)
                .jumpIf(test.cond, yes, at)
                .asm.bind(nan)
            }
            else
            {
                .jumpIf(.Parity, no, at)
                .jumpIf(test.cond, yes, at)
            }
        }

        .storeExits(no)
        if no != next
        {
            .jumpTo(no, at)
        }
    }

    mtd const isReturn(block: u32)->bool
    {
        return .body.insts[.body.blocks[block].end - 1].op == .Return
    }

    mtd jumpTo(block, at: u32)
    {
        if .endingOf(block) != NoValue
        {
            .asm.jumpTo(.Function, .endings[block])
            return
        }

        let label = .labels[block]
        if label != NoLabel
        {
            .asm.jumpBack(label)
            return
        }

        let isShort = .isNear(block, at)
        .asm.byte(isShort ? 0xEB : 0xE9)
        .addJump(block, isShort)
    }

    mtd jumpIf(cond: Cond, block, at: u32)
    {
        if .endingOf(block) != NoValue
        {
            .asm.jumpTo(cond, .Function, .endings[block])
            return
        }

        let label = .labels[block]
        let code  = cast(u8, cond)
        if label != NoLabel
        {
            let distance = cast(s64, label) - cast(s64, .asm.size() + 2)
            if fits8(distance)
            {
                .asm.byte(0x70 | code)
                .asm.byte(cast #wrap(u8, distance))
            }
            else
            {
                .asm.byte(0x0F)
                .asm.byte(0x80 | code)
                .asm.dword(label - #wrap (.asm.size() + 4))
            }

            return
        }

        let isShort = .isNear(block, at)
        if isShort
        {
            .asm.byte(0x70 | code)
        }
        else
        {
            .asm.byte(0x0F)
            .asm.byte(0x80 | code)
        }

        .addJump(block, isShort)
    }

    mtd addJump(block: u32, isShort: bool)
    {
        if isShort
        {
            .asm.byte(0)
        }
        else
        {
            .asm.dword(0)
        }

        .jumps.add(BlockJump{.asm.size(), block, isShort})
    }

    // Guesses whether `block`, not written yet, is close enough for a short jump.
    mtd isNear(block, at: u32)->bool
    {
        const NearBytes = 112_u32
        if .longJumps
        {
            return false
        }

        // The jumps keep their order when the function is written again.
        if .nextFar < .farJumps.count and .farJumps[.nextFar] == .jumps.count
        {
            .nextFar += 1
            return false
        }

        let start = .isWrittenLate(block) and not .isWrittenLate(.block) ? cast(u32, .body.insts.count) : .body.blocks[block].first
        return .reach[start] - .reach[at] <= NearBytes
    }

    // Guesses the size of the code, to know which jumps are short.
    mtd guessSizes()
    {
        .reach.clear()
        .reach.resize(.body.insts.count + 1)
        var total = 0_u32
        for ref inst, i in .body.insts
        {
            .reach[i] = total
            total     += .guessSize(inst)
        }

        .reach[.body.insts.count] = total
    }

    mtd const guessSize(inst: *const Inst)->u32
    {
        switch inst.op
        {
        case .Nop:                                                     return (inst.flags & .Vector) ? 160 : 0
        case .Select:                                                  return 12
        case .Packed:                                                  return 8
        case .Branch:                                                  return 7
        case .Return:                                                  return 12
        case .Store:                                                   return (inst.flags & .ImmB) ? 7 : 4
        case .Call, .CallHost, .CallIndirect:                          return 5 + 3 * cast(u32, inst.imm)
        case .MemCopy:                                                 return inst.imm > MaxInlineBytes ? 24 : 6 + cast(u32, inst.imm)
        case .MemZero:                                                 return inst.imm > MaxInlineBytes ? 24 : 8 + cast(u32, inst.imm / 2)
        case .MemEqual:                                                return 20
        case .LoadThread:                                              return 5
        case .DivS, .DivU, .RemS, .RemU:                               return 16
        case .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicCompare:        return 20
        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU, .EqF, .NeF, .LtF, .LeF: return (inst.flags & .Fused) ? 0 : 10
        default:                                                       break
        }

        return (inst.flags & .Fused) ? 0 : 4
    }
}

// Conversions.
private impl Emitter
{
    mtd emitExtendSigned(inst: *const Inst)
    {
        let from   = sizeLog2(.typeOf(inst.a))
        let target = .intTarget(inst.dst)
        let source = (inst.flags & .MemA) ? memOperand(.addressOf(inst.c)) : .source(inst.a, R11)
        if from == 2
        {
            .asm.extendDword(target, source)
        }
        else
        {
            .asm.extend(true, from, inst.type == .I64, target, source)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitExtendUnsigned(inst: *const Inst)
    {
        let from   = .typeOf(inst.a)
        let target = .intTarget(inst.dst)
        let place  = .allocator.places[inst.dst]
        if from == .I32 and
           place >= 32 and
           place == .allocator.places[inst.a] and
           not .body.values[inst.a].remat and
           .allocator.isWidened(inst.a)
        {
            return
        }

        let source = .source(inst.a, target)
        if source.reg == NoReg
        {
            .asm.loadZero(sizeLog2(from), target, source.mem)
        }
        else if not .body.values[inst.a].dirty
        {
            // Every write already cleared the high bits.
            .loadOperand(target, source, .I32)
        }
        else if from == .I32
        {
            .asm.mov(false, target, source.reg)
        }
        else
        {
            .asm.extend(false, sizeLog2(from), false, target, source)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitTruncate(inst: *const Inst)
    {
        // The low bits are already there. Writing them alone would make a wide read that follows wait for them.
        let place = .allocator.places[inst.dst]
        if place >= 32 and
           place != NoPlace and
           place == .allocator.places[inst.a] and
           not .body.values[inst.a].remat and
           not .allocator.isWidened(inst.dst)
        {
            return
        }

        let source = .source(inst.a, R10)
        if source.reg != NoReg
        {
            .storePlace(inst.dst, source.reg)
            return
        }

        let target = .intTarget(inst.dst)
        .loadOperand(target, source, .I32)
        .storePlace(inst.dst, target)
    }

    mtd emitIntToFloat(inst: *const Inst)
    {
        let asm      = ref .asm
        let double   = inst.type == .F64
        let from     = .typeOf(inst.a)
        let isSigned = inst.op == .IntToFloatS
        let target   = .floatTarget(inst.dst)

        // The conversion only writes the low bits: clear the others to forget what they depend on.
        if isSigned and (from == .I32 or from == .I64)
        {
            let source = .source(inst.a, R10)
            asm.clearFloat(target)
            asm.toFloat(double, from == .I64, target, source)
            .storePlace(inst.dst, target)
            return
        }

        if from == .I32
        {
            .load(R10, inst.a)
            asm.mov(false, R10, R10)
        }
        else
        {
            .loadExtended(R10, inst.a, isSigned)
        }

        asm.clearFloat(target)
        if from != .I64
        {
            asm.toFloat(double, from == .I32, target, regOperand(R10))
            .storePlace(inst.dst, target)
            return
        }

        // A 32-bit result is rounded from the 64-bit one.
        // Halve what does not fit a signed integer, keeping the lost bit for the rounding.
        asm.testSelf(3, R10)
        let isLarge = asm.skipIf(.Sign)
        asm.toFloat(true, true, target, regOperand(R10))
        let done = asm.skip()
        asm.bind(isLarge)
        asm.mov(true, R11, R10)
        asm.shiftImm(.Shr, true, regOperand(R10), 1)
        asm.aluImm(.And, false, regOperand(R11), 1)
        asm.alu(.Or, true, R10, regOperand(R11))
        asm.toFloat(true, true, target, regOperand(R10))
        asm.scalar(true, 0x58, target, target, regOperand(target))
        asm.bind(done)
        if not double
        {
            asm.scalar(true, 0x5A, target, target, regOperand(target))
        }

        .storePlace(inst.dst, target)
    }

    mtd emitFloatToInt(inst: *const Inst)
    {
        let asm    = ref .asm
        let from   = .typeOf(inst.a)
        let double = from == .F64
        let target = .intTarget(inst.dst)
        if inst.op == .FloatToIntS or inst.type != .I64
        {
            // Every unsigned integer of 32 bits fits a signed one of 64.
            let wide = inst.type == .I64 or (inst.op == .FloatToIntU and inst.type == .I32)
            asm.toInteger(double, wide, target, .source(inst.a, R11))
            .storePlace(inst.dst, target)
            return
        }

        let scratch = .abi.floatScratch
        let limit   = memOperand(.poolMem(double ? 0x43E0_0000_0000_0000 : 0x5F00_0000))
        .load(scratch, inst.a)
        asm.ucomis(double, scratch, limit)
        let isLarge = asm.skipIf(.AboveEqual)
        asm.toInteger(double, true, target, regOperand(scratch))
        let done = asm.skip()
        asm.bind(isLarge)
        asm.scalar(double, 0x5C, scratch, scratch, limit)
        asm.toInteger(double, true, target, regOperand(scratch))

        // Flip the highest bit back.
        asm.op(0, 0x1BA, 0x48, 7, regOperand(target), 1)
        asm.byte(63)
        asm.bind(done)
        .storePlace(inst.dst, target)
    }

    mtd emitBitCast(inst: *const Inst)
    {
        let from = isFloat(.typeOf(inst.a))
        let into = isFloat(inst.type)
        let wide = sizeLog2(inst.type) == 3
        if from == into
        {
            .emitCopy(inst.dst, inst.a)
        }
        else if into
        {
            let target = .floatTarget(inst.dst)
            .asm.movToFloat(wide, target, .source(inst.a, R10))
            .storePlace(inst.dst, target)
        }
        else
        {
            let target = .intTarget(inst.dst)
            let source = .source(inst.a, .abi.floatScratch)
            if source.reg == NoReg
            {
                .asm.loadZero(wide ? 3 : 2, target, source.mem)
            }
            else
            {
                .asm.movFromFloat(wide, regOperand(target), source.reg)
            }

            .storePlace(inst.dst, target)
        }
    }
}

// Memory.
private impl Emitter
{
    mtd emitLoad(inst: *const Inst)
    {
        let mem = .addressOf(inst.c, isLast: true)
        if inst.type >= .V128
        {
            let target = .floatTarget(inst.dst)
            .moveVector(inst.type, target, memOperand(mem))
            .storePlace(inst.dst, target)
        }
        else if isFloat(inst.type)
        {
            let target = .floatTarget(inst.dst)
            .asm.movFloat(inst.type == .F64, target, memOperand(mem))
            .storePlace(inst.dst, target)
        }
        else
        {
            let target = .intTarget(inst.dst)
            .asm.loadZero(sizeLog2(inst.type), target, mem)
            if inst.form == .SwapBytes
            {
                .asm.swapBytes(sizeLog2(inst.type), target)
            }

            .storePlace(inst.dst, target)
        }
    }

    mtd emitStore(inst: *const Inst)
    {
        let mem = .addressOf(inst.c)
        if inst.form == .Update
        {
            .emitUpdate(inst, mem)
            return
        }

        if inst.flags & .ImmB
        {
            .asm.storeImm(sizeLog2(inst.type), mem, cast(s32, cast #bit(s64, inst.imm)))
            return
        }

        if inst.form == .SwapBytes
        {
            .load(R10, inst.b)
            .asm.swapBytes(sizeLog2(inst.type), R10)
            .asm.store(sizeLog2(inst.type), mem, R10)
            return
        }

        let float   = isInXmm(inst.type)
        let scratch = float ? .abi.floatScratch : R10
        var value   = .body.values[inst.b].remat ? NoReg : .regOf(inst.b)
        if value == NoReg
        {
            value = scratch
            .load(value, inst.b)
        }

        if inst.type >= .V128
        {
            .storeVector(inst.type, mem, value)
        }
        else if float
        {
            .asm.storeFloat(inst.type == .F64, mem, value)
        }
        else
        {
            .asm.store(sizeLog2(inst.type), mem, value)
        }
    }

    // Changes the integer at `mem`.
    mtd emitUpdate(inst: *const Inst, mem: Mem)
    {
        let size = sizeLog2(inst.type)
        let op   = cast #bit(IrOp, inst.width)
        let what = op == .Add ? Alu.Add : op == .Sub ? Alu.Sub : op == .And ? Alu.And : op == .Or ? Alu.Or : Alu.Xor
        if inst.flags & .ImmB
        {
            .asm.updateImm(what, size, mem, cast(s32, cast #bit(s64, inst.imm)))
            return
        }

        var value = .body.values[inst.b].remat ? NoReg : .regOf(inst.b)
        if value == NoReg
        {
            value = R10
            .load(value, inst.b)
        }

        .asm.update(what, size, mem, value)
    }

    mtd emitAddress(inst: *const Inst)
    {
        let target = .intTarget(inst.dst)
        let mem    = .addressOf(inst.c)
        let isSum  = mem.fix == .None and not mem.scale and mem.base != NoReg
        if isSum and mem.base == target and mem.index != target and (mem.index == NoReg or not mem.disp)
        {
            // Adding in place is shorter.
            if mem.index != NoReg
            {
                .asm.alu(.Add, true, target, regOperand(mem.index))
            }
            else if mem.disp
            {
                .asm.aluImm(.Add, true, regOperand(target), mem.disp)
            }
        }
        else
        {
            .asm.lea(true, target, mem)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitMemCopy(inst: *const Inst)
    {
        if inst.imm > MaxInlineBytes
        {
            .emitLargeCopy(inst)
            return
        }

        var offset = 0_u32
        let count  = cast(u32, inst.imm)
        let isWide = .isWideMove(inst)
        for k in (isWide ? 0 : 1) until 6
        {
            let size = 32_u32 >> k
            while offset + size <= count
            {
                .copyPiece(inst, offset, size)
                offset += size
            }

            // Finish with a piece that overlaps the previous one.
            if offset < count and count >= size
            {
                .copyPiece(inst, count - size, size)
                offset = count
            }
        }

        if isWide
        {
            .endWideMove()
        }
    }

    // Tells whether an instruction works on 32 bytes at a time in place.
    //
    // It is the case for constants and zeros only: what the program has just written comes from narrower stores, which
    // a wide load would wait for.
    mtd const isWideMove(inst: *const Inst)->bool
    {
        return (inst.op == .MemZero or inst.op == .MemCopy and .body.addresses[inst.a].kind == .Data) and
               inst.imm >= VectorBytes and
               inst.imm <= MaxInlineBytes and
               not .body.hasWide and
               .body.vectorLoops.isEmpty()
    }

    // Clears the high half of the registers, unless the next instruction does it.
    mtd endWideMove()
    {
        // The place of an instruction is not known in the copy of a block.
        let end = .isCopying ? 0 : .body.blocks[.codeBlock].end
        for i in .current + 1 until Math.max(end, .current + 1) where .body.insts[i].op != .Nop
        {
            if .isWideMove(ref .body.insts[i])
            {
                return
            }

            break
        }

        .asm.clearHighVectors()
    }

    // Returns whether the only way from the current instruction goes to another vector loop, without a call.
    mtd goesToVectors()->bool
    {
        const MostSteps = 64_u32

        // The place of an instruction is not known in the copy of a block.
        var at = .current + 1
        for MostSteps where not .isCopying and at < .body.insts.count
        {
            let inst = ref .body.insts[at]
            if inst.flags & .Vector and inst.form == .Setup
            {
                return true
            }

            if inst.op == .Jump and inst.form != .Table
            {
                at = .body.blocks[inst.a].first
                continue
            }

            // What has no trait or writes memory can call something.
            let isPlain = inst.op == .Store or
                          (inst.op == .Nop and not (inst.flags & .Vector)) or
                          (traits(inst.op) != .Zero and not (traits(inst.op) & .Writes))
            if not isPlain
            {
                return false
            }

            at += 1
        }

        return false
    }

    mtd copyPiece(inst: *const Inst, offset, size: u32)
    {
        let scratch = .abi.floatScratch
        var from    = .addressOf(inst.a)
        from.disp += cast(s32, offset)
        switch size
        {
        case 32: .asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(from))
        case 16: .asm.loadVector(scratch, from)
        case 8:  .asm.movFloat(true, scratch, memOperand(from))
        case 4:  .asm.movFloat(false, scratch, memOperand(from))
        default: .asm.loadZero(size == 2 ? 1 : 0, R10, from)
        }

        // The second address may need the register that holds a small piece.
        let isKept = size <= 2 and .needsBothScratch(inst.c)
        if isKept
        {
            .asm.movToFloat(false, scratch, regOperand(R10))
        }

        var into = .addressOf(inst.c)
        into.disp += cast(s32, offset)
        if isKept
        {
            .asm.movFromFloat(false, regOperand(R10), scratch)
        }

        switch size
        {
        case 32: .asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(into))
        case 16: .asm.storeVector(into, scratch)
        case 8:  .asm.storeFloat(true, into, scratch)
        case 4:  .asm.storeFloat(false, into, scratch)
        default: .asm.store(size == 2 ? 1 : 0, into, R10)
        }
    }

    // Copies or clears 128 bytes or more, 32 at a time: the string instructions take long to start. `Rdi` is the
    // place to write, `Rsi` the one to read, and `Rcx` the number of bytes.
    mtd emitMoveBytes(isCopy: bool)
    {
        let asm     = ref .asm
        let scratch = .abi.floatScratch

        #[Swag.Macro]
        func move(asm: *Assembler, scratch: Reg, isCopy: bool, index: Reg)
        {
            for i in 4
            {
                let disp = cast(s32, i * VectorBytes)
                if isCopy
                {
                    asm.vex(true, .None, .Op0F, 0x10, scratch, NoReg, memOperand(Mem{base: Rsi, index: index, disp: disp}))
                }

                asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(Mem{base: Rdi, index: index, disp: disp}))
            }
        }

        if isCopy
        {
            asm.lea(true, Rsi, Mem{base: Rsi, index: Rcx, disp: -cast(s32, MoveBlockBytes)})
        }
        else
        {
            .clearVector(scratch)
        }

        asm.lea(true, Rdi, Mem{base: Rdi, index: Rcx, disp: -cast(s32, MoveBlockBytes)})
        asm.op(0, 0xF7, 0x48, 3, regOperand(Rcx))
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, MoveBlockBytes))
        let start = asm.size()
        move(asm, scratch, isCopy, Rcx)
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, MoveBlockBytes))
        let end = asm.skipIf(.Less)
        asm.code.storage()[end - 1] = cast #bit (u8, cast(s8, cast(s32, start) - cast(s32, end)))

        // The last block overlaps what is already done.
        move(asm, scratch, isCopy, NoReg)
        asm.clearHighVectors()
    }

    // Copies or clears `size` bytes, whose places are in the registers of [[emitMoveBytes]].
    mtd emitVectorMove(size: u64, isCopy: bool)
    {
        .asm.movImm(Rcx, size)
        if .isNative
        {
            .asm.callTo(.Label, cast(u8, isCopy ? Routine.Copy : Routine.Clear))
        }
        else
        {
            .emitMoveBytes(isCopy)
        }
    }

    mtd emitLargeCopy(inst: *const Inst)
    {
        let asm     = ref .asm
        let scratch = .abi.floatScratch
        asm.lea(true, R10, .addressOf(inst.c))
        asm.movToFloat(true, scratch, regOperand(R10))
        asm.lea(true, Rsi, .addressOf(inst.a))
        asm.movFromFloat(true, regOperand(Rdi), scratch)
        if inst.imm <= MaxVectorBytes
        {
            .emitVectorMove(inst.imm, true)
            return
        }

        asm.movImm(Rcx, inst.imm / 8)
        asm.byte(0xF3)
        asm.byte(0x48)
        asm.byte(0xA5)

        let rest = cast(s32, inst.imm & 7)
        if rest
        {
            asm.loadZero(3, R10, Mem{base: Rsi, disp: rest - 8})
            asm.store(3, Mem{base: Rdi, disp: rest - 8}, R10)
        }
    }

    // Compares two ranges with the widest pieces that fit, the last one over the end of the one before.
    // `Rsi` and `Rdi` hold the ranges, and `Rcx` their size when it is not known.
    mtd emitMemEqual(inst: *const Inst, at: u32)
    {
        const MaxUnrolled = 4 * VectorBytes

        let asm     = ref .asm
        let isKnown = cast(bool, inst.flags & .ImmB)
        .load(R10, inst.a)
        .load(R11, inst.b)
        if not isKnown
        {
            .load(Rcx, inst.c)
        }

        asm.mov(true, Rsi, R10)
        asm.mov(true, Rdi, R11)
        if isKnown
        {
            let size = inst.imm
            if size > MaxUnrolled
            {
                let last = cast(s64, size - VectorBytes)
                asm.movImm(Rcx, cast #bit (u64, -last))
                .addTo(Rsi, last)
                .addTo(Rdi, last)
                .patchHere(.emitEqualVectors())
            }
            else if size >= VectorBytes
            {
                .emitEqualMask(R10, true, 0)
                var at = cast(s32, VectorBytes)
                while at < cast(s32, size)
                {
                    .emitEqualMask(R11, true, Swag.min(at, cast(s32, size - VectorBytes)))
                    asm.alu(.And, false, R10, regOperand(R11))
                    at += cast(s32, VectorBytes)
                }

                asm.aluImm(.Cmp, false, regOperand(R10), -1)
            }
            else if not size
            {
                asm.alu(.Cmp, true, Rcx, regOperand(Rcx))
            }
            else
            {
                var log2 = 4_u8
                while log2 and (1_u64 << log2) > size
                {
                    log2 -= 1
                }

                .emitEqualEnds(log2, Mem{base: Rsi, disp: cast(s32, size) - (1 << log2)}, Mem{base: Rdi, disp: cast(s32, size) - (1 << log2)})
            }
        }
        else if .isNative
        {
            asm.callTo(.Label, cast(u8, Routine.Equal))
        }
        else
        {
            .emitEqualBytes()
        }

        if isKnown and inst.imm >= VectorBytes
        {
            asm.clearHighVectors()
        }

        if .isTestedNext(inst, at)
        {
            .equalValue = inst.dst
            if .body.values[inst.dst].uses == 1
            {
                return
            }
        }

        let target = .intTarget(inst.dst)
        asm.setcc(.Equal, target)
        asm.extend(false, 0, false, target, regOperand(target))
        .storePlace(inst.dst, target)
    }

    // Returns whether the branch that ends the block can read the flags that `inst`, at `at`, leaves.
    mtd const isTestedNext(inst: *const Inst, at: u32)->bool
    {
        // The place of an instruction is not known in the copy of a block.
        if .isCopying or not .allocator.transfers.isEmpty() and .allocator.transferOf[.block] != NoValue
        {
            return false
        }

        var next = at + 1
        while .body.insts[next].op == .Nop and .body.insts[next].flags == .Zero
        {
            next += 1
        }

        let last = ref .body.insts[next]
        return last.op == .Branch and
               not (last.flags & .Fused) and
               last.form == .None and
               last.a != last.b and
               last.c == inst.dst
    }

    // Compares `Rcx` bytes at `Rsi` and `Rdi`, and tells by the zero flag whether they are the same.
    mtd emitEqualBytes()
    {
        let asm = ref .asm
        asm.aluImm(.Cmp, true, regOperand(Rcx), cast(s32, VectorBytes))
        let isSmall = asm.skipIf(.Below)
        asm.lea(true, Rsi, Mem{base: Rsi, index: Rcx, disp: -cast(s32, VectorBytes)})
        asm.lea(true, Rdi, Mem{base: Rdi, index: Rcx, disp: -cast(s32, VectorBytes)})
        asm.op(0, 0xF7, 0x48, 3, regOperand(Rcx))
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, VectorBytes))
        .patchHere(.emitEqualVectors())
        asm.clearHighVectors()
        asm.byte(0xE9)
        asm.dword(0)
        let done = asm.size()
        asm.bind(isSmall)
        var ends: [5] u32
        for k in 5
        {
            let log2 = cast(u8, 4 - k)
            let size = 1_s32 << log2
            asm.aluImm(.Cmp, true, regOperand(Rcx), size)
            let next = asm.skipIf(.Below)
            .emitEqualEnds(log2, Mem{base: Rsi, index: Rcx, disp: -size}, Mem{base: Rdi, index: Rcx, disp: -size})
            asm.byte(0xE9)
            asm.dword(0)
            ends[k] = asm.size()
            asm.bind(next)
        }

        // Nothing to compare.
        asm.alu(.Cmp, true, Rcx, regOperand(Rcx))
        for end in ends
        {
            .patchHere(end)
        }

        .patchHere(done)
    }

    mtd patchHere(end: u32) { .patch(end, .asm.size()) }

    mtd addTo(reg: Reg, amount: s64)
    {
        if amount <= Swag.S32.Max
        {
            .asm.aluImm(.Add, true, regOperand(reg), cast(s32, amount))
        }
        else
        {
            .asm.movImm(R10, cast #bit (u64, amount))
            .asm.alu(.Add, true, reg, regOperand(R10))
        }
    }

    // Compares vectors up to the last ones, at `Rsi` and `Rdi`. `Rcx` is the offset of the first ones from
    // them, zero or less. Returns the jump to take when two of them differ; the flags tell it.
    mtd emitEqualVectors()->u32
    {
        let asm   = ref .asm
        let start = asm.size()
        .emitEqualMask(R10, true, 0, Rcx)
        asm.aluImm(.Cmp, false, regOperand(R10), -1)
        asm.byte(0x0F)
        asm.byte(0x80 | cast(u8, Cond.NotEqual))
        asm.dword(0)
        let differs = asm.size()
        asm.aluImm(.Add, true, regOperand(Rcx), cast(s32, VectorBytes))
        let end = asm.skipIf(.Less)
        asm.code.storage()[end - 1] = cast #bit (u8, cast(s8, cast(s32, start) - cast(s32, end)))
        .emitEqualMask(R10, true, 0)
        asm.aluImm(.Cmp, false, regOperand(R10), -1)
        return differs
    }

    // Sets one bit of `dst` for each byte that is the same.
    mtd emitEqualMask(dst: Reg, isWide: bool, disp: s32, index: Reg = NoReg)
    {
        .emitEqualMask(dst, isWide, Mem{base: Rsi, index: index, disp: disp}, Mem{base: Rdi, index: index, disp: disp})
    }

    mtd emitEqualMask(dst: Reg, isWide: bool, left, right: Mem)
    {
        let scratch = .abi.floatScratch
        .asm.vex(isWide, .None, .Op0F, 0x10, scratch, NoReg, memOperand(left))
        .asm.vex(isWide, .P66, .Op0F, 0x74, scratch, scratch, memOperand(right))
        .asm.vex(isWide, .P66, .Op0F, 0xD7, dst, NoReg, regOperand(scratch))
    }

    // Compares `1 << log2` bytes at the start of the ranges and at `left` and `right`.
    mtd emitEqualEnds(log2: u8, left, right: Mem)
    {
        let asm = ref .asm
        if log2 == 4
        {
            .emitEqualMask(R10, false, 0)
            .emitEqualMask(R11, false, left, right)
            asm.alu(.And, false, R10, regOperand(R11))
            asm.aluImm(.Cmp, false, regOperand(R10), 0xFFFF)
            return
        }

        asm.loadZero(log2, R10, Mem{base: Rsi})
        asm.loadZero(log2, R11, left)
        asm.loadZero(log2, Rsi, Mem{base: Rdi})
        asm.loadZero(log2, Rcx, right)
        asm.alu(.Xor, true, R10, regOperand(Rsi))
        asm.alu(.Xor, true, R11, regOperand(Rcx))
        asm.alu(.Or, true, R10, regOperand(R11))
    }

    mtd emitMemZero(inst: *const Inst)
    {
        let asm = ref .asm
        var mem = .addressOf(inst.c)
        if inst.imm > MaxInlineBytes and inst.imm <= MaxVectorBytes
        {
            asm.lea(true, Rdi, mem)
            .emitVectorMove(inst.imm, false)
            return
        }

        if inst.imm > MaxInlineBytes
        {
            asm.lea(true, Rdi, mem)
            asm.movImm(Rax, 0)
            asm.movImm(Rcx, inst.imm / 8)
            asm.byte(0xF3)
            asm.byte(0x48)
            asm.byte(0xAB)

            let rest = cast(s32, inst.imm & 7)
            if rest
            {
                asm.store(3, Mem{base: Rdi, disp: rest - 8}, Rax)
            }

            return
        }

        let scratch = .abi.floatScratch
        let first   = mem.disp
        let count   = cast(u32, inst.imm)
        if count >= 16
        {
            asm.clearFloat(scratch)
        }

        func clear(asm: *Assembler, mem: Mem, size: u32, scratch: Reg)
        {
            switch size
            {
            case 32: asm.vex(true, .None, .Op0F, 0x11, scratch, NoReg, memOperand(mem))
            case 16: asm.storeVector(mem, scratch)
            case 8:  asm.storeImm(3, mem, 0)
            case 4:  asm.storeImm(2, mem, 0)
            case 2:  asm.storeImm(1, mem, 0)
            default: asm.storeImm(0, mem, 0)
            }
        }

        var offset = 0_u32
        let isWide = .isWideMove(inst)
        for k in (isWide ? 0 : 1) until 6
        {
            let size = 32_u32 >> k
            while offset + size <= count
            {
                mem.disp = first + cast(s32, offset)
                clear(asm, mem, size, scratch)
                offset += size
            }

            if offset < count and count >= size
            {
                mem.disp = first + cast(s32, count - size)
                clear(asm, mem, size, scratch)
                offset = count
            }
        }

        if isWide
        {
            .endWideMove()
        }
    }
}

// Calls.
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

// Vector loops.
private impl Emitter
{
    mtd emitVector(inst: *const Inst)
    {
        if inst.form == .Pack
        {
            .emitPack(inst)
            return
        }

        let loop  = ref .body.vectorLoops[inst.a]
        let count = loop.end - loop.first
        .asm.need((count + 2) * 8 * MaxVectors * MaxInstruction)
        switch inst.form
        {
        case .Setup:

            // What goes to the frame passes through a register that nothing uses yet.
            for i in loop.first until loop.end where .body.vectorOps[i].isPooled and .body.vectorOps[i].shape == .Broadcast
            {
                let op  = ref .body.vectorOps[i]
                let reg = cast(u8, Math.trailingZeros(loop.clobbers))
                .broadcast(reg, op.address, op.type)
                .asm.vex(true, .None, .Op0F, 0x11, reg, NoReg, .vectorOperand(i, 0))
            }

            for i in loop.first until loop.end
            {
                .emitVectorSetup(ref .body.vectorOps[i], loop.copies)
            }

        case .Step:

            // Without a copy, work on the low halves. The high ones are cleared, and add nothing to a total.
            //
            // When wide lanes are in order, their first registers hold the first lanes, and are whole.
            let isHalf = inst.position == 0
            .isFewer = isHalf
            for i in loop.first until loop.end where .body.vectorOps[i].isInterleaved
            {
                .isFewer = false
            }

            for i in loop.first until loop.end
            {
                .isHalfStep = isHalf and not (.isFewer and .body.vectorOps[i].level > 0)
                .emitVectorStep(ref .body.vectorOps[i], Math.max(inst.position, 1))
            }

            // Everything read the numbers of the iterations. The last step has no other after it.
            let isLast = inst.position != loop.copies
            for i in loop.first until loop.end where not isLast and .body.vectorOps[i].shape == .Index
            {
                let op   = ref .body.vectorOps[i]
                let code = vectorCodeOf(.Add, op.type)
                let step = regOperand(.body.vectorOps[op.b].regs[0])
                for c in op.registers(loop.copies)
                {
                    .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), op.regs[c], op.regs[c], step)
                }
            }

        case .Total:
            let op = ref .body.vectorOps[inst.position]
            if op.b != NoValue
            {
                .emitSearchTotal(loop, op, inst.dst)
            }
            else
            {
                .emitVectorTotal(op, loop.copies, inst.dst)
            }

        case .Found:

            // The code of the element ends with the iteration in this register.
            let target = .intTarget(inst.dst)
            .asm.vex(false, .P66, .Op0F, 0x7E, loop.spares[1], NoReg, regOperand(target))
            .storePlace(inst.dst, target)

        case .Leave:
            if not .goesToVectors()
            {
                .asm.clearHighVectors()
            }

        default:
            break
        }
    }

    // Fills the registers of an operation whose result lives through the loop.
    mtd emitVectorSetup(op: *const VectorOp, copies: u32)
    {
        let asm = ref .asm
        let dst = op.regs[0]
        switch op.shape
        {
        case .Constant:
            if op.isPooled
            {
                return
            }

            if op.imm == Swag.U64.Max
            {
                asm.vex(true, .P66, .Op0F, 0x76, dst, dst, regOperand(dst))
            }
            else if op.imm
            {
                asm.vex(true, .P66, .Op0F38, 0x59, dst, NoReg, memOperand(.poolMem(op.imm)))
            }
            else
            {
                .clearVector(dst)
            }

        case .Broadcast:
            if not op.isPooled
            {
                .broadcast(dst, op.address, op.type)
            }

        case .Index:

            // The bytes 0, 1, 2 and so on, extended.
            let lanes = VectorBytes >> sizeLog2(op.type)
            for c in op.registers(copies)
            {
                let bytes = 0x0706_0504_0302_0100_u64 + #wrap repeatLane(.I8, c * lanes)
                asm.vex(true, .P66, .Op0F38, op.type == .I64 ? 0x32 : 0x31, op.regs[c], NoReg, memOperand(.poolMem(bytes)))
            }

        case .Accumulator:
            for c in op.registers(copies)
            {
                let reg = op.regs[c]
                if op.scalar == NoValue
                {
                    if op.isSplit
                    {
                        .clearVector(reg)
                    }
                    else
                    {
                        asm.vex(true, .P66, .Op0F, 0x76, reg, reg, regOperand(reg))
                    }
                }
                else if not op.isSplit
                {
                    if c
                    {
                        asm.vex(true, .None, .Op0F, 0x28, reg, NoReg, regOperand(dst))
                    }
                    else
                    {
                        .broadcast(reg, op.address, op.type)
                    }
                }
                else if c
                {
                    .clearVector(reg)
                }
                else
                {
                    let isWide = op.type == .I64
                    .loadExtended(R10, op.address, false)
                    asm.vex(false, .P66, .Op0F, 0x6E, reg, NoReg, regOperand(R10), w: isWide)
                }
            }

        default:
            break
        }
    }

    mtd clearVector(reg: Reg)
    {
        .asm.vex(false, .None, .Op0F, 0x57, reg, reg, regOperand(reg))
    }

    // Puts scalar `value` in every lane of `dst`.
    mtd broadcast(dst: Reg, value: u32, type: IrType)
    {
        let size = sizeLog2(type)
        var from = .source(value, R10)
        if from.reg != NoReg and not isXmm(from.reg)
        {
            .asm.vex(false, .P66, .Op0F, 0x6E, dst, NoReg, from, w: size == 3)
            from = regOperand(dst)
        }

        .asm.vex(true, .P66, .Op0F38, SpreadCodes[size], dst, NoReg, from)
    }

    // Returns part `c` of the result of operation `index`, or the memory that holds what is the same through the loop.
    mtd vectorOperand(index, c: u32)->Operand
    {
        let op = ref .body.vectorOps[index]
        if op.isPooled and op.shape == .Broadcast
        {
            return memOperand(Mem{base: Rsp, disp: .homeBase + cast(s32, op.imm) * VectorBytes})
        }

        return op.isPooled ? memOperand(.poolVector([op.imm, op.imm, op.imm, op.imm])) : regOperand(op.register(c))
    }

    mtd emitVectorStep(op: *const VectorOp, copies: u32)
    {
        let asm = ref .asm
        let ops = .body.vectorOps.storage()
        var mem: Mem
        if op.shape == .Load or
           op.shape == .Spread or
           op.shape == .Fetch or
           op.shape == .Store or
           (op.shape == .Pick and op.a == NoValue)
        {
            // Nothing uses it any more.
            if op.address == NoValue
            {
                return
            }

            mem = .addressOf(op.address)
        }

        let registers = op.registers(copies) >> (.isFewer and op.level ? 1_u32 : 0)
        if op.shape == .Store and op.from != op.type
        {
            .emitNarrowStore(op, registers, mem)
            return
        }

        for c in registers
        {
            let dst = op.regs[c]
            let a   = op.a == NoValue or op.shape == .Widen or op.shape == .Narrow ? NoReg : ops[op.a].register(c)
            switch op.shape
            {
            case .Constant, .Broadcast, .Accumulator, .Index:
                return

            case .Widen:
                if not (c & 1)
                {
                    .emitWiden(op, c)
                }

            case .Narrow:
                .emitNarrow(op, c)

            case .Accumulate:

                // The operand can have fewer registers than the total, or the other way round.
                let total = ref ops[op.a]
                let into  = total.regs[c]
                asm.vex(true, op.code.prefix, op.code.map, cast(u8, op.code.opcode), into, into, regOperand(ops[op.b].register(c)))

            case .Keep:
                let into = ops[op.a].regs[c]
                let new  = ops[op.b].register(c)
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x4C, into, op.isSigned ? new : into, regOperand(op.isSigned ? into : new))
                asm.byte((ops[op.c].register(c) - FirstXmm) << 4)

            case .Load:
                if op.c != NoValue
                {
                    let mask = ops[op.c].register(c)
                    asm.vex(true, .P66, .Op0F38, 0x8C, dst, mask, memOperand(mem), w: sizeLog2(op.type) == 3)
                }
                else
                {
                    .emitVectorLoad(op, dst, mem)
                }

                mem.disp += cast(s32, VectorBytes >> (sizeLog2(op.type) - sizeLog2(op.from)))

            case .Spread:

                // The high lanes of a half would change a total.
                asm.vex(not .isHalfStep, .P66, .Op0F38, SpreadCodes[sizeLog2(op.from)], dst, NoReg, memOperand(mem))
                if op.type != op.from
                {
                    .emitExtension(op, dst, regOperand(dst))
                }

            case .Pick:
                if op.a == NoValue
                {
                    .emitFetch(op, c, op.registers(copies), mem)
                }

                .emitPick(op, c, op.registers(copies), op.a == NoValue ? dst : a)

            case .Fetch:
                .emitFetch(op, c, op.registers(copies), mem)

            case .Store:
                if op.imm
                {
                    .emitTripleStore(op, a, c + 1 == registers, mem)
                    mem.disp += cast(s32, VectorBytes / 4 * 3)
                    continue
                }

                if op.c != NoValue
                {
                    let mask = ops[op.c].register(c)
                    asm.vex(true, .P66, .Op0F38, 0x8E, a, mask, memOperand(mem), w: sizeLog2(op.type) == 3)
                }
                else
                {
                    asm.vex(not .isHalfStep, .None, .Op0F, 0x11, a, NoReg, memOperand(mem))
                }

                mem.disp += cast(s32, VectorBytes)

            case .Unary:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, NoReg, regOperand(a))
                if op.code.map == .Op0F3A
                {
                    asm.byte(cast(u8, op.imm))
                }

            case .Binary:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, a, .vectorOperand(op.b, c))

            case .MulHigh:

                // The products of the even lanes, then of the odd ones.
                let multiply = op.isSigned ? VectorCode{.P66, .Op0F38, 0x28} : VectorCode{.P66, .Op0F, 0xF4}
                let factor   = regOperand(ops[op.b].register(c))
                asm.vex(not .isHalfStep, multiply.prefix, multiply.map, cast(u8, multiply.opcode), op.temp, a, factor)
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x73, 2, dst, regOperand(a))
                asm.byte(32)
                asm.vex(not .isHalfStep, multiply.prefix, multiply.map, cast(u8, multiply.opcode), dst, dst, factor)
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x73, 2, op.temp, regOperand(op.temp))
                asm.byte(32)
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x02, dst, dst, regOperand(op.temp))
                asm.byte(0x55)

            case .MulAdd:
                .emitVectorMulAdd(op, dst, c)

            case .Compare:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, a, .vectorOperand(op.b, c), trail: 1)
                asm.byte(cast(u8, op.imm))

            case .Shift:
                asm.vex(not .isHalfStep, op.code.prefix, op.code.map, cast(u8, op.code.opcode), cast(u8, op.b), dst, regOperand(a))
                asm.byte(cast(u8, op.imm))

            case .Blend:
                asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x4C, dst, ops[op.b].register(c), .vectorOperand(op.a, c), trail: 1)
                asm.byte((ops[op.c].register(c) - FirstXmm) << 4)
            }
        }
    }

    // Stores the three low bytes of each lane of `a`. What follows them in memory can change unless
    // `isLast`.
    mtd emitTripleStore(op: *const VectorOp, a: Reg, isLast: bool, mem: Mem)
    {
        const Together = [0x0908_0605_0402_0100_u64, 0x8080_8080_0E0D_0C0A, 0x0908_0605_0402_0100, 0x8080_8080_0E0D_0C0A]

        let asm = ref .asm
        let dst = op.regs[0]
        var end = mem
        end.disp += 12
        asm.vex(true, .P66, .Op0F38, 0x00, dst, a, memOperand(.poolVector(Together)))
        asm.vex(false, .None, .Op0F, 0x11, dst, NoReg, memOperand(mem))
        if not isLast
        {
            asm.vex(true, .P66, .Op0F3A, 0x39, dst, NoReg, memOperand(end))
            asm.byte(1)
            return
        }

        .takeHighHalf(dst, dst)
        asm.vex(false, .P66, .Op0F, 0xD6, dst, NoReg, memOperand(end))
        end.disp += 8
        asm.vex(false, .P66, .Op0F3A, 0x16, dst, NoReg, memOperand(end))
        asm.byte(2)
    }

    // Stores the low bits of each lane, two vectors at a time.
    mtd emitNarrowStore(op: *const VectorOp, copies: u32, mem: Mem)
    {
        const InOrder = 0xD8_u8     // Swaps the two middle quarters, since a vector packs each half apart

        let asm    = ref .asm
        let ops    = .body.vectorOps.storage()
        let first  = op.regs[0]
        let second = op.regs[1]
        let isLong = op.type == .I64
        let isPair = op.type == .I32 and op.from == .I8     // Packed twice
        var into   = mem
        var c      = 0_u32
        while c < copies
        {
            let isWide = c + 1 < copies
            var a      = ops[op.a].register(c)
            var b      = isWide ? ops[op.a].register(c + 1) : second
            if op.b != NoValue
            {
                let mask = .vectorOperand(op.b, 0)
                asm.vex(true, .P66, .Op0F, 0xDB, first, a, mask)
                a = first
                if isWide
                {
                    asm.vex(true, .P66, .Op0F, 0xDB, second, b, mask)
                    b = second
                }
            }

            if not isWide
            {
                .takeHighHalf(second, a)
            }

            if isLong
            {
                asm.vex(isWide, .None, .Op0F, 0xC6, first, a, regOperand(b))
                asm.byte(0x88)
            }
            else if op.type == .I32
            {
                asm.vex(isWide, .P66, .Op0F38, 0x2B, first, a, regOperand(b))
            }
            else
            {
                asm.vex(isWide, .P66, .Op0F, 0x67, first, a, regOperand(b))
            }

            if isWide
            {
                asm.vex(true, .P66, .Op0F3A, 0x00, first, NoReg, regOperand(first), w: true)
                asm.byte(InOrder)
            }

            if isPair
            {
                if isWide
                {
                    .takeHighHalf(second, first)
                }

                asm.vex(false, .P66, .Op0F, 0x67, first, first, regOperand(isWide ? second : first))
            }

            if isPair and not isWide
            {
                asm.vex(false, .P66, .Op0F, 0xD6, first, NoReg, memOperand(into))
            }
            else
            {
                asm.vex(isWide and not isPair, .None, .Op0F, 0x11, first, NoReg, memOperand(into))
            }

            into.disp += cast(s32, (VectorBytes * (isWide ? 2_u32 : 1)) >> (sizeLog2(op.type) - sizeLog2(op.from)))
            c         += 2
        }
    }

    // Reads the bytes of register `c` of `registers`. Each half takes its elements from 16 bytes.
    mtd emitFetch(op: *const VectorOp, c, registers: u32, mem: Mem)
    {
        let asm    = ref .asm
        let dst    = op.regs[c]
        let stride = cast(u32, op.imm) << sizeLog2(op.from)
        let count  = 16_u32 >> sizeLog2(op.type)     // Elements in half a register

        // Find which halves the register holds. Packing joins the low halves of two registers.
        let group     = op.isInterleaved ? 1_u32 << op.level : 1
        let first     = (c & ~(group - 1)) * 2 + (c & (group - 1))
        var low, high = mem
        low.disp  += cast(s32, first * count * stride)
        high.disp += cast(s32, (first + group) * count * stride)
        if first + group == registers * 2 - 1
        {
            high.disp -= cast(s32, spareBytes(op, op.shape == .Fetch ? op.offset : 0))
        }

        asm.vex(false, .None, .Op0F, 0x10, dst, NoReg, memOperand(low))
        asm.vex(true, .P66, .Op0F3A, 0x38, dst, dst, memOperand(high))
        asm.byte(1)
    }

    // Returns how much sooner the last 16 bytes start, to end with the last element at `offset`, since
    // the memory can end there too.
    func spareBytes(op: *const VectorOp, offset: u8)->u32
    {
        let count = 16_u32 >> sizeLog2(op.type)
        return 16 - offset - ((count - 1) * cast(u32, op.imm) + 1) * (1_u32 << sizeLog2(op.from))
    }

    // Takes the elements of register `c` of `registers` from the bytes in `from`.
    mtd emitPick(op: *const VectorOp, c, registers: u32, from: Reg)
    {
        let size    = 1_u32 << sizeLog2(op.from)
        let stride  = cast(u32, op.imm) * size
        let group   = op.isInterleaved ? 1_u32 << op.level : 1
        let first   = (c & ~(group - 1)) * 2 + (c & (group - 1))
        let isLast  = first + group == registers * 2 - 1
        let farther = op.a == NoValue ? 0_u8 : .body.vectorOps[op.a].offset

        // Each lane takes the bytes of one element, then zeros, whose number has its high bit set.
        var shuffle: [4] u64
        for i in 32_u32
        {
            let lane   = (i & 15) >> sizeLog2(op.type)
            let byte   = i & ((1_u32 << sizeLog2(op.type)) - 1)
            let start  = lane * stride + op.offset + (isLast and i >= 16 ? spareBytes(op, farther) : 0)
            let number = byte < size ? start + byte : 0x80
            shuffle[i / 8] |= cast(u64, number) << ((i & 7) * 8)
        }

        .asm.vex(true, .P66, .Op0F38, 0x00, op.regs[c], from, memOperand(.poolVector(shuffle)))
    }

    // Extends one register to two, `c` and the next one.
    mtd emitWiden(op: *const VectorOp, c: u32)
    {
        let asm  = ref .asm
        let from = ref .body.vectorOps[op.a]
        let a    = from.regs[c / 2]
        let size = sizeLog2(from.type)
        if op.isInterleaved
        {
            let high = .vectorOperand(op.b, c / 2)
            asm.vex(not .isHalfStep, .P66, .Op0F, 0x60 + size, op.regs[c], a, high)
            asm.vex(not .isHalfStep, .P66, .Op0F, 0x68 + size, op.regs[c + 1], a, high)
            return
        }

        const Starts: [3] u8 = [0x20, 0x23, 0x25]

        let opcode = Starts[size] + (op.isSigned or op.isMask ? 0_u8 : 0x10)
        let high   = op.regs[c + 1]
        if not .isFewer or op.level > 1
        {
            .takeHighHalf(high, a)
            asm.vex(not .isHalfStep, .P66, .Op0F38, opcode, high, NoReg, regOperand(high))
        }

        asm.vex(not .isHalfStep, .P66, .Op0F38, opcode, op.regs[c], NoReg, regOperand(a))
    }

    // Packs two registers in register `c`. Masks keep their sign, and other lanes fit without one.
    mtd emitNarrow(op: *const VectorOp, c: u32)
    {
        const InOrder = 0xD8_u8     // Swaps the two middle quarters, since a vector packs each half apart

        let asm    = ref .asm
        let dst    = op.regs[c]
        let from   = ref .body.vectorOps[op.a]
        let first  = from.regs[c * 2]
        let second = regOperand(from.regs[c * 2 + 1])
        let isOne  = .isFewer and not op.level     // The second register has nothing
        if isOne
        {
            .takeHighHalf(from.regs[1], first)
        }

        switch op.type
        {
        case .I32:
            asm.vex(not .isHalfStep, .None, .Op0F, 0xC6, dst, first, second)
            asm.byte(op.offset ? 0xDD : 0x88)

        case .I16:
            if op.isSigned
            {
                asm.vex(not .isHalfStep, .P66, .Op0F, 0x6B, dst, first, second)
            }
            else
            {
                asm.vex(not .isHalfStep, .P66, .Op0F38, 0x2B, dst, first, second)
            }

        default:
            asm.vex(not .isHalfStep, .P66, .Op0F, op.isSigned ? 0x63 : 0x67, dst, first, second)
        }

        if not op.isInterleaved and not isOne
        {
            asm.vex(not .isHalfStep, .P66, .Op0F3A, 0x00, dst, NoReg, regOperand(dst), w: true)
            asm.byte(InOrder)
        }
    }

    mtd takeHighHalf(dst, source: Reg)
    {
        .asm.vex(true, .P66, .Op0F3A, 0x39, source, NoReg, regOperand(dst))
        .asm.byte(1)
    }

    // Computes `a * b + c`, in place of one of them when `dst` holds it.
    // Writes part `k` of `op`. One of the operands can be in memory.
    mtd emitVectorMulAdd(op: *const VectorOp, dst: Reg, k: u32)
    {
        let asm    = ref .asm
        let ops    = .body.vectorOps.storage()
        let opcode = cast(u8, op.code.opcode)
        let double = op.type == .F64
        let a      = ops[op.a].isPooled ? NoReg : ops[op.a].register(k)
        let b      = ops[op.b].isPooled ? NoReg : ops[op.b].register(k)
        let c      = ops[op.c].isPooled ? NoReg : ops[op.c].register(k)
        let moves  = dst != a and dst != b and dst != c
        if c == NoReg or (dst != c and not moves)
        {
            // `dst` takes one of the factors, and the other one is in a register too unless the sum is.
            if moves
            {
                asm.vex(not .isHalfStep, .None, .Op0F, 0x28, dst, NoReg, regOperand(a))
            }

            let other = dst == b ? op.a : op.b
            if ops[other].isPooled
            {
                asm.vex(not .isHalfStep, .P66, .Op0F38, opcode - 0x10, dst, c, .vectorOperand(other, k), w: double)
                return
            }

            asm.vex(not .isHalfStep, .P66, .Op0F38, opcode, dst, ops[other].register(k), .vectorOperand(op.c, k), w: double)
            return
        }

        if moves
        {
            asm.vex(not .isHalfStep, .None, .Op0F, 0x28, dst, NoReg, regOperand(c))
        }

        let isSwapped = a == NoReg
        asm.vex(not .isHalfStep, .P66, .Op0F38, opcode + 0x10, dst, isSwapped ? b : a, .vectorOperand(isSwapped ? op.a : op.b, k), w: double)
    }

    mtd emitVectorLoad(op: *const VectorOp, dst: Reg, mem: Mem)
    {
        if op.type == op.from
        {
            .asm.vex(not .isHalfStep, .None, .Op0F, 0x10, dst, NoReg, memOperand(mem))
            return
        }

        .emitExtension(op, dst, memOperand(mem))
    }

    // Extends the elements of `source` to the lanes of `op`.
    mtd emitExtension(op: *const VectorOp, dst: Reg, source: Operand)
    {
        // 0x20 to 0x25: a byte to 2, 4 and 8 bytes, two bytes to 4 and 8, four bytes to 8.
        const Starts: [3] u8 = [0x20, 0x23, 0x25]

        let from   = sizeLog2(op.from)
        let opcode = Starts[from] + (sizeLog2(op.type) - from - 1) + (op.isSigned ? 0_u8 : 0x10)
        .asm.vex(not .isHalfStep, .P66, .Op0F38, opcode, dst, NoReg, source)
    }

    // Merges the partial results of accumulator `op` in `value`.
    mtd emitVectorTotal(op: *const VectorOp, copies, value: u32)
    {
        let asm  = ref .asm
        let dst  = op.regs[0]
        let code = op.code
        for c in 1 until op.registers(copies)
        {
            asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(op.regs[c]))
        }

        // Fold the vector in two until one lane is left.
        let other = op.regs[1]
        asm.vex(true, .P66, .Op0F3A, 0x39, dst, NoReg, regOperand(other))
        asm.byte(1)
        asm.vex(false, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
        var bytes = 8_u8
        while bytes >= (1_u8 << sizeLog2(op.type))
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, other, regOperand(dst))
            asm.byte(bytes)
            asm.vex(false, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
            bytes >>= 1
        }

        let target = .intTarget(value)
        asm.vex(false, .P66, .Op0F, 0x7E, dst, NoReg, regOperand(target), w: op.type == .I64)
        .storePlace(value, target)
    }

    // Ends a search, whose lanes each hold their best element and its iteration. Puts the element of all in
    // `value`, and leaves its iteration in a register for `Found`.
    mtd emitSearchTotal(loop: *const VectorLoop, best: *const VectorOp, value: u32)
    {
        const Quarters: [2] u8 = [8, 4]

        let asm      = ref .asm
        let index    = ref .body.vectorOps[best.b]
        let size     = sizeLog2(best.type)
        let count    = best.registers(loop.copies)
        let folds    = size == 3 ? 1_u32 : 2
        let greatest = loop.spares[0]
        let at       = loop.spares[1]
        let lanes    = loop.spares[2]
        let other    = loop.spares[3]

        // Find the best element of all, and put it in every lane.
        asm.vex(true, .None, .Op0F, 0x28, greatest, NoReg, regOperand(best.regs[0]))
        for c in 1 until count
        {
            .emitBest(best, greatest, best.regs[c], lanes)
        }

        .takeHighHalf(other, greatest)
        .emitBest(best, greatest, other, lanes)
        for k in folds
        {
            asm.vex(true, .P66, .Op0F, 0x73, 3, other, regOperand(greatest))
            asm.byte(Quarters[k])
            .emitBest(best, greatest, other, lanes)
        }

        asm.vex(true, .P66, .Op0F38, 0x56 + size, greatest, NoReg, regOperand(greatest))

        // Among the lanes that hold it, find the first iteration or the last one. The others count as
        // minus one, which no other number hides. All numbers fit the low half of 64-bit lanes.
        let pick = best.isLast ? 0x3D_u8 : 0x3B
        for c in count
        {
            .emitEqualLanes(best.type, lanes, best.regs[c], greatest)
            asm.vex(true, .P66, .Op0F, 0x76, other, other, regOperand(other))
            asm.vex(true, .P66, .Op0F, 0xDF, lanes, lanes, regOperand(other))
            asm.vex(true, .P66, .Op0F, 0xEB, lanes, lanes, regOperand(index.regs[c]))
            if c
            {
                asm.vex(true, .P66, .Op0F38, pick, at, at, regOperand(lanes))
            }
            else
            {
                asm.vex(true, .None, .Op0F, 0x28, at, NoReg, regOperand(lanes))
            }
        }

        .takeHighHalf(lanes, at)
        asm.vex(false, .P66, .Op0F38, pick, at, at, regOperand(lanes))
        for k in folds
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, lanes, regOperand(at))
            asm.byte(Quarters[k])
            asm.vex(false, .P66, .Op0F38, pick, at, at, regOperand(lanes))
        }

        // Take the element of this iteration, since two zeros can be equal and differ.
        asm.vex(true, .P66, .Op0F38, 0x56 + size, at, NoReg, regOperand(at))
        .clearVector(greatest)
        for c in count
        {
            .emitEqualLanes(index.type, lanes, index.regs[c], at)
            asm.vex(true, .P66, .Op0F, 0xDB, lanes, lanes, regOperand(best.regs[c]))
            asm.vex(true, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(lanes))
        }

        .takeHighHalf(other, greatest)
        asm.vex(false, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(other))
        for k in folds
        {
            asm.vex(false, .P66, .Op0F, 0x73, 3, other, regOperand(greatest))
            asm.byte(Quarters[k])
            asm.vex(false, .P66, .Op0F, 0xEB, greatest, greatest, regOperand(other))
        }

        if isFloat(best.type)
        {
            // Older encodings are slow until the high halves are forgotten.
            let place = .allocator.places[value]
            if place < 32
            {
                asm.vex(false, .None, .Op0F, 0x28, cast(u8, place), NoReg, regOperand(greatest))
            }
            else if place != NoPlace
            {
                asm.vex(false, size == 3 ? .PF2 : .PF3, .Op0F, 0x11, greatest, NoReg, memOperand(.homeOf(place)))
            }

            return
        }

        let target = .intTarget(value)
        asm.vex(false, .P66, .Op0F, 0x7E, greatest, NoReg, regOperand(target), w: size == 3)
        .storePlace(value, target)
    }

    // Keeps in `dst` the better lanes of `dst` and `other`.
    mtd emitBest(best: *const VectorOp, dst, other, scratch: Reg)
    {
        let code = best.code
        if code.opcode
        {
            .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), dst, dst, regOperand(other))
            return
        }

        // Signed 64-bit integers have a comparison only.
        let first  = best.isMax ? other : dst
        let second = best.isMax ? dst : other
        .asm.vex(true, .P66, .Op0F38, 0x37, scratch, first, regOperand(second))
        .asm.vex(true, .P66, .Op0F3A, 0x4C, dst, dst, regOperand(other))
        .asm.byte((scratch - FirstXmm) << 4)
    }

    // Finds the lanes of `a` and `b` that are equal.
    mtd emitEqualLanes(type: IrType, dst, a, b: Reg)
    {
        if isFloat(type)
        {
            .asm.vex(true, type == .F64 ? .P66 : .None, .Op0F, 0xC2, dst, a, regOperand(b))
            .asm.byte(0)
            return
        }

        let code = vectorCodeOf(.Eq, type)
        .asm.vex(true, code.prefix, code.map, cast(u8, code.opcode), dst, a, regOperand(b))
    }
}
