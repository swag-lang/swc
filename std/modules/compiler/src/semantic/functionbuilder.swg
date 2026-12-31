#global internal
#global namespace Semantic

using Core

// Number of values and of instructions that a function has room for at first.
private const FirstCapacity = 16_u64

// Number of blocks that a function has room for at first.
private const FirstBlocks = 8_u64

// Remembers how far a function was built, to forget what a probe added.
struct BuilderMark
{
    values:    u64      // Number of values
    slots:     u64      // Number of stack variables
    blocks:    u64      // Number of blocks
    code:      u64      // Number of instructions
    arguments: u64      // Number of call arguments
    traps:     u64      // Number of pending traps
    shown:     u64      // Number of shown variables
    shadows:   u64      // Number of those in registers
    block:     u32      // Current block
    isDead:    bool     // Whether the current position can be reached
}

// Waits for the end of the function, where the traps are placed out of the way of the normal path.
private struct PendingTrap
{
    block:    u32
    code:     IrTrap
    position: u32
}

// Holds the array that the address of one of its elements comes from.
struct ElementOrigin
{
    address: IrValue     // Address of the element
    index:   IrValue     // Its index as a 64-bit number, or `NoValue` when `known` holds it
    known:   u64         // Its index when it is a constant
    count:   u64         // Number of elements of the array
    size:    u64         // Size of one of them in bytes
}

// Describes a stack variable whose alignment is above the one of the stack.
private struct WideSlot
{
    address: IrValue     // Its address
    slot:    u32         // Larger variable that holds it
    align:   u32
}

// Largest alignment that a stack variable has without help.
private const StackAlignment = 16_u32

// Writes the IR of one function.
//
// Code after a jump, a return or a trap cannot run, and is dropped until a block that something
// jumps to begins.
struct FunctionBuilder
{
    target:      IrFunction                // Function being written
    position:    u32                       // Source position given to the next instructions
    block:       u32                       // Current block
    isDead:      bool                      // Whether the current position cannot be reached
    origins:     Array!{ElementOrigin}     // What is known of the addresses of elements
    checks:      SafetyChecks = .All       // Static checks asked for the next instructions
    unasked:     SafetyChecks              // Those that only the proof of a function that never panics asks for
    isGuarded:   bool                      // The next instructions ask before they write what a call can hold
    guards:      Array!{GuardRange}        // Where that changes
    levels:      WarningLevels             // What the attributes around them do to each warning
    marks:       FunctionMarks             // What the analysis of the values reads beside the instructions
    extent:      u32                       // Innermost block or statement, from the scopes of `marks`
    room:        u32                       // Innermost block
    shadows:     Array!{ShownRegister}     // Variables in registers that a debugger shows
    isStrict:    bool                      // The function is one of a source with `Swag.StrictSafety`, whose checkers read more marks
    isAsked:     bool                      // One can call it, so that the checkers read what it does
    firstHidden: u32 = NoValue             // First block of code that never runs, whose jumps to those before reach nothing

    private
    {
        reached: Array!{bool}            // Whether something jumps to each block
        traps:   Array!{PendingTrap}     // Traps to write at the end
        wide:    Array!{WideSlot}        // Variables whose alignment is above the one of the stack
    }
}

impl FunctionBuilder
{
    // Starts a function, forgetting the previous one.
    mtd start(name: string, returnType: IrType)
        where ends .marks.scopes
        where ends .reached
        where ends .target.blocks
        where ends .target.shown
    {
        // The function of a constant that needed no code keeps its storage.
        if .target.name.isEmpty() and
           name.count == 0 and
           .target.blocks.count == 1 and
           .target.code.isEmpty()
        {
            .target.values.clear()
            .target.slots.clear()
            .target.blocks.clear()
            .target.arguments.clear()
            .target.shown.clear()
        }
        else
        {
            .target      = {}
            .target.name = name
        }

        .target.returnType = returnType
        .firstHidden       = NoValue
        .reached.clear()
        .reached.reserve(FirstBlocks)
        .target.blocks.reserve(FirstBlocks)
        .traps.clear()
        .origins.clear()
        .marks.clear()
        .guards.clear()
        .isGuarded = false
        .unasked   = .Zero
        .wide.clear()
        .shadows.clear()
        .extent   = FunctionScope
        .room     = FunctionScope
        .isStrict = false
        .isDead   = false
        .position = 0
        .block    = .addBlock()
        .target.beginBlock(.block)
    }

