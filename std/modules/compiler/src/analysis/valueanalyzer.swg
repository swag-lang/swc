#global internal

using Core

// Names what is known of a value.
enum ValueKind: u8
{
    Unknown     // Nothing, which never gives a message
    Bits        // It is the constant `bits`
    Slot        // It is the address of stack variable `slot`, plus `bits`
    Address     // It is another address, which is not null
    Moved       // For the word of a variable: `#move` abandoned the bytes of the mask `bits`, in move `slot`
}

struct ValueFact
{
    kind:  ValueKind
    isOld: bool     // An address that is older than the `#move` of what it shows
    slot:  u32
    bits:  u64
}

impl ValueFact
{
    #[Swag.Inline]
    {
        func opEquals(me, other: ValueFact)->bool
        {
            return .kind == other.kind and
                   .isOld == other.isOld and
                   .slot == other.slot and
                   .bits == other.bits
        }

        mtd const isNull()->bool => .kind == .Bits and .bits == 0
    }
}

private func knownFact(bits: u64)->ValueFact => {kind: .Bits, bits: bits}
private func slotFact(slot: u32, bits: u64, isOld = false)->ValueFact => {.Slot, isOld, slot, bits}

// Returns the fact of an address some bytes after another.
private func placeAt(base: ValueFact, offset: u64)->ValueFact
{
    return base.kind == .Slot ? slotFact(base.slot, base.bits + #wrap offset, base.isOld) : base
}

// Holds what is known of one cell.
private struct KnownCell
{
    cell: u32
    fact: ValueFact
}

// Holds a mistake that the values of a function prove.
struct ValueFinding
{
    id:       DiagnosticId
    position: u32        // Byte offset in the source, as in [[Compiler.IrInst]]
    name:     string     // Function whose argument is wrong, or nothing
    what:     string     // What it accepts
    move:     u32        // Index in the marks of the `#move` it is about, or `NoValue`
    view:     u32        // Index in the marks of the variable that shows what was moved, or `NoValue`
}

// Follows the values of one function along its paths, and finds the operations that always fail.
//
// A fact holds on every path that reaches its instruction, so that two paths that disagree leave
// nothing. A path that a known condition excludes is not followed: the checks of the program would
// otherwise look like mistakes of its source.
//
// It works on the IR before the optimizer, and keeps no reference to the program: two of them can work
// on two functions at the same time.
struct ValueAnalyzer
{
    findings: Array!{ValueFinding}     // Mistakes of the last function
    guards:   [2] u32 = [NoValue, NoValue]     // Functions that only look at the address that they receive

    private
    {
        graph:    FlowGraph
        fixed:    Array!{ValueFact}     // Fact of each value that has one definition
        cellOf:   Array!{u32}           // Cell of each value that has several ones, or `NoValue`
        slotCell: Array!{u32}           // First cell of each stack variable
        slotOf:   Array!{u32}           // Stack variable of each cell, or `NoValue`
        now:      Array!{ValueFact}     // Fact of each cell at the current instruction
        known:    Array!{u32}           // Cells of `now` with a fact
        knownAt:  Array!{u32}           // Place of each cell in `known`
        cells:    u64

        rows:     Array!{Array!{KnownCell}}     // Facts at the entry of the blocks that wait for their turn
        meets:    Array!{u32}     // Last meeting that found the fact of each cell on both sides
        meeting:  u32
        rowOf:    Array!{u32}     // Row of each block, or `NoValue`
        freeRows: Array!{u32}
        rowCount: u32
        rank:     Array!{u32}     // Place of each block in the order of the visit

        escaped:   Array!{bool}     // Whether something unknown can hold the address of each stack variable
        mayForget: bool             // One of these variables can have a known content

        isCyclic:  bool     // A path comes back to a block
        isWidened: bool     // A block where paths meet knows nothing, to end the visits
        isChanged: bool     // The last visit found something that the next one can use

        movedCell: u32      // Cell of the abandoned bytes of the first word of the variables, or `NoValue` without `#move`
        firstSlot: u32      // First cell of the variables
        hasMoved:  bool     // Some bytes can be abandoned

        checks:    Semantic.SafetyChecks
        nextRange: u64
        nextMark:  u64
        nextMove:  u64
    }
}

// The words followed in one stack variable. The others of a large array are unknown.
private const MaxWords = 32_u32

// The visits after which the blocks where paths meet know nothing.
private const MaxVisits = 16

impl ValueAnalyzer
{
    // Judges `function`, whose blocks are complete unless it has no code, and writes the result in `findings`.
    mtd analyze(function: *IrFunction, marks: *const FunctionMarks)
    {
        .findings.clear()
        if function.code.isEmpty()
        {
            return
        }

        .prepare(function, marks)
        var visits = 0
        while true
        {
            .isChanged = false
            .findings.clear()
            .visit(function, marks)
            visits += 1
            if not .isCyclic or not .isChanged
            {
                return
            }

            .isWidened = visits >= MaxVisits
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Paths

private impl ValueAnalyzer
{
    mtd prepare(function: *IrFunction, marks: *const FunctionMarks)
    {
        .graph.buildOrder(function)
        let values = function.values.count
        reset(ref .fixed, values, ValueFact{})
        reset(ref .cellOf, values, NoValue)

        // A value seen once gets the mark of a first definition, and one seen twice a cell.
        const Seen = NoValue - 1
        .cells = 0
        for i in function.paramCount
        {
            .cellOf[i] = Seen
        }

        for ref inst in function.code where writesValue(inst)
        {
            let cell = ref .cellOf[inst.dst]
            if deref cell == NoValue
            {
                deref cell = Seen
            }
            else if deref cell == Seen
            {
                deref cell = cast(u32, .cells)
                .cells     += 1
            }
        }

        for i in values where .cellOf[i] == Seen
        {
            .cellOf[i] = NoValue
        }

        // An address that a variable holds changes when what it shows is moved.
        let hasMoves = not marks.moves.isEmpty()
        if hasMoves
        {
            for ref view in marks.views where .cellOf[view.value] == NoValue
            {
                .cellOf[view.value] = cast(u32, .cells)
                .cells += 1
            }
        }

        .firstSlot = cast(u32, .cells)

        reset(ref .slotCell, function.slots.count, 0)
        for slot, i in function.slots
        {
            .slotCell[i] = cast(u32, .cells)
            .cells       += wordsOf(slot.size)
        }

        reset(ref .slotOf, .cells, NoValue)
        for i in function.slots.count
        {
            let last = i + 1 < function.slots.count ? .slotCell[i + 1] : cast(u32, .cells)
            for cell in .slotCell[i] until last
            {
                .slotOf[cell] = cast(u32, i)
            }
        }

        .hasMoved  = false
        .movedCell = NoValue
        if hasMoves
        {
            .movedCell = cast(u32, .cells)
            .cells     += .cells - .firstSlot
            .slotOf.resize(.cells)
            for i in .movedCell until cast(u32, .cells)
            {
                .slotOf[i] = .slotOf[i - .movedCell + .firstSlot]
            }
        }

        .known.clear()
        .meeting = 0
        reset(ref .now, .cells, ValueFact{})
        reset(ref .knownAt, .cells, 0)
        reset(ref .meets, .cells, 0)

        reset(ref .escaped, function.slots.count, false)

        let blocks = function.blocks.count
        reset(ref .rowOf, blocks, NoValue)
        reset(ref .rank, blocks, NoValue)
        .freeRows.clear()
        .rowCount  = 0
        .isWidened = false
        .isCyclic  = false
        for block, i in .graph.order
        {
            .rank[block] = cast(u32, i)
        }

        for block in .graph.order
        {
            let next = successorsOf(function.terminatorOf(block))
            .isCyclic = .isCyclic or
                        next.count > 0 and
                        .rank[next.first] <= .rank[block] or
                        next.count > 1 and
                        .rank[next.second] <= .rank[block]
        }
    }

    // Goes once through every block that a path reaches.
    mtd visit(function: *IrFunction, marks: *const FunctionMarks)
    {
        .clearCells()
        .meet(0)
        var carried = NoValue
        for block, i in .graph.order
        {
            if carried != block
            {
                let row = .rowOf[block]
                if row == NoValue
                {
                    continue
                }

                .clearCells()
                for ref entry in .rows[row]
                {
                    .setCell(entry.cell, entry.fact)
                }

                .hasMoved = .movedCell != NoValue

                if not .keepsRow(block)
                {
                    .rowOf[block] = NoValue
                    .freeRows.add(row)
                }
            }

            .mayForget = true
            .walk(function, block, marks)

            let last = function.terminatorOf(block)
            var next = successorsOf(last)
            if last.op == .Branch
            {
                let condition = .factOf(last.dst)
                if condition.kind == .Bits
                {
                    next = {1, condition.bits != 0 ? last.a : last.b, NoValue}
                }
            }

            // The next block needs no copy when it only comes from this one.
            carried = NoValue
            let following = i + 1 < .graph.order.count ? .graph.order[i + 1] : NoValue
            for target in [next.first, next.second] where target != NoValue
            {
                if function.code[function.blocks[target].first].op == .Trap
                {
                    continue
                }

                if target == following and .graph.predecessorsOf(target).count == 1
                {
                    carried = target
                }
                else
                {
                    .meet(target)
                }
            }
        }
    }

    // Tells whether the facts of a block are those of all the visits.
    mtd const keepsRow(block: u32)->bool => .isCyclic and .graph.predecessorsOf(block).count > 1

    // Gives the current facts to a block, which keeps those that all its paths agree on.
    mtd meet(block: u32)
    {
        var row = .rowOf[block]
        if row == NoValue
        {
            if .freeRows.isEmpty()
            {
                row       = .rowCount
                .rowCount += 1
                if .rows.count < .rowCount
                {
                    .rows.resize(.rowCount)
                }
            }
            else
            {
                row = .freeRows.popBack()
            }

            .rowOf[block] = row
            .isChanged    = .isChanged or .keepsRow(block)
            let entries = ref .rows[row]
            entries.clear()
            for cell in .known
            {
                entries.add(KnownCell{cell, .now[cell]})
            }

            return
        }

        .meeting += 1
        let entries = ref .rows[row]
        var kept    = 0_u64
        for i in entries.count
        {
            var entry = entries[i]
            if .now[entry.cell] == entry.fact and not .isWidened
            {
                .meets[entry.cell] = .meeting
                entries[kept]      = entry
                kept += 1
            }
            else if not .isWidened and joinFacts(ref entry.fact, .now[entry.cell])
            {
                .meets[entry.cell] = .meeting
                .isChanged         = .isChanged or entries[i].fact != entry.fact
                entries[kept]      = entry
                kept               += 1
            }
            else
            {
                .lose(entry.fact)
            }
        }

        if kept != entries.count
        {
            entries.resize(kept)
            .isChanged = true
        }

        for cell in .known where .meets[cell] != .meeting
        {
            .lose(.now[cell])
        }
    }

    mtd walk(function: *IrFunction, block: u32, marks: *const FunctionMarks)
    {
        let range = function.blocks[block]
        .startMarks(marks, range.first)
        for i in range.first until range.first + range.count
        {
            while .nextRange < marks.ranges.count and marks.ranges[.nextRange].at <= i
            {
                .checks    = marks.ranges[.nextRange].checks
                .nextRange += 1
            }

            while .nextMark < marks.values.count and marks.values[.nextMark].at <= i
            {
                .judge(ref marks.values[.nextMark])
                .nextMark += 1
            }

            while .nextMove < marks.moves.count and marks.moves[.nextMove].at <= i
            {
                .abandon(function, ref marks.moves[.nextMove], cast(u32, .nextMove))
                .nextMove += 1
            }

            .follow(function, marks, ref function.code[i])
        }
    }

    // Finds the first marks that follow instruction `first`.
    mtd startMarks(marks: *const FunctionMarks, first: u32)
    {
        var low, high = 0_u64
        high = marks.ranges.count
        while low < high
        {
            let middle = (low + high) / 2
            if marks.ranges[middle].at < first
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        .nextRange = low
        .checks    = low == 0 ? .All : marks.ranges[low - 1].checks

        low  = 0
        high = marks.values.count
        while low < high
        {
            let middle = (low + high) / 2
            if marks.values[middle].at < first
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        .nextMark = low
        .nextMove = 0
        while .nextMove < marks.moves.count and marks.moves[.nextMove].at < first
        {
            .nextMove += 1
        }
    }
}

// Keeps in `fact` what two paths say together, when they only disagree on what was moved.
//
// An address is only older than a move when it is on both paths, and a byte abandoned on both.
private func joinFacts(fact: *ValueFact, other: ValueFact)->bool
{
    if fact.kind != other.kind
    {
        return false
    }

    if fact.kind == .Moved
    {
        fact.bits &= other.bits
        return fact.bits != 0
    }

    fact.isOld = fact.isOld and other.isOld
    return fact.kind == .Slot and fact.slot == other.slot and fact.bits == other.bits
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Facts

private impl ValueAnalyzer
{
    func wordsOf(size: u32)->u32 => Math.min((size + 7) / 8, MaxWords)

    mtd const factOf(value: IrValue)->ValueFact
    {
        if value == NoValue
        {
            return {}
        }

        let cell = .cellOf[value]
        return cell == NoValue ? .fixed[value] : .now[cell]
    }

    // Forgets every cell.
    mtd clearCells()
    {
        for cell in .known
        {
            .now[cell] = {}
        }

        .known.clear()
    }

    #[Swag.Inline]
    mtd setCell(cell: u32, fact: ValueFact)
    {
        let isKnown = .now[cell].kind != .Unknown
        if isKnown != (fact.kind != .Unknown)
        {
            .listCell(cell, isKnown)
        }

        .now[cell] = fact
    }

    // Adds a cell to those with a fact, or takes it away.
    mtd listCell(cell: u32, isKnown: bool)
    {
        if not isKnown
        {
            .knownAt[cell] = cast(u32, .known.count)
            .known.add(cell)
            return
        }

        let last = .known.popBack()
        if last != cell
        {
            .known[.knownAt[cell]] = last
            .knownAt[last]         = .knownAt[cell]
        }
    }

    mtd setFact(value: IrValue, fact: ValueFact)
    {
        if value == NoValue
        {
            return
        }

        let cell = .cellOf[value]
        if cell != NoValue
        {
            .setCell(cell, fact)
            return
        }

        if .fixed[value] != fact
        {
            .fixed[value] = fact
            .isChanged    = true
        }
    }

    // Tells that a value goes where the analysis does not follow it.
    mtd lose(fact: ValueFact)
    {
        if fact.kind != .Slot or .escaped[fact.slot]
        {
            return
        }

        .escaped[fact.slot] = true
        .isChanged = true
        .mayForget = true
    }

    // Forgets what something unknown can write.
    //
    // A variable whose address was in one of these is forgotten too: finding one starts again.
    mtd forgetEscaped()
    {
        while .mayForget
        {
            .mayForget = false
            for i in reversed(.known.count)
            {
                let cell = .known[i]
                let slot = .slotOf[cell]
                if slot != NoValue and .escaped[slot]
                {
                    .lose(.now[cell])
                    .setCell(cell, {})
                }
            }
        }
    }

    // Forgets which bytes are abandoned, as a call can give a value to any of them.
    mtd forgetMoved()
    {
        if not .hasMoved
        {
            return
        }

        for i in reversed(.known.count) where .known[i] >= .movedCell
        {
            .setCell(.known[i], {})
        }

        .hasMoved = false
    }

    // Returns the move that abandoned one of the `count` bytes of a place, or `NoValue`. With `isWritten`, they
    // have a value again.
    mtd movedAt(function: *IrFunction, place: ValueFact, count: u64, isWritten = false)->u32
    {
        if not .hasMoved or place.kind != .Slot
        {
            return NoValue
        }

        var result = NoValue
        let limit  = cast(u64, wordsOf(function.slots[place.slot].size)) * 8
        let end    = place.bits < limit and count > limit - place.bits ? limit : place.bits + #wrap count
        var at     = place.bits
        while at < end and at < limit
        {
            let next = Math.min(at / 8 * 8 + 8, end)
            let cell = .movedCell + .slotCell[place.slot] - .firstSlot + cast(u32, at / 8)
            let mask = bytesOf(at & 7, next - at)
            var fact = .now[cell]
            if fact.kind == .Moved and fact.bits & mask != 0
            {
                result = fact.slot
                if isWritten
                {
                    fact.bits &= ~mask
                    .setCell(cell, fact.bits != 0 ? fact : {})
                }
            }

            at = next
        }

        return result
    }

    // Returns the mask of `count` bytes of a word.
    func bytesOf(first, count: u64)->u64 => ((1_u64 << count) - 1) << first

    // Follows a value given away by its variable: its bytes are abandoned, and what points to them is old.
    mtd abandon(function: *IrFunction, mark: *const MoveMark, index: u32)
    {
        let source = placeAt(.factOf(mark.source), mark.sourceOffset)
        let target = placeAt(.factOf(mark.target), mark.targetOffset)
        if source.kind != .Slot or
           target.kind == .Slot and
           target.slot == source.slot or
           target.kind != .Slot and
           .escaped[source.slot]
        {
            // It can also be moved to itself.
            return
        }

        let limit = cast(u64, wordsOf(function.slots[source.slot].size)) * 8
        let end   = Math.min(source.bits + mark.size, limit)
        var at    = source.bits
        while at < end
        {
            let next = Math.min(at / 8 * 8 + 8, end)
            let cell = .movedCell + .slotCell[source.slot] - .firstSlot + cast(u32, at / 8)
            let fact = .now[cell]
            let mask = bytesOf(at & 7, next - at) | (fact.kind == .Moved ? fact.bits : 0)
            .setCell(cell, {kind: .Moved, slot: index, bits: mask})
            at = next
        }

        .hasMoved  = true
        .mayForget = true
        for cell in .known
        {
            let fact = .now[cell]
            if fact.kind == .Slot and
               fact.slot == source.slot and
               fact.bits - #wrap source.bits < mark.size
            {
                .now[cell].isOld = true
            }
        }
    }

    // Writes `count` bytes of a stack variable, all zero or all unknown.
    mtd fill(function: *IrFunction, place: ValueFact, count: u64, isZero: bool)
    {
        let size  = cast(u64, function.slots[place.slot].size)
        let limit = cast(u64, wordsOf(function.slots[place.slot].size)) * 8
        if place.bits >= size
        {
            return
        }

        discard .movedAt(function, place, count, true)
        let end  = Math.min(count > size - place.bits ? size : place.bits + count, limit)
        var word = place.bits / 8
        while word * 8 < end
        {
            let isWhole = word * 8 >= place.bits and (word * 8 + 8 <= end or end == size)
            .setCell(.slotCell[place.slot] + cast(u32, word), isZero and isWhole ? knownFact(0) : {})
            word += 1
        }

        .mayForget = true
    }

    // Reads `size` bytes of a stack variable.
    mtd const wordAt(function: *IrFunction, place: ValueFact, size: u64)->ValueFact
    {
        if place.bits / 8 >= wordsOf(function.slots[place.slot].size)
        {
            return {}
        }

        let fact  = .now[.slotCell[place.slot] + place.bits / 8]
        let first = place.bits & 7
        if size == 8 and first == 0
        {
            return fact
        }

        if fact.kind != .Bits or first + size > 8
        {
            return {}
        }

        let shifted = fact.bits >> (first * 8)
        return knownFact(size == 8 ? shifted : shifted & ((1_u64 << (size * 8)) - 1))
    }

    // Writes `size` bytes of a stack variable.
    mtd writeWord(function: *IrFunction, place: ValueFact, size: u64, value: ValueFact)
    {
        let first = place.bits & 7
        discard .movedAt(function, place, size, true)
        let isHeld = place.bits / 8 < wordsOf(function.slots[place.slot].size) and first + size <= 8
        if value.kind == .Slot and (not isHeld or size != 8 or .escaped[place.slot])
        {
            .lose(value)
        }

        if not isHeld
        {
            .fill(function, place, size, false)
            return
        }

        let cell = .slotCell[place.slot] + cast(u32, place.bits / 8)
        let fact = .now[cell]
        .mayForget = true
        if size == 8
        {
            .setCell(cell, value)
        }
        else if fact.kind != .Bits or value.kind != .Bits
        {
            .setCell(cell, {})
        }
        else
        {
            let mask = ((1_u64 << (size * 8)) - 1) << (first * 8)
            .setCell(cell, knownFact((fact.bits & ~mask) | ((value.bits << (first * 8)) & mask)))
        }
    }

    mtd copy(function: *IrFunction, target, source: ValueFact, count: u64)
    {
        let isDirect = target.kind == .Slot and
                       source.kind == .Slot and
                       not .escaped[target.slot] and
                       (target.bits & 7) == 0 and
                       (source.bits & 7) == 0 and
                       (count & 7) == 0
        var word = 0_u64
        if source.kind == .Slot and target != source
        {
            let words = cast(u64, wordsOf(function.slots[source.slot].size))
            while word * 8 < count + (source.bits & 7) and source.bits / 8 + word < words
            {
                let fact = .now[.slotCell[source.slot] + source.bits / 8 + word]
                if isDirect
                {
                    .writeWord(function, slotFact(target.slot, target.bits + word * 8), 8, fact)
                }
                else
                {
                    .lose(fact)
                }

                word += 1
            }
        }

        if target.kind == .Slot
        {
            if target != source and (not isDirect or word * 8 < count)
            {
                let done = isDirect ? word * 8 : 0_u64
                .fill(function, slotFact(target.slot, target.bits + done), count - done, false)
            }
        }
        else
        {
            .forgetEscaped()
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Instructions

private impl ValueAnalyzer
{
    mtd report(id: DiagnosticId, check: Semantic.SafetyChecks, position: u32, name = "", what = "")
    {
        if .checks & check
        {
            .findings.add(ValueFinding{id, position, name, what, NoValue, NoValue})
        }
    }

    // Judges an access to `count` bytes, from `offset` after the address `base`.
    mtd access(function: *IrFunction, marks: *const FunctionMarks, base: IrValue, offset, count: u64, position: u32, isWritten: bool)
    {
        let address = .factOf(base)
        if .hasMoved and (address.isOld or not isWritten) and .checks & .Lifecycle
        {
            let move = .movedAt(function, placeAt(address, offset), count)
            if move != NoValue
            {
                var view = NoValue
                for ref item, i in marks.views where item.value == base
                {
                    view = cast(u32, i)
                }

                .findings.add(ValueFinding{isWritten ? .SanityErrWriteAfterMove : .SanityErrUseAfterMove, position, "", "", move, view})
            }
        }

        if address.isNull()
        {
            .report(.SanityErrNullDeref, .Null, position)
        }
        else if address.kind == .Slot and address.bits + #wrap offset >= function.slots[address.slot].size
        {
            .report(.SanityErrOutOfBounds, .BoundCheck, position)
        }
    }

    // Judges an operation of the source.
    mtd judge(mark: *const ValueMark)
    {
        let a = .factOf(mark.a)
        if a.kind != .Bits
        {
            return
        }

        switch mark.kind
        {
        case .Quotient:
            let b     = .factOf(mark.b)
            let least = 1_u64 << (sizeOf(mark.type) * 8 - 1)
            if b.kind == .Bits and a.bits == least and b.bits == maskOf(mark.type)
            {
                .report(.SanityErrIntegerOverflow, .Overflow, mark.position)
            }

        case .NotNegative:
            if numberOf(a.bits, mark.type) < 0
            {
                .report(.SanityErrInvalidArgument, .Math, mark.position, mark.name, "a nonnegative argument")
            }

        case .Unit:
            let number = numberOf(a.bits, mark.type)
            if number < -1 or number > 1
            {
                .report(.SanityErrInvalidArgument, .Math, mark.position, mark.name, "an argument from -1 through 1")
            }
        }
    }

    func numberOf(bits: u64, type: IrType)->f64
    {
        return type == .F32 ? cast(f64, cast #bit(f32, cast(u32, bits & 0xFFFF_FFFF))) : cast #bit(f64, bits)
    }

    mtd follow(function: *IrFunction, marks: *const FunctionMarks, inst: *const IrInst)
    {
        switch inst.op
        {
        case .Nop, .Breakpoint, .Jump, .Branch, .Return, .Trap, .Prefetch:
            break

        case .Const:
            .setFact(inst.dst, knownFact(inst.imm & maskOf(inst.type)))

        case .Copy:
            .setFact(inst.dst, .factOf(inst.a))

        case .SlotAddress:
            .setFact(inst.dst, slotFact(inst.a, inst.imm))

        case .GlobalAddress, .FuncAddress:
            .setFact(inst.dst, {kind: .Address})

        case .Load:
            let address = .factOf(inst.a)
            .access(function, marks, inst.a, inst.imm, sizeOf(inst.type), inst.position, false)
            var result: ValueFact
            if address.kind == .Slot
            {
                result = .wordAt(function, placeAt(address, inst.imm), sizeOf(inst.type))
            }

            .setFact(inst.dst, result)

        case .Store:
            let address = .factOf(inst.a)
            let value   = .factOf(inst.b)
            .access(function, marks, inst.a, inst.imm, sizeOf(inst.type), inst.position, true)
            if address.kind == .Slot
            {
                .writeWord(function, placeAt(address, inst.imm), sizeOf(inst.type), value)
            }
            else
            {
                .lose(value)
                .forgetEscaped()
            }

        case .MemZero:
            let address = .factOf(inst.a)
            .access(function, marks, inst.a, 0, inst.imm, inst.position, true)
            if address.kind == .Slot
            {
                .fill(function, address, inst.imm, true)
            }
            else
            {
                .forgetEscaped()
            }

        case .MemCopy:
            let target = .factOf(inst.a)
            let source = .factOf(inst.b)
            .access(function, marks, inst.a, 0, inst.imm, inst.position, true)
            .access(function, marks, inst.b, 0, inst.imm, inst.position, false)
            .copy(function, target, source, inst.imm)

        case .Select:
            let condition = .factOf(cast(u32, inst.imm))
            let a         = .factOf(inst.a)
            let b         = .factOf(inst.b)
            if condition.kind == .Bits
            {
                .setFact(inst.dst, condition.bits != 0 ? a : b)
            }
            else
            {
                .setUnknown(inst, a, a == b ? a : b)
            }

        case .Call, .CallHost, .CallIndirect:
            if inst.op == .CallIndirect and .factOf(inst.a).isNull()
            {
                .report(.SanityErrNullCall, .Null, inst.position)
            }

            if inst.op == .Call and (inst.a == .guards[0] or inst.a == .guards[1])
            {
                return
            }

            for i in inst.imm
            {
                .lose(.factOf(function.arguments[inst.b + i]))
            }

            .forgetEscaped()
            .forgetMoved()
            .setFact(inst.dst, {})

        default:
            .compute(function, inst)
        }
    }

    // Follows an operation without a rule of its own.
    mtd compute(function: *IrFunction, inst: *const IrInst)
    {
        let traits = traitsOf(inst)
        let a      = traits & .ReadsA ? .factOf(inst.a) : {}
        let b      = traits & .ReadsB ? .factOf(inst.b) : {}
        if traits & .Divides and b.isNull()
        {
            .report(.SanityErrDivisionZero, .Math, inst.position)
        }

        if traits & .Compares
        {
            .compare(inst, a, b)
            return
        }

        if a.kind == .Bits and traits & .Writes and not (traits & (IrTraits.ReadsImm | .LoadsMemory))
        {
            let result = traits & .ReadsB
                         ? (b.kind == .Bits ? foldBinary(inst.op, inst.type, a.bits, b.bits) : {})
                         : foldUnary(inst.op, inst.type, function.values[inst.a], a.bits)
            if result.isKnown
            {
                .setFact(inst.dst, knownFact(result.bits))
                return
            }
        }

        if inst.op == .Add or inst.op == .Sub
        {
            let base = a.kind == .Bits and inst.op == .Add ? b : a
            let by   = a.kind == .Bits and inst.op == .Add ? a : b
            if by.kind == .Bits and base.kind == .Slot
            {
                .setFact(inst.dst, slotFact(base.slot, inst.op == .Add ? base.bits + #wrap by.bits : base.bits - #wrap by.bits, base.isOld))
                return
            }

            if by.kind == .Bits and base.kind == .Address
            {
                .setFact(inst.dst, base)
                return
            }
        }

        .setUnknown(inst, a, b)
        if traits & .ReadsImm
        {
            .lose(.factOf(cast(u32, inst.imm)))
        }

        // An atomic access or an operation on vectors writes where `a` tells.
        if traits & .Effect
        {
            .forgetMoved()
            .forgetEscaped()
        }
    }

    // Tells that the result of `inst` is unknown, and can hold the address `a` or `b`.
    mtd setUnknown(inst: *const IrInst, a, b: ValueFact)
    {
        .lose(a)
        .lose(b)
        if writesValue(inst)
        {
            .setFact(inst.dst, a.kind == .Address and b == a ? a : {})
        }
    }

    mtd compare(inst: *const IrInst, a, b: ValueFact)
    {
        if a.kind == .Bits and b.kind == .Bits
        {
            let result = foldBinary(inst.op, inst.type, a.bits, b.bits)
            .setFact(inst.dst, result.isKnown ? knownFact(result.bits) : {})
            return
        }

        // An address is not null.
        let isAddress = a.kind != .Unknown and b.isNull() or b.kind != .Unknown and a.isNull()
        let isDecided = isAddress and (inst.op == .Eq or inst.op == .Ne)
        .setFact(inst.dst, isDecided ? knownFact(inst.op == .Ne ? 1 : 0) : {})
    }
}
