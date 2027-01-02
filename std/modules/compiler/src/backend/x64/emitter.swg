#global internal
#global namespace X64

using Core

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

// The entry of a function for a caller of unknown origin takes this many bytes before its body.
const StubSize = 18_u32

const NoLabel = Swag.U32.Max

// Stands for the first byte of the program among the routines.
const CodeStart = Swag.U32.Max

// Bit masks at the start of the constant pool, which `xorps` reads to negate a float.
private const NegateF32 = 0_s32
private const NegateF64 = 16_s32

private struct BlockJump
{
    end:        u32     // Offset just past the displacement
    block:      u32     // NoValue for a jump already bound to another one
    isShort:    bool
    isOverflow: bool
}

// Holds a constant that a part of the code needs. A displacement to the pool counts in requests then,
// after the bit masks.
struct PoolRequest
{
    parts: [4] u64
    count: u32     // Number of `parts` used
}

const RequestSize = cast(u32, #sizeof(#type [4] u64))

// Holds a jump to code that stops the program, written after the function.
private struct ColdJump
{
    end:  u32
    site: u32
}

// Holds a division of 64-bit integers that do not fit in 32 bits, written after the function.
private struct LongDivide
{
    from:     u32         // End of the jump that leads to it
    back:     u32         // Place it returns to
    divisor:  Operand
    form:     InstForm
    overflow: u32         // Trap position of a checked division
    position: u32
    isSigned: bool
}

// Collects the register moves that must happen at once.
struct MoveList
{
    from:  [16] Reg
    dst:   [16] Reg
    count: u32
}

// Describes the code of a short loop whose place counts.
private struct TightLoop
{
    block: u32     // First block
    size:  u32     // Bytes of its code, guessed until it was written once
}

// Tells how much the code of a function uses a stack slot.
private struct SlotUse
{
    slot:   u32
    size:   u32
    count:  u32      // Number of instructions
    isUsed: bool     // It needs a place
}

// Tells whether address `c` of an instruction is a place that it uses.
func usesAddress(inst: *const Inst)->bool
{
    return inst.flags & (.MemA | .MemB) != .Zero or
           inst.op == .Load or
           inst.op == .Store or
           inst.op == .MemZero or
           inst.op == .SlotAddress
}

// Returns whether the instruction has a pair of address operands in `a` and `c`.
func usesTwoAddresses(inst: *const Inst)->bool
{
    return inst.op == .MemCopy or (inst.op == .MemEqual and comparesVectors(inst))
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
    dataReach:    DataReach          // Of the function that was prepared,
    codeAlign:    u32                // which starts at a multiple of this, the largest of those of its loops
    map:          Native.CodeMap     // Describes native code to a debugger, and the lines of any code

    private
    {
        body:       Body
        allocator:  Allocator
        epilogue:   u32     // Place of the first return of the function, or `NoLabel`
        labels:     Array!{u32}
        ends:       Array!{u32}     // Offset of the end of each block
        tightLoops: Array!{TightLoop}
        loopsFit:   bool     // Each of them is in as few lines as it can
        jumps:      Array!{BlockJump}
        cold:       Array!{ColdJump}
        longs:      Array!{LongDivide}
        endings:    Array!{u32}      // For each block that only jumps to a function, this function; none when no block does
        isSkipped:  Array!{bool}     // For each block, whether it only leads to another one; none when no block does
        tableUses:  Array!{TableUse}
        tableAt:    Array!{u32}          // Offset of each table
        slots:      Array!{s32}          // Offset of each stack slot
        slotUses:   Array!{SlotUse}      // Those that have a place, in the order of the frame
        frameUses:  [FrameWords] u32     // Uses of each word of the frame, from offset 128
        frameReg:   Reg                  // Register that reaches the far places of the frame, or `NoReg`
        frameBias:  s32                  // Its distance from the stack pointer
        function:   u32
        block:      u32      // Block being written
        codeBlock:  u32      // The one that the instructions come from
        longJumps:  bool     // Write every forward jump with a 32-bit displacement
        jumpsFit:   bool
        reach:      Array!{u32}       // Bytes that the code before each instruction should take
        farJumps:   Array!{u32}       // Jumps that did not reach with a short displacement, in order
        nextFar:    u32               // First of them that is not written yet
        isCopying:  bool              // The code of another block is being written
        isLate:     Array!{bool}      // Blocks that are written after all the others, if there are some
        fallsInto:  u32 = NoValue     // Block written after the current one, when its index does not tell it

        regionFirst: u32     // Blocks of the loop whose values are in registers for now
        regionLast:  u32
        regionLocal: u32     // First of these values
        regionSlots: Array!{Place}     // Their places outside the loop

        firstConstant: u32     // Place in the pool of the first constant of the functions
        absMask32: s32 = -1    // Shared scalar absolute-value masks, or -1 before their first use
        absMask64: s32 = -1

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
        heldValue:  u32     // Value just moved between a slot and `heldReg`, up to offset `heldEnd` of the code
        heldReg:    Reg
        heldEnd:    u32
        cachedBase: u32     // Spilled address still held in r11 within this block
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
        .absMask32 = -1
        .absMask64 = -1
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
        abi.isSplit  = .split != null or .outer != null
        if abi.kind == .SystemV and not abi.isSplit and keepsLeafRegister(ref .module.functions[index])
        {
            abi.reserved |= LeafFloatMask
        }

        .findLastCalls()
        .allocator.run(.module, index, ref .body, ref abi, ref entry)
        .skipEmptyBlocks()
        .findLateBlocks()
        .guessSizes()
        .codeAlign = 16
        .tightLoops.clear()
        for ref block, i in .body.blocks where block.isAligned and block.isShort
        {
            .codeAlign = Math.max(.codeAlign, .loopAlign(block))
            .tightLoops.add(TightLoop{cast(u32, i), .reach[.body.blocks[block.loopEnd].end] - .reach[block.first]})
        }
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
        .emitBody()

        // Write the few jumps that go too far with a longer displacement, then all of them. Loops that are not where their
        // guessed size put them have another place, for the size that they had.
        const MaxTries = 3
        for i in MaxTries where not .jumpsFit or (not .loopsFit and i < MaxTries - 1)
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
        // These masks can be requested by many functions, beyond the recent entries searched below.
        if parts[1] == 0 and parts[2] == 0 and parts[3] == 0
        {
            if parts[0] == 0x7FFF_FFFF
            {
                if .absMask32 < 0
                {
                    if .pool.count & 1
                    {
                        .pool.add(0)
                    }
                    .absMask32 = cast(s32, .pool.count * 8)
                    .pool.add(parts)
                }
                return .absMask32
            }
            if parts[0] == 0x7FFF_FFFF_FFFF_FFFF
            {
                if .absMask64 < 0
                {
                    if .pool.count & 1
                    {
                        .pool.add(0)
                    }
                    .absMask64 = cast(s32, .pool.count * 8)
                    .pool.add(parts)
                }
                return .absMask64
            }
        }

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

    // Fills the code up to a place where the body of a function starts at a multiple of `alignment`, 16, 32 or 64.
    mtd alignFunction(alignment: u32)
    {
        .asm.need(Assembler.MaxAlign)
        while (.asm.size() + .leadSize()) & (alignment - 1)
        {
            .asm.byte(0xCC)
        }
    }

    // Returns the offset of the entry of `function` that any code can call.
    mtd const stubOf(function: u32)->u32 => .functions[function] - StubSize
}

// Returns the smallest number of bytes after `at` where `size` bytes of code are in no more lines of `line` bytes, and of
// 32 bytes, than from the start of a line.
func linePadding(at, size, line: u32)->u32
{
    let slackHalf = (0 - #wrap size) & 31
    let slackLine = (0 - #wrap size) & (line - 1)
    var place     = at
    for _ in 3
    {
        if place & 31 > slackHalf
        {
            place += (0 - #wrap place) & 31
        }

        if place & (line - 1) > slackLine
        {
            place += (0 - #wrap place) & (line - 1)
        }
    }

    return place - at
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
        .longs.clear()
        .tableUses.clear()
        .labels.clear()
        .labels.resize(.body.blocks.count)
        .labels.fill(NoLabel)
        .ends.clear()
        .ends.resize(.body.blocks.count)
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
        .emitLongDivides()
        .emitCold()
        .asm.frameReg = NoReg
        .emitTables()
        .bindJumps()
        .measureLoops()
    }

    // Returns the multiple of which the loop that starts with `block` has its place.
    //
    // The processor keeps the instructions that it decoded by lines of 64 bytes. A short loop that is in one of them runs
    // faster than one that is in two.
    mtd const loopAlign(block: *const Block)->u32
    {
        // An instruction can take twice the bytes that are guessed, with an address in the data.
        const SmallGuess = 16_u32
        if not block.isShort
        {
            return 16
        }

        return block.hasFewTerms or .reach[.body.blocks[block.loopEnd].end] - .reach[block.first] <= SmallGuess ? 32 : Assembler.MaxAlign
    }

    mtd emitBlock(index: u32)
    {
        let block = .body.blocks[index]
        .block     = index
        .codeBlock = index
        if block.isAligned
        {
            .asm.fill(block.isShort ? .loopPadding(index) : (0 - #wrap .asm.size()) & 15)
        }

        .labels[index] = .asm.size()
        .zeroEnd       = 0
        .equalValue    = NoValue
        .carryEnd      = 0
        .heldEnd       = 0
        .cachedBase    = NoValue
        .lowDone       = NoValue
        .enterRegion(index)
        .moveLocals(index, false)
        for k in block.first until block.end
        {
            .noteLine(.body.insts[k].position)
            if k == block.end - 1
            {
                .cachedBase = NoValue
                .moveLocals(index, true)
            }

            .emitInst(ref .body.insts[k], k)
        }

        .ends[index] = .asm.size()
    }

    // Returns the number of bytes to leave before the tight loop that starts with `block`.
    //
    // It is none when the loop is already in no more lines, and halves of lines, than from the start of one.
    mtd loopPadding(block: u32)->u32
    {
        let align = .loopAlign(ref .body.blocks[block])
        for loop in .tightLoops where loop.block == block
        {
            return linePadding(.asm.size(), loop.size, align)
        }

        return (0 - #wrap .asm.size()) & (align - 1)
    }

    // Keeps the sizes of the tight loops, and tells whether they have their place.
    mtd measureLoops()
        where ends .tightLoops
    {
        .loopsFit = true
        for ref loop in .tightLoops
        {
            let block = .body.blocks[loop.block]
            let start = .labels[loop.block]
            let end   = .ends[block.loopEnd]
            if start == NoLabel or end <= start
            {
                continue
            }

            loop.size = end - start
            if linePadding(start, loop.size, .loopAlign(block))
            {
                .loopsFit = false
            }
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
        let low = countFirst(.allocator.regions.toSlice(), it.last < block)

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
                .remember(transfer.value, transfer.reg)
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
            if usesTwoAddresses(inst)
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
        for jump, i in .jumps where jump.block != NoValue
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

    // Returns `operand`, where `value` is, or the register that still holds it after a stack transfer.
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
            // The last stack transfer already put the value in a register.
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
            .remember(value, src)
        }
    }

    // The following instruction can use the register instead of
    // reading the slot again, including a test that enters a loop.
    mtd remember(value: u32, reg: Reg)
    {
        .heldValue = value
        .heldReg   = reg
        .heldEnd   = .asm.size()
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
                if address.base != .cachedBase
                {
                    .load(R11, address.base)
                }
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
    // Keep an address only through instructions whose emission cannot write r11 or its spill slot.
    mtd keepsCachedBase(inst: *const Inst)->bool
    {
        if .isCopying
        {
            return false
        }

        if inst.dst != NoValue
        {
            let place = .allocator.places[inst.dst]
            if inst.dst == .cachedBase or place == .allocator.places[.cachedBase] or
               (place >= LoadedBase and place != NoPlace)
            {
                return false
            }
        }

        if inst.op == .Nop and (inst.flags & .Vector)
        {
            return false
        }

        if inst.isFused()
        {
            return true
        }

        switch inst.op
        {
        case .Nop:
            return true

        case .Load, .SlotAddress:
            return inst.type < .F32 and .addressKeepsR11(inst.c)

        case .Store:
            let address = ref .body.addresses[inst.c]
            return inst.form == .None and address.kind == .Value and address.base == .cachedBase and
                   fits32(address.disp) and .indexIsRegister(address) and
                   ((inst.flags & .ImmB) or .isAllocatedRegister(inst.b))

        case .Copy, .Neg, .Not, .ExtendS, .ExtendU, .Truncate:
            return inst.type < .F32 and inst.form == .None and not (inst.flags & (.MemA | .MemB)) and
                   .isAllocatedRegister(inst.a)

        case .Add, .Sub, .And, .Or, .Xor, .Shl, .ShrS, .ShrU:
            return inst.type < .F32 and inst.form == .None and not (inst.flags & (.MemA | .MemB)) and
                   .isAllocatedRegister(inst.a) and ((inst.flags & .ImmB) or .isAllocatedRegister(inst.b))

        case .Select:
            if inst.type >= .F32 or (inst.form != .None and inst.form != .SameFlags) or
               not .isAllocatedRegister(inst.a) or not .isAllocatedRegister(inst.b)
            {
                return false
            }

            if inst.form == .SameFlags
            {
                return true
            }

            if inst.flags & .Fused
            {
                let test = ref .body.insts[inst.c]
                return test.type < .F32 and test.form == .None and not (test.flags & (.MemA | .MemB)) and
                       .isAllocatedRegister(test.a) and ((test.flags & .ImmB) or .isAllocatedRegister(test.b))
            }

            return .isAllocatedRegister(inst.c)

        default:
            return false
        }
    }

    mtd const isAllocatedRegister(value: u32)->bool
    {
        return value != NoValue and not .body.values[value].remat and .regOf(value) != NoReg
    }

    mtd const indexIsRegister(address: *const Address)->bool
    {
        return address.index == NoValue or .isAllocatedRegister(address.index)
    }

    // Mirrors the cases of addressOf that do not need either scratch register.
    mtd addressKeepsR11(index: u32)->bool
    {
        let address = ref .body.addresses[index]
        if not fits32(address.disp) or not .indexIsRegister(address)
        {
            return false
        }

        switch address.kind
        {
        case .Slot:  return true
        case .Data:  return address.index == NoValue or .isInModule(address.disp)
        case .Value: return .isAllocatedRegister(address.base)
        }
    }

    // A plain load with a spilled base leaves that base in r11 after the access.
    mtd cacheLoadedBase(inst: *const Inst)
    {
        let address = ref .body.addresses[inst.c]
        let output  = .allocator.places[inst.dst]
        if inst.type >= .F32 or inst.form != .None or
           (output >= LoadedBase and output != NoPlace) or
           address.kind != .Value or not fits32(address.disp) or not .indexIsRegister(address) or
           .body.values[address.base].remat
        {
            return
        }

        let place = .allocator.places[address.base]
        if place >= SpillBase and place < LoadedBase and output != place
        {
            .cachedBase = address.base
        }
    }

    // Writes `inst`, and keeps track of what the zero flag tells.
    mtd emitInst(inst: *const Inst, at: u32)
    {
        if .cachedBase != NoValue and not .keepsCachedBase(inst)
        {
            .cachedBase = NoValue
        }
        let isKnown  = .zeroEnd == .asm.size()
        let hasCarry = .carryEnd == .asm.size()
        .isSum   = false
        .current = at
        .writeInst(inst, at)
        if inst.op == .Load and not inst.isFused() and not .isCopying
        {
            .cacheLoadedBase(inst)
        }
        else if inst.op == .Store
        {
            .cachedBase = NoValue
        }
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

    // An add also sets the sign flag. A following branch can use it
    // directly instead of testing the result of a three-register lea.
    mtd const wantsSign(sum: *const Inst, at: u32)->bool
    {
        if sum.type < .I32 or at + 2 >= .body.insts.count
        {
            return false
        }

        let test = ref .body.insts[at + 1]
        let jump = ref .body.insts[at + 2]
        return test.op == .LtS and test.type == sum.type and test.a == sum.dst and
               test.flags & .ImmB and not test.imm and
               jump.op == .Branch and jump.flags & .Fused and jump.c == at + 1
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

        if inst.isFused()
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
            if inst.flags & .MemA
            {
                .emitLoad(inst, isSwap: true)
                return
            }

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
            .emitLoad(inst, inst.form == .SwapBytes)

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
            .asm.rm(0, 0x118, 0, 1, .addressOf(inst.c))

        case .Breakpoint:
            if .isNative
            {
                .asm.byte(0xCC)
                break
            }

            // The debugger of the program would be that of the compiler.
            .emitStop(.addSite(.Trap, cast(u8, IrTrap.Breakpoint), inst.position))

        case .AtomicLoad:
            let place = .addressOf(inst.c, isLast: true)
            let target = .intTarget(inst.dst)
            .asm.loadZero(sizeLog2(inst.type), target, place)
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
        // A narrow operation's zero flag does not describe the whole 32-bit register.
        let narrow = inst.type < .I32 and inst.form == .Checked and (what == .Add or what == .Sub)
        if narrow and inst.flags & .ImmB
        {
            let target = .intTarget(inst.dst)
            .load(target, inst.a)
            if inst.type == .I8
            {
                .asm.aluByteImm(what, target, cast #wrap(s32, inst.imm))
            }
            else
            {
                .asm.aluWordImm(what, target, cast #wrap(s32, inst.imm))
            }

            .storePlace(inst.dst, target)
            return
        }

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
            if narrow
            {
                .asm.update(what, inst.type == .I8 ? 0 : 1, .homeOf(place), right.reg)
            }
            else
            {
                .asm.aluStore(what, wide, .homeOf(place), right.reg)
            }

            return
        }

        if dst != NoReg and right.reg == dst and what != .Sub and not same
        {
            .emitAluValue(what, wide, narrow, inst.type == .I8, dst, .kept(.source(inst.a, R11), inst.a))
            if not narrow
            {
                .noteZeroFlag(dst, wide)
            }

            return
        }

        if what == .Add and
           left != NoReg and
           right.reg != NoReg and
           not same and
           inst.form != .Checked and
           (dst == NoReg or not .wantsSign(inst, .current)) and
           not .wantsCarry(inst, .current)
        {
            .isSum = false
            let sum = .intTarget(inst.dst)
            .asm.lea(wide, sum, Mem{base: left, index: right.reg})
            .storePlace(inst.dst, sum)
            return
        }

        // A difference cannot reverse its operands. When the result would overwrite
        // the right operand, subtract in the dying left register and copy only once.
        if what == .Sub and
           dst != NoReg and
           right.reg == dst and
           left != NoReg and
           not same and
           not .body.values[inst.a].remat and
           not .isCopying and
           .allocator.endsAtRead(inst.a, .current)
        {
            .emitAluValue(what, wide, narrow, inst.type == .I8, left, right)
            .asm.mov(wide, dst, left)
            if not narrow
            {
                .noteZeroFlag(dst, wide)
            }

            return
        }

        let target = dst != NoReg and (same or not reads(right, dst)) ? dst : R10
        let held   = inst.flags & .MemB ? right : .kept(right, inst.b)
        let isHeld = held.reg == R10 and right.reg == NoReg and (same or left != NoReg)
        if isHeld and target == R10 and left != NoReg and what != .Sub
        {
            // The second operand is already there.
            .emitAluValue(what, wide, narrow, inst.type == .I8, R10, regOperand(left))
            if not narrow
            {
                .noteZeroFlag(R10, wide)
            }

            .storePlace(inst.dst, R10)
            return
        }

        .load(target, inst.a)
        let isDouble = right.reg == NoReg and inst.a == inst.b and not (inst.flags & .MemB)
        .emitAluValue(what, wide, narrow, inst.type == .I8, target, isDouble ? regOperand(target) : isHeld and target != R10 ? held : right)
        if not narrow
        {
            .noteZeroFlag(target, wide)
        }

        .storePlace(inst.dst, target)
    }

    mtd emitAluValue(what: Alu, wide, narrow, byte: bool, dst: Reg, src: Operand)
    {
        if narrow and byte
        {
            .asm.aluByte(what, dst, src)
        }
        else if narrow
        {
            .asm.aluWord(what, dst, src)
        }
        else
        {
            .asm.alu(what, wide, dst, src)
        }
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
            else if inst.form != .Checked and
                    left.reg != NoReg and
                    (left.reg != R10 or target != R10) and
                    isNearPower(inst.imm)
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
            if inst.form == .RoundShift
            {
                let input  = .registerOf(inst.a, R11)
                let dstReg = .intTarget(inst.dst)
                let target = dstReg == input ? (input == R10 ? R11 : R10) : dstReg
                .asm.lea(wide, target, Mem{base: input, disp: cast(s32, (1_u32 << amount) - 1)})
                .asm.test(wide, input, input)
                .asm.cmov(.NoSign, wide, target, regOperand(input))
                .asm.shiftImm(.Sar, wide, regOperand(target), amount)
                .storePlace(inst.dst, target)
                return
            }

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
        if not size and shift == 8 and .asm.extendHighByte(target, source.reg)
        {
            .storePlace(inst.dst, target)
            return
        }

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
        if inst.op == .Neg and inst.form == .Checked and inst.type < .I32
        {
            .asm.unaryNarrow(extension, inst.type == .I8, target)
        }
        else
        {
            .asm.unary(extension, inst.type == .I64, regOperand(target))
        }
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
        let isSigned   = inst.form != .ShortDiv and (inst.op == .DivS or inst.op == .RemS)
        let isQuotient = inst.op == .DivS or inst.op == .DivU
        let isNarrow   = inst.type == .I8 or inst.type == .I16
        let wide       = inst.type == .I64 and inst.form != .ShortDiv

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

        // Dividing 32-bit integers takes a fraction of the time, and most are. The other ones leave the
        // way of the code, which then takes no jump.
        if wide
        {
            asm.mov(true, R10, Rax)
            asm.alu(.Or, true, R10, divisor)
            asm.shiftImm(.Shr, true, regOperand(R10), 32)
            asm.byte(0x0F)
            asm.byte(0x80 | cast(u8, Cond.NotEqual))
            asm.dword(0)
            let from = asm.size()
            asm.movImm(Rdx, 0)
            asm.unary(6, false, divisor)
            .longs.add({from: from, back: asm.size(), divisor: divisor, form: inst.form, overflow: cast(u32, inst.imm), position: inst.position, isSigned: isSigned})
        }
        else
        {
            .emitFullDivide(divisor, isSigned, false, isNarrow, inst.form, cast(u32, inst.imm))
        }

        .storePlace(inst.dst, isQuotient ? Rax : Rdx)
    }

    // Writes the divisions that left the way of the code, each of which returns where it left.
    mtd emitLongDivides()
    {
        .asm.need(.longs.count * 16 * MaxInstruction)
        for long in .longs
        {
            .patch(long.from, .asm.size())
            .noteLine(long.position)
            .emitFullDivide(long.divisor, long.isSigned, true, false, long.form, long.overflow)
            .asm.jumpBack(long.back)
        }
    }

    // Divides `rdx:rax` by `divisor` once their high parts are set from `rax`.
    mtd emitFullDivide(divisor: Operand, isSigned, wide, isNarrow: bool, form: InstForm, overflow: u32)
    {
        let asm = ref .asm
        if not isSigned
        {
            asm.movImm(Rdx, 0)
            asm.unary(6, wide, divisor)
        }
        else
        {
            // The machine faults on the smallest integer divided by minus one, which wraps here.
            var done = 0_u32
            if not isNarrow and form != .BoundedDiv
            {
                asm.aluImm(.Cmp, wide, divisor, -1)
                let divide = asm.skipIf(.NotEqual)
                asm.unary(3, wide, regOperand(Rax))
                if form == .CheckedDiv
                {
                    .stopIf(.Overflow, .Trap, cast(u8, IrTrap.Overflow), overflow)
                }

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

// Jumps.
private impl Emitter
{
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
        .cachedBase = NoValue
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

    mtd emitBranch(inst: *const Inst, at: u32)
    {
        if inst.a == inst.b
        {
            .storeExits(inst.a)
            .emitJump(inst.a, at)
            return
        }

        // Keep the original graph and allocation: only the emitted edge changes.
        let known = .body.knownWidthBranch(inst)
        if known != NoValue
        {
            .storeExits(known)
            .emitJump(known, at)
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
        // A dispatch keeps its own copy after a test too, such as the one of its index.
        if no != next and not .copyDispatch(no, at)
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
        if cond == .Overflow and not isShort and .reuseOverflowJump(block)
        {
            return
        }

        if isShort
        {
            .asm.byte(0x70 | code)
        }
        else
        {
            .asm.byte(0x0F)
            .asm.byte(0x80 | code)
        }

        .addJump(block, isShort, cond == .Overflow)
    }

    // A conditional jump leaves the flags unchanged. A short jump can
    // therefore reach the same trap through a nearby long one that tests
    // the same flags. Only the failing path takes the second jump.
    mtd reuseOverflowJump(block: u32)->bool
    {
        let target = .body.blocks[block]
        if target.end == target.first or .body.insts[target.end - 1].op != .Trap
        {
            return false
        }

        let end = .asm.size() + 2
        for i in reversed(.jumps.count)
        {
            let other    = .jumps[i]
            let distance = end - other.end + 6
            if distance > 128
            {
                break
            }

            if not other.isShort and other.block == block and other.isOverflow
            {
                .asm.byte(0x70 | cast(u8, Cond.Overflow))
                .asm.byte(cast(u8, 256 - distance))

                // Preserve the numbering used by farJumps on another pass.
                .jumps.add(BlockJump{end, NoValue, true})
                return true
            }
        }

        return false
    }

    mtd addJump(block: u32, isShort: bool, isOverflow = false)
    {
        if isShort
        {
            .asm.byte(0)
        }
        else
        {
            .asm.dword(0)
        }

        .jumps.add(BlockJump{.asm.size(), block, isShort, isOverflow})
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

        // A clean register already holds the zero extension needed for an unsigned input.
        if from != .I64
        {
            let value = ref .body.values[inst.a]
            var input = isSigned or value.dirty or value.remat ? NoReg : .regOf(inst.a)
            if input == NoReg
            {
                input = R10
                if from == .I32
                {
                    // A single 32-bit move also clears the upper half when the source is R10.
                    asm.op(0, 0x8B, 0, input, .source(inst.a, input))
                }
                else
                {
                    .loadExtended(input, inst.a, isSigned)
                }
            }

            asm.clearFloat(target)
            asm.toFloat(double, from == .I32, target, regOperand(input))
            .storePlace(inst.dst, target)
            return
        }

        .load(R10, inst.a)
        asm.clearFloat(target)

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
        if inst.form == .FloatAbs
        {
            let scratch = .abi.floatScratch
            let source  = .source(inst.a, scratch)
            let target  = .floatTarget(inst.dst)
            if source.reg == NoReg
            {
                .asm.movFloat(inst.type == .F64, scratch, source)
            }

            let input = source.reg == NoReg ? scratch : source.reg
            let mask  = inst.type == .F32 ? 0x7FFF_FFFF_u64 : 0x7FFF_FFFF_FFFF_FFFF_u64
            .asm.vex(false, .None, .Op0F, 0x54, target, input, memOperand(.poolVector([mask, 0, 0, 0])))
            .storePlace(inst.dst, target)
            return
        }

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
    mtd emitLoad(inst: *const Inst, isSwap: bool)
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

            // A word MOVBE leaves the upper bits untouched. Keep the zero-extending load for words.
            if isSwap and inst.type != .I16
            {
                .asm.moveSwapped(sizeLog2(inst.type), target, mem, isStore: false)
            }
            else
            {
                .asm.loadZero(sizeLog2(inst.type), target, mem)
                if isSwap
                {
                    .asm.swapBytes(sizeLog2(inst.type), target)
                }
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

        let float   = isInXmm(inst.type)
        let scratch = float ? .abi.floatScratch : R10
        var value   = .body.values[inst.b].remat ? NoReg : .regOf(inst.b)
        if value == NoReg
        {
            value = scratch
            .load(value, inst.b)
        }

        if inst.form == .SwapBytes
        {
            .asm.moveSwapped(sizeLog2(inst.type), value, mem, isStore: true)
        }
        else if inst.type >= .V128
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
}