    // Reserves a block.
    mtd addBlock()->u32
        where ends .reached
        where ends .target.blocks
    {
        .reached.add(false)
        return .target.addBlock()
    }

    // Makes `block` the current one, after the previous one was left.
    //
    // Falls into it when the current position can still be reached.
    mtd begin(block: u32)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        .jump(block)
        .block = block
        .target.beginBlock(block)
        .isDead = false
        if not .reached[block]
        {
            .trap(.Unreachable)
        }
    }

    // Starts a block that is checked like any other, even when nothing jumps to it.
    mtd beginFree(block: u32)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        .reached[block] = true
        .begin(block)
    }

    // Returns whether something jumps to `block`.
    mtd const isReached(block: u32)->bool => .reached[block]

    private mtd reach(block: u32)
    {
        .reached[block] = .reached[block] or .firstHidden == NoValue or block >= .firstHidden
    }

    // Goes to `block`.
    mtd jump(block: u32)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        if .isDead
        {
            return
        }

        .reach(block)
        .emit({op: .Jump, dst: NoValue, a: block, b: NoValue})
        .isDead = true
    }

    // Goes to `yes` when `condition` is one and to `no` when it is zero.
    mtd branch(condition: IrValue, yes, no: u32)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        if .isDead
        {
            return
        }

        .reach(yes)
        .reach(no)
        .emit({op: .Branch, dst: condition, a: yes, b: no})
        .isDead = true
    }

    // Leaves the function with `value`, or with nothing.
    mtd leave(value: IrValue = NoValue)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        let type = value == NoValue ? IrType.Void : .target.values[value]
        .emit({op: .Return, type: type, dst: NoValue, a: value, b: NoValue})
        .isDead = true
    }

    // Stops the program.
    mtd trap(code: IrTrap)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        .emit({op: .Trap, dst: NoValue, a: NoValue, b: NoValue, imm: trapNumber(code)})
        .isDead = true
    }

    // Stops the program when `condition` is one.
    mtd trapWhen(condition: IrValue, code: IrTrap)
    {
        if .isDead
        {
            return
        }

        let failed = .addBlock()
        let passed = .addBlock()
        .traps.add(PendingTrap{failed, code, .position})
        if .unasked & checksStoppedBy(code) != .Zero
        {
            .marks.unasked.add(cast(u32, .target.code.count))
        }

        .branch(condition, failed, passed)
        .begin(passed)
    }

    // Ends the function: writes the pending traps, and numbers the blocks in the order of the code.
    mtd finish()
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        Swag.assert(.isDead)
        for ref pending in .traps
        {
            // A trap whose check was dropped as dead code has no block to fill.
            .position = pending.position
            .block    = pending.block
            .target.beginBlock(pending.block)
            .isDead = false
            .trap(pending.code)
        }

        .sortBlocks()
    }

    private mtd sortBlocks()
    {
        var isSorted = true
        for i in 1 until .target.blocks.count
        {
            isSorted = isSorted and .target.blocks[i - 1].first <= .target.blocks[i].first
        }

        if isSorted
        {
            return
        }

        // Each key holds the start of a block, then its number.
        let count = .target.blocks.count
        var order:  Array!{u64}
        var place:  Array!{u32}
        var sorted: Array!{IrBlock}
        order.reserve(count)
        sorted.reserve(count)
        place.resize(count)
        for ref block, i in .target.blocks
        {
            order.add((cast(u64, block.first) << 32) | i)
        }

        order.sort()
        for key, i in order
        {
            let old = key & 0xFFFF_FFFF
            place[old] = cast(u32, i)
            sorted.add(.target.blocks[old])
        }

        .target.blocks = #move sorted
        for ref inst in .target.code
        {
            if inst.op == .Jump
            {
                inst.a = place[inst.a]
            }
            else if inst.op == .Branch
            {
                inst.a = place[inst.a]
                inst.b = place[inst.b]
            }
        }
    }

    // Remembers the current position.
    mtd const mark()->BuilderMark
    {
        return {
            values: .target.values.count,
            slots: .target.slots.count,
            blocks: .target.blocks.count,
            code: .target.code.count,
            arguments: .target.arguments.count,
            traps: .traps.count,
            shown: .target.shown.count,
            shadows: .shadows.count,
            block: .block,
            isDead: .isDead}
    }

    // Forgets everything added since `mark`.
    mtd rewind(mark: BuilderMark)
    {
        .target.values.resize(mark.values)
        .target.slots.resize(mark.slots)
        .target.blocks.resize(mark.blocks)
        .target.code.resize(mark.code)
        .target.arguments.resize(mark.arguments)
        .reached.resize(mark.blocks)
        .traps.resize(mark.traps)
        .target.shown.resize(mark.shown)
        .shadows.resize(mark.shadows)
        .marks.rewind(mark.code, mark.values)
        while not .guards.isEmpty() and .guards.back().at >= mark.code
        {
            .guards.removeBack()
        }

        while .origins.count != 0 and .origins.back().address >= mark.values
        {
            .origins.removeBack()
        }

        while not .wide.isEmpty() and .wide.back().address >= mark.values
        {
            .wide.removeBack()
        }

        .block  = mark.block
        .isDead = mark.isDead
        with .target.blocks[mark.block]
        {
            .count = cast(u32, mark.code) - .first
        }
    }

    // Tells that `copy` is the address `address`, and never becomes another one.
    mtd keepOrigin(address, copy: IrValue)
        where ends .origins
    {
        for i in .origins.count where .origins[i].address == address
        {
            var origin = .origins[i]
            origin.address = copy
            .origins.add(origin)
            break
        }
    }

    // Adds a value of type `type`.
    mtd newValue(type: IrType)->IrValue
        where ends .target.values
    {
        if .target.values.count == 0
        {
            .target.values.reserve(FirstCapacity)
        }

        return .target.addValue(type)
    }

    // Adds an instruction as it is, unless it cannot run.
    mtd emit(inst: IrInst)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        if .isDead
        {
            return
        }

        let hasRange = not .marks.ranges.isEmpty()
        if .checks != (hasRange ? .marks.ranges.back().checks : .All) or .levels != (hasRange ? .marks.ranges.back().levels : 0)
        {
            .marks.ranges.add(CheckRange{cast(u32, .target.code.count), .checks, .levels})
        }

        if .isGuarded != (not .guards.isEmpty() and .guards.back().isActive)
        {
            .guards.add(GuardRange{cast(u32, .target.code.count), .isGuarded})
        }

        if .target.code.count == 0
        {
            .target.code.reserve(FirstCapacity)
        }

        let added = ref .target.code.emplaceAddress()[0]
        deref added    = inst
        added.position = .position
        .target.blocks[.block].count += 1
    }

    // Tells the analysis of the values which operands the source gives to the operation that comes next.
    mtd markValue(kind: ValueMarkKind, type: IrType, a, b: IrValue, name = "")
        where ends .marks.values
    {
        if not .isDead
        {
            .marks.values.add(ValueMark{cast(u32, .target.code.count), kind, type, a, b, .position, name})
        }
    }

    // Starts a block or a statement: what is declared then ends with it.
    mtd openScope(isBlock: bool)
        where ends .marks.scopes
    {
        .marks.scopes.add(.extent)
        .extent = cast(u32, .marks.scopes.count - 1)
        .room   = isBlock ? .extent : .room
    }

    // Ends every block and statement inside `extent`, the first of them having started at instruction `first`, and in the
    // sources at `position`.
    mtd closeScopes(extent: u32, first: u64, position = 0_u32)
        where ends .marks.strict
    {
        if .isStrict
        {
            .marks.strict.add(StrictMark{.Scope, cast(u32, first), cast(u32, .target.code.count), .extent, position})
        }

        .extent = extent
    }

    // Tells the checkers of strict safety that a statement reads a value, or the place `offset` bytes after it, even when no
    // instruction does.
    mtd markUse(value: IrValue, isPlace: bool, offset: u64)
        where ends .marks.strict
    {
        .marks.strict.add(StrictMark{.Use, value, cast(u32, .target.code.count), isPlace ? cast(u32, offset) + 1 : 0, .position})
    }

    // Tells the analysis of the views what an address, or a register, stands for in the source.
    mtd markPlace(kind: PlaceMarkKind, value: IrValue, type: u32, position: u32, name = 0_u32, isDropped = false)
        where ends .marks.places
        where ends .marks.strict
    {
        let isTemporary = kind == .Temporary or kind == .VariadicPack
        let extent      = isTemporary ? .extent : kind == .Parameter or kind == .Cast ? FunctionScope : .room
        .marks.places.add(PlaceMark{cast(u32, .target.code.count), value, kind, isDropped, extent, position, name})
        .markType(value, type)
    }

    // Tells the checkers of strict safety the type of the place at an address, or of a register.
    mtd markType(value: IrValue, type: u32)
        where ends .marks.strict
    {
        if .isStrict
        {
            .marks.strict.add(StrictMark{.Place, value, 0, type, 0})
        }
    }

    // Tells the analysis of the views that a value ends what its field at this address points to.
    mtd markOwned(address: IrValue, offset: u64)
        where ends .marks.owned
    {
        for i in Math.min(.marks.owned.count, 8)
        {
            let known = .marks.owned[.marks.owned.count - 1 - i]
            if known.address == address and known.offset == offset
            {
                return
            }
        }

        .marks.owned.add(OwnedMark{address, offset})
    }

    // Tells the reports of the analysis which macro the code comes from now on.
    mtd markExpansion(number: u32)
        where ends .marks.expansions
    {
        .marks.expansions.add(ExpansionMark{cast(u32, .target.code.count), number})
    }

    // Tells the analysis of the views that some bytes leave the function. A register has no size.
    mtd markLeave(address: IrValue, type: u32, offset, size: u64, isBoxed: bool)
        where ends .marks.leaves
        where ends .marks.strict
    {
        if not .isDead
        {
            if .isStrict and offset == 0
            {
                .marks.strict.add(StrictMark{.Place, address, 0, type, 0})
            }

            .marks.leaves.add(LeaveMark{cast(u32, .target.code.count), address, offset, size, .position, isBoxed, type})
        }
    }

    // Tells the analysis of the views that a value is the address of one of the `count` elements of an array, which
    // take `size` bytes each, and returns it.
    mtd markElement(value: IrValue, count, size: u64, bounded = false, deferredOffset = 0_u64)->IrValue
        where ends .marks.elements
    {
        if not .isDead and count != 0 and size != 0 and count <= Swag.U32.Max / size
        {
            .marks.elements.add(ElementMark{value, cast(u32, (count - 1) * size + 1), bounded, deferredOffset, cast(u32, size)})
        }

        return value
    }

    // Tells the optimizer that the conversion just written, which gives `value`, is an index: it is never negative.
    mtd markIndex(value: IrValue)
    {
        let last = .target.code.count != 0 ? .target.code.backPtr() : null
        if last and last.op == .ExtendS and last.dst == value
        {
            last.detail = 1
        }
    }

    // Tells the analysis of the views that a word is a number, and returns it.
    mtd markCount(value: IrValue)->IrValue
        where ends .marks.counts
    {
        if not .isDead
        {
            .marks.counts.add(value)
        }

        return value
    }

    // Tells the analysis of the views that the store just written puts a number in its place, even when it comes from
    // an address.
    mtd markNumberStore()
        where ends .marks.numbers
    {
        if not .isDead
        {
            .marks.numbers.add(cast(u32, .target.code.count) - 1)
        }
    }

    // Tells the analysis of the views that the call just written puts right a value that was copied or moved.
    mtd markRenewal()
        where ends .marks.renewals
    {
        if not .isDead
        {
            .marks.renewals.add(cast(u32, .target.code.count - 1))
        }
    }

    // Tells the analysis of the releases that the call just written is a request to an allocator.
    mtd markRequest(kind: RequestKind, offset: u64)
        where ends .marks.requests
    {
        if not .isDead
        {
            .marks.requests.add({cast(u32, .target.code.count - 1), kind, offset})
        }
    }

    // Tells the strict checkers which field of a value the code names.
    mtd markField(mark: FieldMark)
        where ends .marks.fields
    {
        if .isStrict and not .isDead
        {
            .marks.fields.add(mark)
        }
    }

    // Tells the strict checkers which method of an interface the last call written since instruction `first` runs.
    mtd markMethod(function: u32, first: u64)
        where ends .marks.methods
    {
        for i in reversed(.target.code.count - first) where .isAsked and not .isDead
        {
            if .target.code[first + i].op == .CallIndirect
            {
                .marks.methods.add({cast(u32, first + i), function})
                return
            }
        }
    }

    // Tells the strict checkers that the trap just written stops what a condition refuses. `first` is where its code starts.
    mtd markCondition(mark: ConditionMark, first: u64)
        where ends .marks.conditions
    {
        if .isStrict and .target.code.back().op == .Trap
        {
            var added = mark
            added.at    = cast(u32, .target.code.count - 1)
            added.first = cast(u32, first)
            .marks.conditions.add(added)
        }
    }

    // Tells the analysis of the views that the call just written runs what a value does at its end.
    mtd markEnd()
        where ends .marks.ends
    {
        if not .isDead
        {
            .marks.ends.add(cast(u32, .target.code.count - 1))
        }
    }

    // Tells the analysis of the views that a value in memory went from a place to another, or was copied.
    mtd markTake(source: IrValue, sourceOffset: u64, target: IrValue, targetOffset, size: u64, isCopied, isStale: bool)
        where ends .marks.takes
    {
        if not .isDead
        {
            .marks.takes.add(TakeMark{cast(u32, .target.code.count), source, target, sourceOffset, targetOffset, size, isCopied, isStale})
        }
    }

    // Tells the analysis of the views that the call just written installs a context.
    mtd markContext(value: IrValue)
        where ends .marks.contexts
    {
        if not .isDead
        {
            .marks.contexts.add(ContextMark{cast(u32, .target.code.count - 1), value})
        }
    }

    // Tells the analysis of the values that a variable no longer has the value just copied from `source`.
    mtd markMove(source: IrValue, sourceOffset: u64, target: IrValue, targetOffset: u64, size, position, name: u32)
        where ends .marks.moves
    {
        if not .isDead
        {
            .marks.moves.add(MoveMark{cast(u32, .target.code.count), source, target, sourceOffset, targetOffset, size, position, name})
        }
    }

    // Adds an operation that writes a new value of type `type`.
    mtd compute(op: IrOp, type: IrType, a: IrValue = NoValue, b: IrValue = NoValue, imm = 0_u64)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        let result = .newValue(type)
        .emit({op: op, type: type, dst: result, a: a, b: b, imm: imm})
        return result
    }

    // Returns the address of byte `offset` of the module data, where nothing ever changes.
    mtd constantAddress(offset: u64)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        let result = .newValue(.I64)
        .emit({op: .GlobalAddress, type: .I64, dst: result, a: NoValue, b: NoValue, imm: offset, detail: 1})
        return result
    }

    // Compares two values of type `type`.
    mtd compare(op: IrOp, type: IrType, a, b: IrValue)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        let result = .newValue(.I8)
        .emit({op: op, type: type, dst: result, a: a, b: b})
        return result
    }

    // Writes `value` in the existing register `target`.
    mtd copyTo(target: IrValue, value: IrValue)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        .emit({op: .Copy, type: .target.values[target], dst: target, a: value, b: NoValue})
    }

    // Loads the bits of a constant.
    mtd constant(type: IrType, bits: u64)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values => .compute(.Const, type, imm: bits)

    // Reads memory at `address` plus `offset`.
    mtd load(type: IrType, address: IrValue, offset = 0_u64)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values => .compute(.Load, type, address, imm: offset)

    // Writes memory at `address` plus `offset`.
    mtd store(type: IrType, address: IrValue, offset: u64, value: IrValue)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
    {
        .emit({op: .Store, type: type, dst: NoValue, a: address, b: value, imm: offset})
    }

    // Returns `address` moved by `offset` bytes.
    mtd addressAt(address: IrValue, offset: u64)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        return offset == 0 ? address : .compute(.Add, .I64, address, .constant(.I64, offset))
    }

    // Reserves a stack variable and returns its address.
    mtd addSlot(size: u64, align: u32)->IrValue
    {
        if .target.slots.count == 0
        {
            .target.slots.reserve(FirstBlocks)
        }

        if align <= StackAlignment
        {
            let slot = .target.addSlot(cast(u32, Math.max(size, 1)), align)
            return .compute(.SlotAddress, .I64, slot)
        }

        // Its place starts at the first good address of a larger one.
        let slot   = .target.addSlot(cast(u32, Math.max(size, 1)) + align - StackAlignment, StackAlignment)
        let result = .newValue(.I64)
        .wide.add({result, slot, align})
        .emitWide(.wide.back())
        return result
    }

    private mtd emitWide(item: WideSlot)
    {
        let first = .compute(.SlotAddress, .I64, item.slot)
        let last  = .addressAt(first, item.align - StackAlignment)
        .emit({op: .And, type: .I64, dst: item.address, a: last, b: .constant(.I64, ~cast(u64, item.align - 1))})
    }

    // Computes again an address of [[addSlot]] that is not the start of its variable. Returns false for any other one.
    private mtd repeatWide(address: IrValue)->bool
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        for ref item in .wide where item.address == address
        {
            .emitWide(item)
            return true
        }

        return false
    }

    // Computes again the address of the variable `slot`, the last one reserved for `address`, on another path.
    mtd repeatSlot(slot: u32, address: IrValue)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        if .repeatWide(address)
        {
            return
        }

        .emit({op: .SlotAddress, type: .I64, dst: address, a: slot, b: NoValue})
    }

    // Computes again the address of a stack variable that only the instructions written since there
    // were `count` could have computed, for a path that does not run them.
    mtd repeatAddress(address: IrValue, count: u64)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        if .repeatWide(address)
        {
            return
        }

        for i in reversed(.target.code.count)
        {
            if i < count
            {
                return
            }

            let inst = .target.code[i]
            if inst.op == .SlotAddress and inst.dst == address
            {
                .emit(inst)
                return
            }
        }
    }

    // Copies `size` bytes between two places that do not overlap.
    mtd copyMemory(target: IrValue, targetOffset: u64, source: IrValue, sourceOffset, size: u64)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        if size != 0
        {
            let targetAddress = .addressAt(target, targetOffset)
            let sourceAddress = .addressAt(source, sourceOffset)
            .emit({op: .MemCopy, dst: NoValue, a: targetAddress, b: sourceAddress, imm: size})
        }
    }

    // Copies a vector of `size` bytes.
    mtd copyVector(target: IrValue, targetOffset: u64, source: IrValue, sourceOffset, size: u64)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        let targetAddress = .addressAt(target, targetOffset)
        let sourceAddress = .addressAt(source, sourceOffset)
        .emit({op: .MemCopy, dst: NoValue, a: targetAddress, b: sourceAddress, imm: size, detail: 1})
    }

    // Clears `size` bytes.
    mtd clearMemory(target: IrValue, offset, size: u64)
        where ends .guards
        where ends .marks.ranges
        where ends .target.code
        where ends .target.values
    {
        if size != 0
        {
            .emit({op: .MemZero, dst: NoValue, a: .addressAt(target, offset), b: NoValue, imm: size})
        }
    }

    // Calls a function: `op` states which kind, and `callee` which one.
    mtd call(op: IrOp, returnType: IrType, callee: u32, arguments: [..] const IrValue)->IrValue
        where ends .guards
        where ends .marks.ranges
        where ends .target.arguments
        where ends .target.code
        where ends .target.values
    {
        let first = cast(u32, .target.arguments.count)
        if first == 0
        {
            .target.arguments.reserve(FirstCapacity)
        }

        .target.arguments.add(arguments)
        let result = returnType == .Void ? NoValue : .newValue(returnType)
        .emit({op: op, type: returnType, dst: result, a: callee, b: first, imm: arguments.count})
        return result
    }
}

// Returns the checks whose tests can lead to a trap.
private func checksStoppedBy(code: IrTrap)->SafetyChecks
    where never writes
{
    switch code
    {
    case .Bounds:                        return .BoundCheck
    case .DivideByZero:                  return .Math
    case .Domain:                        return .Math
    case .Overflow, .BadShift, .BadCount: return .Overflow
    case .NullAddress:                   return .Null | .Expect
    case .InvalidCast:                   return .Assume | .DynCast
    default:                             return .Zero
    }
}

// Returns the number [[Compiler.IrOp.Trap]] uses for a trap.
func trapNumber(code: IrTrap)->u64 => cast(u64, cast(u8, code))
