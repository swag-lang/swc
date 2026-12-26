#global internal

using Core, Swag

// Holds a view that outlives what it shows.
struct BorrowFinding
{
    id:          DiagnosticId = .SanityErrBorrowEscape
    position:    u32                   // Byte offset in the source, as in [[Compiler.IrInst]]
    source:      u32                   // Index in the marks of what the view shows
    destination: u32                   // Index in the marks of the variable that keeps it, or `NoValue`
    what:        string       = ""     // How it leaves
    route:       Array!{u32}           // Functions that gave the view, before the last one
}

// Holds some bytes read from memory, to be written somewhere else.
private struct BorrowPiece
{
    offset:  u64     // From the first byte
    size:    u64
    set:     PlaceSet
    isRange: bool     // As in [[Compiler.BorrowEntry]]
    isWeak:  bool
    fix:     u8
}

// Holds a number: `bits` plus any number of times `scale`.
private struct NumberFact
{
    bits:  u64
    scale: u32 = 1
}

// Holds what a call wrote for others, before something else wrote there.
private struct FormerStore
{
    position: u32
    set:      PlaceSet
    former:   u32     // As in [[Compiler.BorrowEntry]]
}

// The bytes of a closure: its function, then what it captures.
private const ClosureSize = 72_u64

// The visits after which the analysis of a function ends, whatever still changes.
private const MaxVisits = 24

// Follows the addresses that one function handles, and finds the views that outlive what they show.
//
// A fact holds on one of the paths that reach its instruction, at least: a view that only some of them
// give is enough to be wrong. Every address of a stack variable is known, and what comes from elsewhere is
// named after the place where the function found it, which its callers read in a [[Compiler.CallSummary]].
//
// It works on the IR before the optimizer. The summaries of the functions that it calls are only read.
struct BorrowAnalyzer
{
    findings: Array!{BorrowFinding}     // Mistakes of the last function
    table:    BorrowTable
    leaving:  BorrowState              // Memory at the ends of the function
    returned: PlaceSet                 // What it returns in a register
    writes:   u64                      // One bit for each parameter whose own bytes it can write
    hasLeft:  bool                     // An end was reached
    hasLent:  bool                     // It wrote an address that a parameter gives in the memory of its caller
    hasOwn:   bool                     // It wrote the address of one of its variables in memory that stays after it
    canTrap:  bool                     // One of its checks can fail, or it looks at the memory of others
    trapped:  Array!{TrappedWord}      // Addresses that are in the memory of its caller then
    isLeaky:  bool                     // It copies an address from a variable of the module to a place that lasts
    level:    MergeLevel               // How far it had to put together the places it reaches
    lost:     Array!{bool}             // Whether something unknown received each region that a parameter leads to
    changes:  Semantic.ViewChanges     // Changes of the storage that the views show
    missed:   u32                      // Function whose summary was needed and is still to come, or `NoValue`

    module:    maybe *const IrModule
    marks:     maybe *const KeptMarks
    summaries: maybe *const BorrowSummaries
    reader:    u32     // Number of the function
    function:  maybe *IrFunction
    graph:     FlowGraph
    now:       BorrowState     // Memory at the current instruction
    at:        u32             // Index of this instruction

    private
    {
        fixed:       Array!{PlaceSet}       // What each value that has one definition is
        numbers:     Array!{NumberFact}     // The same for the numbers
        defined:     Array!{bool}           // Whether each value has a definition before
        isMany:      Array!{bool}           // Whether each value has several definitions
        slotMark:    Array!{u32}            // Mark of each stack variable, or `NoValue`
        valueMark:   Array!{u32}            // Mark of the variable that each value or parameter is, or `NoValue`
        isCount:     Array!{bool}           // Words that are numbers for the program
        ownedFields: Array!{u32}            // First mark of an owned field at each address, or `NoValue`
        firstParam:  u32                    // Region of the first parameter
        results:     Array!{u32}            // Region of the result of each call met
        resultAt:    Array!{u32}            // Its instruction

        rows:      Array!{BorrowState}     // Memory at the entry of the blocks that wait for their turn
        rowOf:     Array!{u32}             // Row of each block, or `NoValue`
        freeRows:  Array!{u32}
        rowCount:  u32
        isWaiting: Array!{bool}     // Whether the memory at the entry of each block changed since its last turn
        walksAll:  bool             // A value changed that blocks can read without their entry having changed
        rank:      Array!{u32}
        scratch:   Array!{BorrowEntry}
        pieces:    Array!{BorrowPiece}
        mapped:    Array!{PlaceSet}
        given:     Array!{PlaceSet}
        formers:   Array!{FormerStore}
        leaked:    Array!{BorrowEntry}
        forgotten: Array!{u32}
        dropped:   Array!{u32}     // Regions that the end of a variable releases, and that it only points to
        ceded:     Array!{u32}     // Regions that a call gave after it wrote in the value that points to them
        lostAt:    Array!{u32}     // Number of the last loss that reached each region
        losing:    u32             // This number

        isCyclic:   bool
        isUnsure:   bool     // The call read the addresses it writes, or does not always write them
        isChanged:  bool
        visits:     u32
        nextLeave:  u64
        nextTake:   u64
        nextChange: u64
        renewal:    u64     // Next call that puts a value right
        context:    u64     // Next mark of a context
    }
}

impl BorrowAnalyzer
{
    // Judges `function`, whose blocks are complete, and writes the result in `findings`.
    mtd analyze(module: *const IrModule, function: *IrFunction, marks: *const KeptMarks, summaries: *const BorrowSummaries, level: MergeLevel, reader: u32)
        where .function keeps function
        where .marks keeps marks
        where .module keeps module
        where .summaries keeps summaries
        where .table.constants keeps summaries
    {
        .module          = module
        .function        = function
        .marks           = marks
        .summaries       = summaries
        .reader          = reader
        .missed          = NoValue
        .table.constants = summaries
        .table.read.clear()
        .table.queries.clear()
        .table.found.clear()
        .level   = level
        .isLeaky = false
        .prepare(function, false)
        while true
        {
            if .table.hasMerged
            {
                .level = .level == .Apart ? .Folded : .Merged
                .prepare(function, true)
            }

            // What was found in a turn stays true in the next ones, since the facts only grow.
            .isChanged = false
            .walksAll  = false
            .visit()
            if .missed != NoValue
            {
                // The analysis starts again once this summary is known.
                return
            }

            .visits += 1
            if .table.hasMerged
            {
                continue
            }

            if not .isCyclic or not .isChanged or .visits == MaxVisits
            {
                break
            }
        }

        if .hasLeft
        {
            .judgeEnd()
        }

        .changes.judge(me)
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Paths

// More bytes than those of any value.
private const EndedSize = 1_u64 << 40

// Returns whether an instruction is in a list of indices, which go up.
private func isMarked(marks: [..] const u32, at: u32)->bool
{
    var low, high = 0_u64
    high = marks.count
    while low < high
    {
        let middle = (low + high) / 2
        if marks[middle] < at
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low < marks.count and marks[low] == at
}

private impl BorrowAnalyzer
{
    mtd prepare(function: *IrFunction, isSame: bool)
    {
        .at      = Swag.U32.Max
        .visits  = 0
        .hasLeft = false
        .hasLent = false
        .hasOwn  = false
        .canTrap = false
        .trapped.clear()
        .returned = NoPlace
        .writes   = 0
        .leaving.entries.clear()
        .findings.clear()
        .changes.clear()
        .graph.buildOrder(function)
        .table.clear(isSame, .level)
        let marks  = unwrap .marks
        let values = function.values.count
        reset(ref .fixed, values, NoPlace)
        reset(ref .numbers, values, NumberFact{})
        reset(ref .isMany, values, false)
        reset(ref .valueMark, values, NoValue)
        reset(ref .isCount, values, false)
        for value in marks.counts where value < values
        {
            .isCount[value] = true
        }

        reset(ref .ownedFields, values, NoValue)
        reset(ref .slotMark, function.slots.count, NoValue)
        .lost.clear()
        .results.clear()
        .formers.clear()
        .dropped.clear()
        .ceded.clear()
        .resultAt.clear()
        for i in function.slots.count
        {
            discard .table.addRoot(.Slot, cast(u32, i))
        }

        .firstParam = cast(u32, .table.regions.count)
        for i in function.paramCount
        {
            let region = .table.addRoot(.Parameter, i)
            if function.values[i] == .I64 and not .isCount[i]
            {
                .fixed[i] = .table.only({region, 0, 0})
            }
        }

        // A mark names a stack variable by its address.
        for ref mark, i in marks.places where mark.value < values
        {
            .valueMark[mark.value] = cast(u32, i)
        }

        for ref mark, i in marks.owned where mark.address < values and .ownedFields[mark.address] == NoValue
        {
            .ownedFields[mark.address] = cast(u32, i)
        }

        reset(ref .defined, values, false)
        for i in function.paramCount
        {
            .defined[i] = true
        }

        for ref inst in function.code where writesValue(inst)
        {
            if inst.op == .SlotAddress and .valueMark[inst.dst] != NoValue
            {
                .slotMark[inst.a] = .valueMark[inst.dst]
            }
            else if .defined[inst.dst]
            {
                .isMany[inst.dst] = true
            }

            .defined[inst.dst] = true
        }

        let blocks = function.blocks.count
        reset(ref .rowOf, blocks, NoValue)
        reset(ref .isWaiting, blocks, false)
        reset(ref .rank, blocks, NoValue)
        .freeRows.clear()
        .rowCount = 0
        .isCyclic = false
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

    // Goes once through every block that a path reaches, and that something changed.
    mtd visit()
    {
        let function = unwrap .function
        if .visits == 0
        {
            .now.entries.clear()
            for i in function.paramCount where .isMany[i]
            {
                .now.setRegister(i, .fixed[i])
            }

            .meet(0)
        }

        var carried = NoValue
        for block, i in .graph.order
        {
            if carried != block
            {
                let row = .rowOf[block]
                if row == NoValue or not .isWaiting[block] and not .walksAll
                {
                    continue
                }

                .now.entries.clear()
                .now.entries.add(.rows[row].entries.toSlice())
                if not .keepsRow(block)
                {
                    .rowOf[block] = NoValue
                    .freeRows.add(row)
                }
            }

            .isWaiting[block] = false
            .walk(block)
            if .missed != NoValue
            {
                return
            }

            let last = function.terminatorOf(block)
            let next = successorsOf(last)
            if last.op == .Return
            {
                .leave(last.a, last.position)
            }

            // The next block needs no copy when it only comes from this one.
            carried = NoValue
            let following = i + 1 < .graph.order.count ? .graph.order[i + 1] : NoValue
            let never     = last.op == .Branch ? .neverTaken(block, last) : NoValue
            for target in [next.first, next.second] where target != NoValue
            {
                if target == never
                {
                    continue
                }

                if function.code[function.blocks[target].first].op == .Trap
                {
                    .meetTrap()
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

    // Returns the block that a branch never goes to, or `NoValue`: a value that is moved to another place is first
    // compared with it, and a variable of the function is not in what the caller gave.
    mtd const neverTaken(block: u32, last: *const IrInst)->u32
    {
        let function = unwrap .function
        let range    = function.blocks[block]
        if range.count < 2 or last.a == last.b
        {
            return NoValue
        }

        let test = ref function.code[range.first + range.count - 2]
        if test.op != .Eq and test.op != .Ne or test.dst != last.dst or not .areApart(.factOf(test.a), .factOf(test.b))
        {
            return NoValue
        }

        return test.op == .Eq ? last.a : last.b
    }

    // Returns whether two addresses are never the same, one of them being in a stack variable.
    mtd const areApart(first, second: PlaceSet)->bool
    {
        if first <= NullPlace or second <= NullPlace
        {
            return false
        }

        var isSlot = false
        for a in .table.placesOf(first)
        {
            let kind = .table.regions[a.region].kind
            for b in .table.placesOf(second)
            {
                let other = .table.regions[b.region].kind
                if a.region == b.region or
                   kind != .Slot and
                   other != .Slot or
                   kind == .Outside or
                   other == .Outside or
                   kind == .Result or
                   other == .Result
                {
                    return false
                }

                isSlot = true
            }
        }

        return isSlot
    }

    // Tells whether the facts of a block are those of all the visits.
    mtd const keepsRow(block: u32)->bool => .isCyclic and .graph.predecessorsOf(block).count > 1

    // Gives the current memory to a block, which keeps what each of its paths says.
    mtd meet(block: u32)
    {
        var row = .rowOf[block]
        if row != NoValue
        {
            let isMore = .rows[row].meet(ref .table, ref .now, ref .scratch)
            .isChanged        = .isChanged or isMore
            .isWaiting[block] = .isWaiting[block] or isMore
            return
        }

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

        .rowOf[block]     = row
        .isWaiting[block] = true
        .isChanged        = .isChanged or .keepsRow(block)
        .rows[row].entries.clear()
        .rows[row].entries.add(.now.entries.toSlice())
    }

    mtd walk(block: u32)
    {
        let function = unwrap .function
        let marks    = unwrap .marks
        let range    = function.blocks[block]

        // The blocks mostly come in the order of the instructions, and so do the marks.
        if range.first < .at
        {
            .renewal    = 0
            .context    = 0
            .nextTake   = 0
            .nextLeave  = 0
            .nextChange = 0
        }

        while .renewal < marks.renewals.count and marks.renewals[.renewal] < range.first
        {
            .renewal += 1
        }

        while .context < marks.contexts.count and marks.contexts[.context].at < range.first
        {
            .context += 1
        }

        while .nextTake < marks.takes.count and marks.takes[.nextTake].at < range.first
        {
            .nextTake += 1
        }

        while .nextLeave < marks.leaves.count and marks.leaves[.nextLeave].at < range.first
        {
            .nextLeave += 1
        }

        let changes = marks.changes.changes
        while .nextChange < changes.count and changes[.nextChange].at < range.first
        {
            .nextChange += 1
        }

        var next = .nextMark()
        for i in range.first until range.first + range.count
        {
            .at = i
            if i < next
            {
                .follow(ref function.code[i])
                continue
            }

            while .nextTake < marks.takes.count and marks.takes[.nextTake].at <= i
            {
                .take(ref marks.takes[.nextTake])
                .nextTake += 1
            }

            while .nextLeave < marks.leaves.count and marks.leaves[.nextLeave].at <= i
            {
                .judgeRaised(marks.leaves[.nextLeave])
                .nextLeave += 1
            }

            while .nextChange < changes.count and changes[.nextChange].at <= i
            {
                .changes.apply(me, ref changes[.nextChange])
                .nextChange += 1
            }

            next = .nextMark()
            .follow(ref function.code[i])
        }
    }

    // Returns the index of the next instruction that something must be done before.
    mtd const nextMark()->u32
    {
        let marks  = unwrap .marks
        let take   = .nextTake < marks.takes.count ? marks.takes[.nextTake].at : NoValue
        let raised = .nextLeave < marks.leaves.count ? marks.leaves[.nextLeave].at : NoValue
        let change = .nextChange < marks.changes.changes.count ? marks.changes.changes[.nextChange].at : NoValue
        return Math.min(Math.min(take, raised), change)
    }

    // Returns whether the bytes copied now are those of a value that its type is about to put right.
    mtd isTaken(source: PlaceSet, size: u64)->bool
    {
        // The hooks and their addresses come between the two.
        const MaxDistance = 6
        let takes = (unwrap .marks).takes
        for i in .nextTake until takes.count
        {
            let mark = ref takes[i]
            if mark.at > .at + MaxDistance
            {
                return false
            }

            if mark.size == size and .table.moved(.factOf(mark.source), mark.sourceOffset) == source
            {
                return true
            }
        }

        return false
    }

    // Returns a set as it is once a value has left `source`: what was in the value, or belonged to it, is in the new one.
    mtd afterTake(set, source: PlaceSet, size: u64)->PlaceSet
    {
        let rest  = .table.without(set, source, size)
        var isMet = false
        for place in .table.placesOf(rest)
        {
            isMet = isMet or .belongsTo(place, source)
        }

        if not isMet
        {
            return rest
        }

        var result = NullPlace
        for i in .table.placesOf(rest).count
        {
            let place = .table.placesOf(rest)[i]
            if not .belongsTo(place, source)
            {
                result = .table.join(result, .table.only(place))
            }
        }

        return result
    }

    // Returns whether an address is in what one of the values at `source` owns.
    mtd const belongsTo(place: BorrowPlace, source: PlaceSet)->bool
    {
        let root = .table.regions[place.region].root
        if root == place.region or not .table.isOwnedByRoot(place.region)
        {
            return false
        }

        for from in .table.placesOf(source) where from.region == root
        {
            return true
        }

        return false
    }

    // Moves or copies a value whose bytes are already in their new place.
    mtd take(mark: *const TakeMark)
    {
        let source = .table.moved(.factOf(mark.source), mark.sourceOffset)
        let target = .table.moved(.factOf(mark.target), mark.targetOffset)
        if source <= NullPlace or source == target
        {
            return
        }

        // The value no longer shows itself where it was.
        let fix = mark.isCopied ? CopiedFix : MovedFix
        for i in .table.placesOf(target).count
        {
            let place = .table.placesOf(target)[i]
            for index in .now.find(place.region, 0) until .now.entries.count
            {
                let entry = ref .now.entries[index]
                if entry.region != place.region
                {
                    break
                }

                if entry.touches(place, mark.size)
                {
                    entry.set = entry.isRange ? entry.set : .afterTake(entry.set, source, mark.size)
                    entry.fix = Math.max(entry.fix, fix)
                }
            }
        }

        // What it owns is now the business of the new place.
        if not mark.isCopied and
           .table.placesOf(source).count == 1 and
           .table.placesOf(source)[0].stride == 0
        {
            .pieces.clear()
            .put(source, mark.size, 0)
            let from  = .table.placesOf(source)[0]
            let index = .now.find(from.region, from.offset)
            if index < .now.entries.count
            {
                let entry = ref .now.entries[index]
                if entry.region == from.region and
                   entry.offset == from.offset and
                   entry.size == mark.size and
                   entry.set <= NullPlace
                {
                    entry.goal = target
                }
            }
        }
    }

    // Reaches an end of the function.
    mtd leave(value: IrValue, position: u32)
    {
        if value != NoValue
        {
            let set = .kept(.factOf(value))
            .returned = .table.join(.returned, .adopted(set))
            if not (unwrap .marks).keepsViews
            {
                let count = .findings.count
                .judgeLeaving(set, position, "a return value")
                for i in count until .findings.count
                {
                    .findings[i].route = .routeOf(value, .findings[i].source)
                }

                .judgeFresh(set, position)
            }
        }

        if not (unwrap .marks).keepsViews and not Slice.contains(.marks.failures, .at)
        {
            .judgeResult(position)
        }

        for i in .now.entries.count
        {
            let entry = .now.entries[i]
            if not entry.isRange and
               entry.set > NullPlace and
               entry.region != RegisterRegion and
               .isOutside(entry.region)
            {
                .now.entries[i].set = Math.max(.kept(entry.set, true), NullPlace)
            }
        }

        if .hasLeft
        {
            discard .leaving.meet(ref .table, ref .now, ref .scratch)
        }
        else
        {
            .leaving.entries.add(.now.entries.toSlice())
        }

        .hasLeft = true
    }

    // Returns a set with the fields that own what the function created, when they lead to one of its addresses.
    mtd adopted(set: PlaceSet)->PlaceSet
    {
        var result = set
        for i in .table.placesOf(set).count
        {
            let place = .table.placesOf(set)[i]
            if not .table.isCreated(place.region) or place.stride != 0
            {
                continue
            }

            for ref mark in (unwrap .marks).owned
            {
                let field = .table.placesOf(.table.moved(.fixedFact(mark.address), mark.offset))
                if field.count != 1 or
                   field[0].stride != 0 or
                   .table.regions[.table.regions[field[0].region].root].kind != .Parameter
                {
                    continue
                }

                let owner = field[0]
                let index = .now.find(owner.region, owner.offset)
                if index >= .now.entries.count
                {
                    continue
                }

                let entry = .now.entries[index]
                let held  = .table.placesOf(entry.set)
                if entry.place() == owner and
                   not entry.isRange and
                   held.count == 1 and
                   held[0].region == place.region and
                   held[0].stride == 0
                {
                    let distance = place.offset - #wrap held[0].offset
                    let start    = .table.content(owner, true)
                    result = .table.join(result, .table.moved(.table.only(start), distance))
                }
            }
        }

        return result
    }

    // Returns the addresses of a set as they are now: what a value owned when it was moved is in its new place, and
    // what it gave away otherwise is left out unless `isAll` is set.
    mtd kept(set: PlaceSet, isAll = false)->PlaceSet
    {
        var hasGone = false
        for place in .table.placesOf(set)
        {
            hasGone = hasGone or .gapOf(place.region) != null
        }

        if not hasGone
        {
            return set
        }

        // A value can come back to a place that it left.
        const MaxMoves = 4
        var result = NullPlace
        for i in .table.placesOf(set).count
        {
            var place = .table.placesOf(set)[i]
            for turn in MaxMoves + 1
            {
                let gap = .gapOf(place.region)
                if gap == null or isAll and gap.goal == NoPlace
                {
                    result = .table.join(result, .table.only(place))
                    break
                }

                if turn == MaxMoves or .table.placesOf(gap.goal).count != 1
                {
                    break
                }

                let region = .table.regions[place.region]
                let goal   = .table.placesOf(gap.goal)[0]
                var next   = .table.content(goal.after({0, 0, region.offset - #wrap gap.offset}), true)
                if next.stride == 0
                {
                    next.stride = place.stride
                    next.offset = place.offset
                    next.first  = place.first
                    next.last   = place.last
                }

                place = next
            }
        }

        return result
    }

    // Returns what tells that the field from which the address of a region was read is null now, or null when it can
    // still hold it.
    mtd const gapOf(region: u32)->maybe *const BorrowEntry
    {
        let known = ref .table.regions[region]
        if known.kind != .Content or not known.isOwned or known.stride != 0
        {
            return null
        }

        for i in .now.find(known.parent, 0) until .now.entries.count
        {
            let entry = ref .now.entries[i]
            if entry.region != known.parent or entry.offset > known.offset
            {
                break
            }

            if not entry.isWeak and
               entry.stride == 0 and
               entry.set <= NullPlace and
               known.offset - entry.offset < entry.size
            {
                return entry
            }
        }

        return null
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Facts

private impl BorrowAnalyzer
{
    #[Swag.Inline]
    internal mtd const factOf(value: IrValue)->PlaceSet
    {
        return value == NoValue ? NoPlace : .isMany[value] ? .now.register(value) : .fixed[value]
    }

    // Returns what a value is on every path, when one instruction gives it.
    #[Swag.Inline]
    internal mtd const fixedFact(value: IrValue)->PlaceSet => value == NoValue or .isMany[value] ? NoPlace : .fixed[value]

    // Returns the mark of a stack variable or of a parameter, whose region is `root`, or `NoValue`.
    internal mtd const markOf(root: u32)->u32
    {
        let item = ref .table.regions[root]
        return item.kind == .Slot ? .slotMark[item.index] : .valueMark[item.index]
    }

    // Returns the region of the variable whose address is a value that a mark names, or `NoValue` for one in registers.
    internal mtd const slotOf(value: IrValue)->u32
    {
        let places = .table.placesOf(.fixedFact(value))
        if places.count != 1 or .table.regions[places[0].region].kind != .Slot
        {
            return NoValue
        }

        let region = places[0].region
        return .slotMark[.table.regions[region].index] == .valueMark[value] ? region : NoValue
    }

    internal mtd const numberOf(value: IrValue)->NumberFact => value == NoValue or .isMany[value] ? NumberFact{} : .numbers[value]

    mtd setFact(value: IrValue, set: PlaceSet)
    {
        if value == NoValue or .isCount[value]
        {
            return
        }

        if .isMany[value]
        {
            .now.setRegister(value, set)
        }
        else if .fixed[value] != set
        {
            // The blocks that read it come later.
            .fixed[value] = set
            .isChanged    = true
            .walksAll     = .walksAll or .visits != 0
        }

        let mark = .valueMark[value]
        if set > NullPlace and mark != NoValue and (unwrap .marks).places[mark].kind == .Named
        {
            .judgeKept(set, mark, (unwrap .function).code[.at].position, false)
        }
    }

    // Returns the region of what the current call returns.
    mtd resultRegion()->u32
    {
        for i in reversed(.resultAt.count) where .resultAt[i] == .at
        {
            return .results[i]
        }

        let region = .table.addRoot(.Result, .at)
        .results.add(region)
        .resultAt.add(.at)
        return region
    }

    // Returns whether the field at an address belongs to a value that ends what it points to.
    mtd const isOwnedField(address: IrValue, offset: u64)->bool
    {
        let marks = unwrap .marks
        var index = .ownedFields[address]
        while index != NoValue and index < marks.owned.count
        {
            let mark = ref marks.owned[index]
            if mark.address == address and mark.offset == offset
            {
                return true
            }

            index += 1
        }

        return false
    }

    // Returns whether the caller, or another function, can read a region.
    internal mtd const isOutside(region: u32)->bool
    {
        let known = .table.regions[region].root
        let root  = ref .table.regions[known]
        if root.kind == .Slot or root.kind == .Result
        {
            // What a call gives can be new, and then ends with what leads to it.
            return false
        }

        return root.kind != .Parameter or region != known or not .isCopy(root.index)
    }

    // Returns whether a parameter points to a value given to the function alone.
    mtd const isCopy(param: u32)->bool
    {
        let mark = .valueMark[param]
        return mark != NoValue and (unwrap .marks).places[mark].kind == .Parameter
    }

    // Returns the mark of what ends with the function or before, and holds the bytes of a region, or `NoValue`.
    internal mtd const holderOf(region: u32)->u32
    {
        let known = ref .table.regions[region]
        let root  = ref .table.regions[known.root]
        if root.kind == .Slot
        {
            let mark     = .slotMark[root.index]
            let isCaught = mark != NoValue and (unwrap .marks).places[mark].kind == .Caught
            return region == known.root or isCaught or .table.isOwnedByRoot(region) ? mark : NoValue
        }

        return root.kind == .Parameter and region == known.root and .isCopy(root.index) ? .valueMark[root.index] : NoValue
    }

    // Reads the memory that a set of addresses shows.
    mtd read(address: PlaceSet, isOwned: bool)->PlaceSet
    {
        var result = NullPlace
        for i in .table.placesOf(address).count
        {
            let place = .table.placesOf(address)[i]
            if place.isWord()
            {
                result = .table.join(result, .now.read(ref .table, place, isOwned))
            }
        }

        return result
    }

    // Collects in `pieces` what is known of `size` bytes at some addresses.
    mtd gather(address: PlaceSet, size: u64)
    {
        .pieces.clear()
        let count = .table.placesOf(address).count
        for i in count
        {
            let place = .table.placesOf(address)[i]
            if place.isWord()
            {
                .gatherOne(place, size, count > 1)
            }
        }
    }

    // Adds a piece, with those of the same bytes.
    mtd addPiece(added: BorrowPiece)
    {
        // Less than a word shows nothing.
        var piece = added
        if piece.isRange and piece.size < 8
        {
            piece.set     = NullPlace
            piece.isRange = false
        }

        for ref known in .pieces
        {
            if known.offset == piece.offset and
               known.size == piece.size and
               known.isRange == piece.isRange and
               known.fix == piece.fix
            {
                known.set    = .table.join(known.set, piece.set)
                known.isWeak = known.isWeak and piece.isWeak
                return
            }
        }

        .pieces.add(piece)
    }

    // Adds what was there when the function started.
    mtd gatherFirst(place: BorrowPlace, first, last: u64, isWeak: bool)
    {
        if first < last and .table.regions[place.region].kind != .Slot
        {
            let from = place.after({region: 0, stride: 0, offset: first})
            .addPiece(BorrowPiece{first, last - first, .table.only(from), true, isWeak})
        }
    }

    mtd gatherOne(place: BorrowPlace, size: u64, isWeak: bool)
    {
        if place.stride != 0
        {
            .gatherFirst(place, 0, size, true)
        }

        var done  = 0_u64
        var index = .now.find(place.region, 0)
        while index < .now.entries.count and .now.entries[index].region == place.region
        {
            let entry = .now.entries[index]
            index += 1
            if not entry.touches(place, size)
            {
                continue
            }

            if entry.stride != 0 or place.stride != 0
            {
                let step  = cast(u64, commonStride(entry.stride, place.stride))
                let ahead = (entry.offset - #wrap place.offset) % step
                let set   = size == 8 ? entry.shownTo(ref .table, place) : entry.set
                if ahead < size and set > NullPlace
                {
                    .addPiece(BorrowPiece{ahead, Math.min(entry.size, size - ahead), set, entry.isRange, true, entry.fix})
                }

                continue
            }

            let isLate = entry.offset >= place.offset
            let first  = isLate ? entry.offset - place.offset : 0_u64
            let last   = Math.min(entry.offset + entry.size - place.offset, size)
            .gatherFirst(place, done, first, isWeak)
            if entry.isWeak
            {
                .gatherFirst(place, Math.max(first, done), last, true)
            }

            // A part of an address is nothing.
            if entry.isRange or entry.set <= NullPlace or isLate and last - first == entry.size
            {
                let set = isLate ? entry.set : .table.moved(entry.set, place.offset - entry.offset)
                .addPiece(BorrowPiece{first, last - first, set, entry.isRange, isWeak or entry.isWeak, entry.fix})
            }

            done = Math.max(done, last)
        }

        if place.stride == 0
        {
            .gatherFirst(place, done, size, isWeak)
        }
    }

    // Returns whether the caller gave the address of a region, or a call returned it: two of them can be one thing.
    mtd const isLent(region: u32)->bool
    {
        let item = ref .table.regions[region]
        return item.kind == .Parameter and not .isCopy(item.index) or item.kind == .Result
    }

    // Notes that something can copy what the variables of others hold now, which then lasts even when it is
    // cleared. Only a closure counts, which is what others call later: a word is too common to tell. A `target` is the only function that does so, and it is in the variable.
    mtd leak(target: PlaceSet)
    {
        for ref entry in .now.entries
        {
            if entry.region == RegisterRegion
            {
                break
            }

            let kind = .table.regions[entry.region].kind
            if entry.set > NullPlace and
               entry.isRange and
               entry.size == ClosureSize and
               (kind == .Parameter or kind == .Global) and
               .isOutside(entry.region) and
               (target <= NullPlace or .holdsCode(entry, target))
            {
                entry.isLeaked = true
            }
        }
    }

    // Notes the same for the bytes that `pieces` read in a parameter, which can be those of another one.
    mtd leakAliases()
    {
        let last = .firstParam + (unwrap .function).paramCount
        for ref piece in .pieces
        {
            for place in .table.placesOf(piece.set)
            {
                let region = ref .table.regions[place.region]
                let isRead = region.kind == .Content and region.stride == 0
                if place.stride != 0 or not piece.isRange and not isRead
                {
                    continue
                }

                let from   = piece.isRange ? place.region : region.parent
                let offset = piece.isRange ? place.offset : region.offset
                if not .isLent(from)
                {
                    continue
                }

                for i in .now.find(.firstParam, 0) until .now.entries.count
                {
                    let entry = ref .now.entries[i]
                    if entry.region >= last
                    {
                        break
                    }

                    if entry.region != from and
                       entry.set > NullPlace and
                       entry.touches({entry.region, 0, offset}, piece.size)
                    {
                        entry.isLeaked = true
                    }
                }
            }
        }
    }

    // Returns whether `pieces` holds no address: a null closure is a copy of constant bytes.
    mtd isClearing()->bool
    {
        for ref piece in .pieces
        {
            for place in .table.placesOf(piece.set)
            {
                if not piece.isRange or
                   place.region != GlobalRegion or
                   place.stride != 0 or
                   .table.isVariable(place.offset)
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns whether a set shows a variable of the function, or what its caller gave without reading memory.
    mtd const isGiven(set: PlaceSet)->bool
    {
        for place in .table.placesOf(set)
        {
            let kind = .table.regions[place.region].kind
            if kind == .Slot or kind == .Parameter
            {
                return true
            }
        }

        return false
    }

    // Keeps what something copied before it is cleared.
    mtd keepLeaked(place: BorrowPlace, size: u64)
    {
        for i in .now.find(place.region, 0) until .now.entries.count
        {
            let entry = .now.entries[i]
            if entry.region != place.region
            {
                break
            }

            if entry.isLeaked and entry.touches(place, size) and .isGiven(entry.set)
            {
                .leaked.add(entry)
            }
        }

        for ref entry in .leaked
        {
            .now.addWeak(ref .table,
                         BorrowEntry{
                             region: OutsideRegion,
                             stride: 1,
                             offset: entry.position,
                             size: entry.size,
                             set: entry.set,
                             isRange: entry.isRange,
                             isCall: true,
                             position: entry.position})
        }

        .leaked.clear()
    }

    // Returns whether the function that `target` shows was read in what an entry tells about.
    mtd const holdsCode(entry: *const BorrowEntry, target: PlaceSet)->bool
    {
        for place in .table.placesOf(target)
        {
            for from in .table.placesOf(entry.set)
            {
                let region = ref .table.regions[place.region]
                let isRead = region.kind == .Content and
                             region.parent == from.region and
                             region.offset - #wrap from.offset < entry.size
                if entry.isRange ? isRead : place == from
                {
                    return true
                }
            }
        }

        return false
    }

    // Writes `pieces` at some addresses, whose `size` bytes then hold nothing else.
    mtd put(address: PlaceSet, size: u64, position: u32, isCall = false, isWeak = false, isLasting = false)
    {
        if not isLasting and address <= NullPlace
        {
            return
        }

        if isLasting
        {
            // Something keeps it in a place that nothing tells about.
            .share(address)
            for i in .pieces.count
            {
                let piece = .pieces[i]
                if piece.set <= NullPlace
                {
                    continue
                }

                if not piece.isRange
                {
                    .judgeStored(OutsideRegion, piece.set, position, isCall)
                }

                .now.addWeak(ref .table,
                             BorrowEntry{
                                 region: OutsideRegion,
                                 stride: 1,
                                 offset: position,
                                 size: piece.size,
                                 set: piece.set,
                                 isRange: piece.isRange,
                                 fix: piece.fix,
                                 isCall: isCall,
                                 isUnsure: isCall and .isUnsure,
                                 position: position})
            }

            return
        }

        .share(address)
        let count = .table.placesOf(address).count
        for i in count
        {
            let place   = .table.placesOf(address)[i]
            let region  = .table.regions[place.region]
            let isAlone = count == 1 and
                          place.stride == 0 and
                          region.stride == 0 and
                          region.kind != .Outside and
                          not isWeak
            let hasReads = region.kind != .Slot or region.firstChild != NoValue
            var former   = 0_u32
            var goal     = NoPlace
            if isAlone
            {
                if .isClearing() and (region.kind == .Parameter or region.kind == .Global)
                {
                    .keepLeaked(place, size)
                }

                former = region.kind != .Slot and size == 8 ? .formerAt(place) : 0
                goal   = hasReads ? .now.goalAt(ref .table, place) : NoPlace
                .now.cut(ref .table, place, size)
                if hasReads and .pieces.isEmpty()
                {
                    discard .now.insert(ref .table, BorrowEntry{region: place.region, offset: place.offset, size: size, set: NullPlace, isCall: isCall, position: position, goal: goal})
                }
            }

            for j in .pieces.count
            {
                let piece = .pieces[j]
                if not place.isWord()
                {
                    break
                }

                if piece.set <= NullPlace and (not isAlone or not hasReads or piece.isWeak)
                {
                    continue
                }

                if not piece.isRange
                {
                    .judgeStored(place.region, piece.set, position, isCall)
                    .noteLent(place.region, piece.set)
                }

                // A value that can be one of several, and one of any variable, can also end with the function.
                let isGuess = isCall ? .isUnsure : count > 1 and .table.isAnywhere(place.region)
                let part    = place.after({0, 0, piece.offset})
                let entry   = BorrowEntry{
                    region: place.region,
                    stride: place.stride,
                    offset: part.offset,
                    first: part.first,
                    last: part.last,
                    size: piece.size,
                    set: Math.max(piece.set, NullPlace),
                    isRange: piece.isRange,
                    fix: piece.fix,
                    isCall: isCall,
                    isUnsure: isGuess,
                    position: position,
                    former: piece.set > NullPlace ? former : 0,
                    goal: piece.set <= NullPlace and not piece.isWeak ? .table.moved(goal, piece.offset) : NoPlace}
                if isAlone and not piece.isWeak
                {
                    discard .now.insert(ref .table, entry)
                }
                else
                {
                    .now.addWeak(ref .table, entry)
                }
            }
        }
    }

    // Follows `pieces` to a place that lasts, when they were read in one.
    mtd share(target: PlaceSet)
    {
        for place in .table.placesOf(target)
        {
            let kind = .table.regions[.table.regions[place.region].root].kind
            if kind != .Global and kind != .Outside
            {
                return
            }
        }

        .leakAliases()
        for ref piece in .pieces where not piece.isRange and .isFound(piece.set)
        {
            // What it keeps can be an address that is only there while it runs.
            .meetTrap()
            break
        }

        for ref piece in .pieces where piece.isRange and piece.size == ClosureSize
        {
            for place in .table.placesOf(piece.set)
            {
                let isGlobal = place.region == GlobalRegion
                if isGlobal and (place.stride != 0 or .table.isVariable(place.offset))
                {
                    .isLeaky = true
                    .leak(NoPlace)
                    return
                }
            }
        }
    }

    // Returns whether one of the addresses was read in memory that a variable of the module leads to, which others own.
    mtd isFound(set: PlaceSet)->bool
    {
        for place in .table.placesOf(set)
        {
            // The analysis only names the first address that a variable of the module leads to.
            let region = ref .table.regions[place.region]
            if place.stride == AnyWord and
               region.kind == .Content and
               region.parent == GlobalRegion and
               region.stride == 0 and
               .table.isVariable(region.offset)
            {
                return true
            }
        }

        return false
    }

    // Keeps what a call wrote at a place that another store takes, and returns its number plus one.
    mtd formerAt(place: BorrowPlace)->u32
    {
        let index = .now.find(place.region, place.offset)
        if index == .now.entries.count
        {
            return 0
        }

        let entry = .now.entries[index]
        if entry.region != place.region or
           entry.offset != place.offset or
           not entry.isCall or
           entry.isUnsure or
           entry.isRange or
           entry.set <= NullPlace
        {
            return 0
        }

        // One is always after those that it follows.
        for known, i in .formers where known.position == entry.position and known.set == entry.set
        {
            return cast(u32, i + 1)
        }

        .formers.add(FormerStore{entry.position, entry.set, entry.former})
        return cast(u32, .formers.count)
    }

    // Starts to collect with `loseMore` the addresses given to something unknown.
    mtd openLoss()
    {
        .forgotten.clear()
        .losing += 1
        if .lostAt.count < .table.regions.count
        {
            .lostAt.resize(.table.regions.count)
        }
    }

    // Follows what was collected, which something unknown can write.
    mtd lose()
    {
        var i = 0_u64
        while i < .forgotten.count
        {
            let region = .forgotten[i]
            i += 1
            let root = ref .table.regions[.table.regions[region].root]
            if root.kind == .Parameter
            {
                if .lost.count <= region
                {
                    .lost.resize(.table.regions.count)
                }

                .lost[region] = true
            }

            if not .table.regions[region].isWritten
            {
                continue
            }

            let first = .now.find(region, 0)
            var last  = first
            var nulls = 0_u64
            while last < .now.entries.count and .now.entries[last].region == region
            {
                let set = .now.entries[last].set
                nulls += set <= NullPlace ? 1 : 0
                last  += 1
                if set > NullPlace
                {
                    .loseMore(set)
                }
            }

            if .table.regions[region].kind == .Slot
            {
                .now.forget(region)
                continue
            }

            // A field that was null can have a value now.
            while nulls != 0
            {
                last -= 1
                if .now.entries[last].set <= NullPlace
                {
                    .now.entries.removeAtOrdered(last)
                    nulls -= 1
                }
            }
        }
    }

    mtd loseMore(set: PlaceSet)
    {
        for place in .table.placesOf(set)
        {
            if .lostAt[place.region] != .losing
            {
                .lostAt[place.region] = .losing
                .forgotten.add(place.region)
            }
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Judgments

private impl BorrowAnalyzer
{
    internal mtd report(id: DiagnosticId, position, source, destination: u32, what: string)
    {
        // What has no name is made at one place, and only its first way out counts.
        let isNamed = (unwrap .marks).places[source].name != 0
        for ref known in .findings
        {
            if known.position == position and known.id == id or not isNamed and known.source == source
            {
                return
            }
        }

        .findings.add(BorrowFinding{id, position, source, destination, what})
    }

    // Returns the message about what a mark names, `other` being the one of a variable.
    internal mtd const messageOf(mark: u32, other: DiagnosticId)->DiagnosticId
    {
        switch (unwrap .marks).places[mark].kind
        {
        case .Temporary: return .SanityErrBorrowTemporary
        case .Frame:     return .SanityErrBorrowMaterialized
        case .Cast:      return .SanityErrBorrowEscape
        default:         return other
        }
    }

    // Returns the mark of what an address shows, when it ends with the function, or `NoValue`.
    //
    // What a variable owns is not judged yet: it can go to another place, or be shown by an element that is read.
    internal mtd const sourceOf(region: u32)->u32 => .holderOf(region)

    mtd const isTemporary(mark: u32)->bool => (unwrap .marks).places[mark].kind == .Temporary

    // Judges addresses that leave the function.
    mtd judgeLeaving(set: PlaceSet, position: u32, what: string, isError = false)
    {
        for place in .table.placesOf(set)
        {
            var source = .sourceOf(place.region)
            if source == NoValue and
               .dropped.contains(place.region) and
               not .ceded.contains(place.region) and
               not .table.isBlurred(place)
            {
                source = .slotMark[.table.regions[.table.regions[place.region].root].index]
            }

            if source != NoValue
            {
                // An error that is raised again takes with it what it leads to.
                if isError and (unwrap .marks).places[source].kind == .Caught
                {
                    continue
                }

                .report(.messageOf(source, .SanityErrBorrowEscape), position, source, NoValue, what)
            }
        }
    }

    // Judges what an error takes with it.
    mtd judgeRaised(mark: LeaveMark)
    {
        // The largest error, as the library of the language holds it.
        const MaxError = 240
        const What     = "an error"
        let address = .factOf(mark.address)
        let place   = .table.moved(address, mark.offset)
        if mark.isBoxed
        {
            let shown = mark.size == 0 ? address : .read(place, false)
            .gather(shown, MaxError)
            for i in .pieces.count where not .pieces[i].isRange
            {
                // The texts beside the value are copied with it.
                .judgeLeaving(.table.without(.pieces[i].set, shown, Swag.U32.Max), mark.position, What, true)
            }

            return
        }

        if mark.size == 0
        {
            .judgeLeaving(address, mark.position, What, true)
            return
        }

        .gather(place, mark.size)
        for i in .pieces.count where not .pieces[i].isRange
        {
            .judgeLeaving(.pieces[i].set, mark.position, What, true)
        }
    }

    // Judges what the function wrote in the memory that it returns, and that a call created.
    mtd judgeFresh(set: PlaceSet, position: u32)
    {
        for i in .table.placesOf(set).count
        {
            let place = .table.placesOf(set)[i]
            if not .table.isCreated(place.region)
            {
                continue
            }

            for index in .now.find(place.region, 0) until .now.entries.count
            {
                let entry = .now.entries[index]
                if entry.region != place.region
                {
                    break
                }

                if not entry.isRange and not entry.isUnsure and not entry.isWeak
                {
                    .judgeLeaving(.kept(entry.set), position, "a return value")
                }
            }
        }
    }

    // Judges addresses written in a region.
    mtd judgeStored(region: u32, all: PlaceSet, position: u32, isCall: bool)
    {
        let set = isCall and .isUnsure ? NoPlace : .kept(all, true)
        if set <= NullPlace
        {
            return
        }

        if not .isOutside(region)
        {
            let holder = .holderOf(region)
            if holder != NoValue and (unwrap .marks).places[holder].kind == .Named
            {
                .judgeKept(set, holder, position, isCall)
            }

            return
        }

        // What ends with its statement is judged at once, and the rest at the end of the function.
        if .isResult(region) or .isError(region)
        {
            return
        }

        for place in .table.placesOf(set)
        {
            // What the call reached in a value without name can be what it runs, or a place to work.
            let isReached = isCall and .table.regions[place.region].kind == .Content
            let source    = isReached ? NoValue : .sourceOf(place.region)
            if source != NoValue and .isTemporary(source)
            {
                .report(.SanityErrBorrowTemporary, position, source, NoValue, isCall ? "a stored call argument" : "an assignment")
            }
        }
    }

    internal mtd const isResult(region: u32)->bool
    {
        return (unwrap .function).hasNewResult and .table.regions[region].root == .firstParam
    }

    // Returns whether a region is where the error of the function goes, which is judged where the error is raised.
    internal mtd const isError(region: u32)->bool
    {
        let value = (unwrap .marks).errorValue
        return value != NoValue and .table.regions[region].root == .firstParam + value
    }

    // Judges addresses that the variable of mark `holder` keeps.
    mtd judgeKept(set: PlaceSet, holder: u32, position: u32, isCall: bool)
    {
        for i in .table.placesOf(set).count
        {
            let place  = .table.placesOf(set)[i]
            let source = .sourceOf(place.region)
            if source == NoValue
            {
                continue
            }

            if not .outlives(holder, source)
            {
                // A box stays as long as the variable, and not always what it holds.
                if (unwrap .marks).places[source].kind == .Frame and holder != source
                {
                    .judgeHeld(place.region, holder, position, isCall)
                }

                continue
            }

            // What a variable owns ends with it, and only a later read of the address is wrong.
            if not .isTemporary(source) and
               (.table.regions[place.region].kind == .Content or
                isCall and
                .showsOwned(set, source) and
                (unwrap .marks).places[holder].extent == .marks.places[source].extent)
            {
                continue
            }

            let isStart = .at < (unwrap .marks).places[holder].at
            let other   = isCall ? DiagnosticId.SanityErrBorrowEscape : DiagnosticId.SanityErrBorrowScopeEscape
            let what    = isCall ? "a stored call argument" : isStart ? "an initializer" : "an assignment"
            .report(.messageOf(source, other), position, source, holder, what)
        }
    }

    // Returns whether a set also shows what the variable of mark `source` owns, as the text of a string that is in it
    // when it is short.
    mtd const showsOwned(set: PlaceSet, source: u32)->bool
    {
        for place in .table.placesOf(set)
        {
            if .table.regions[place.region].kind == .Content and .holderOf(place.region) == source
            {
                return true
            }
        }

        return false
    }

    // Judges what a place without name holds, once the variable of mark `holder` keeps its address.
    mtd judgeHeld(region: u32, holder: u32, position: u32, isCall: bool)
    {
        for index in .now.find(region, 0) until .now.entries.count
        {
            let entry = .now.entries[index]
            if entry.region != region
            {
                return
            }

            for i in entry.isRange ? 0_u64 : .table.placesOf(entry.set).count
            {
                let source = .sourceOf(.table.placesOf(entry.set)[i].region)
                if source != NoValue and .isTemporary(source) and .outlives(holder, source)
                {
                    .report(.SanityErrBorrowTemporary, position, source, holder, isCall ? "a stored call argument" : "an assignment")
                }
            }
        }
    }

    // Returns whether the variable of mark `holder` can still be read after the end of `source`.
    mtd const outlives(holder, source: u32)->bool
    {
        let marks = unwrap .marks
        let kept  = ref marks.places[holder]
        let ended = ref marks.places[source]
        if kept.extent == ended.extent
        {
            // The variables of a block end in the reverse order, and one of them can read another then.
            return holder < source and kept.isDropped and ended.isDropped and ended.kind == .Named
        }

        var extent = ended.extent
        while extent > kept.extent
        {
            extent = marks.scopes[extent]
        }

        return extent == kept.extent
    }

    // Judges what the function leaves in the place of its result.
    mtd judgeResult(position: u32)
    {
        if not (unwrap .function).hasNewResult
        {
            return
        }

        for i in .now.entries.count
        {
            let entry = .now.entries[i]
            if entry.isRange or
               entry.set <= NullPlace or
               entry.region == RegisterRegion or
               not .isResult(entry.region)
            {
                continue
            }

            let set = .kept(entry.set)
            .judgeLeaving(set, position, "a return value")
            .judgeBlocks(set, position)
        }
    }

    // Judges what calls wrote in the blocks that others made, and that the result leads to.
    mtd judgeBlocks(set: PlaceSet, position: u32)
    {
        for i in .table.placesOf(set).count
        {
            let region = .table.placesOf(set)[i].region
            if not .table.isCreated(region)
            {
                continue
            }

            for index in .now.find(region, 0) until .now.entries.count
            {
                let entry = .now.entries[index]
                if entry.region != region
                {
                    break
                }

                if entry.isCall and not entry.isRange and not entry.isUnsure
                {
                    .judgeLeaving(.kept(entry.set), position, "a return value")
                }
            }
        }
    }

    // Judges what calls wrote where the last one wrote again: each of them kept the view.
    mtd judgeFormers(first: u32)
    {
        var next = first
        while next != 0
        {
            let store = .formers[next - 1]
            next = store.former
            for i in .table.placesOf(store.set).count
            {
                let region = .table.placesOf(store.set)[i].region
                let source = .sourceOf(region)
                if source != NoValue and .table.regions[region].kind != .Content
                {
                    .report(.messageOf(source, .SanityErrBorrowEscape), store.position, source, NoValue, "a stored call argument")
                }
            }
        }
    }

    // Judges what the function leaves in memory that others read.
    mtd judgeEnd()
    {
        for i in .leaving.entries.count
        {
            let entry = .leaving.entries[i]
            if entry.isRange or
               entry.isCall and
               .table.isShared(entry.region, entry.stride) or
               entry.isUnsure or
               entry.set <= NullPlace or
               entry.region == RegisterRegion or
               not .isOutside(entry.region) and
               not .table.regions[entry.region].isForeign or
               .isResult(entry.region) or
               .isError(entry.region)
            {
                continue
            }

            .judgeFormers(entry.former)
            for place in .table.placesOf(entry.set)
            {
                let source = .sourceOf(place.region)
                if source != NoValue and not .isTemporary(source)
                {
                    // A value that something runs at the end of takes back the address that it gave.
                    //
                    // For what the variable owns, only a later read of the address is wrong.
                    let isOwned = .table.regions[place.region].kind == .Content
                    if entry.isCall and (isOwned or (unwrap .marks).places[source].isDropped)
                    {
                        continue
                    }

                    let what = entry.isCall ? "a stored call argument" : "an assignment"
                    let id   = entry.region == ContextRegion ? DiagnosticId.SanityErrContextEscape : DiagnosticId.SanityErrBorrowEscape
                    .report(.messageOf(source, id), entry.position, source, NoValue, what)
                }
            }
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Instructions

private impl BorrowAnalyzer
{
    mtd follow(inst: *const IrInst)
    {
        switch inst.op
        {
        case .Nop, .Breakpoint, .Jump, .Branch, .Return, .Trap, .Prefetch:
            break

        case .Const:
            .setNumber(inst.dst, {inst.imm, 0})
            .setFact(inst.dst, inst.imm == 0 ? NullPlace : NoPlace)

        case .Copy:
            .setNumber(inst.dst, .numberOf(inst.a))
            .setFact(inst.dst, .factOf(inst.a))

        case .SlotAddress:
            .setFact(inst.dst, .table.only({FirstRoot + inst.a, 0, inst.imm}))

        case .GlobalAddress:
            .setFact(inst.dst, .table.only({GlobalRegion, 0, inst.imm}))

        case .FuncAddress:
            .setFact(inst.dst, .table.only({.table.codeOf(inst.a), 0, 0}))

        case .HostAddress:
            .setFact(inst.dst, NullPlace)

        case .Add, .Sub:
            .add(inst)

        case .And, .Or:

            // An address is rounded to a multiple of its alignment.
            .setNumber(inst.dst, {0, 1})
            let either = .table.join(.factOf(inst.a), .factOf(inst.b))
            let mask   = .numberOf(inst.b)
            let step   = inst.op == .And and mask.scale == 0 and mask.bits & 7 == 0 ? AnyWord : 1_u32
            .setFact(inst.dst, inst.type == .I64 ? .table.moved(either, 0, step) : NoPlace)

        case .Mul, .Shl:
            .scale(inst)

        case .Load:
            .setNumber(inst.dst, {0, 1})
            if inst.type != .I64
            {
                .setFact(inst.dst, NoPlace)
                break
            }

            let isOwned = .isOwnedField(inst.a, inst.imm)
            let address = .table.moved(.factOf(inst.a), inst.imm)
            let result  = .read(address, isOwned)
            if isOwned
            {
                .takeBack(address)
            }

            .setFact(inst.dst, result)

        case .Store, .AtomicStore:
            let offset = inst.op == .Store ? inst.imm : 0_u64
            let set    = isMarked((unwrap .marks).numbers, .at) ? NoPlace : .factOf(inst.b)
            .store(.table.moved(.factOf(inst.a), offset), sizeOf(inst.type), set, inst.position)
            .noteWritten(.factOf(inst.a))

        case .MemZero:
            .pieces.clear()
            .put(.factOf(inst.a), inst.imm, inst.position)
            .noteWritten(.factOf(inst.a))

        case .MemCopy:
            let target = .factOf(inst.a)
            let source = .factOf(inst.b)
            .noteWritten(target)
            if target != source or target <= NullPlace
            {
                .gather(source, inst.imm)
                if .isTaken(source, inst.imm)
                {
                    for ref piece in .pieces where not piece.isRange
                    {
                        piece.set = .afterTake(piece.set, source, inst.imm)
                    }
                }

                .put(target, inst.imm, inst.position)
            }

        case .Select:
            .setNumber(inst.dst, {0, 1})
            .setFact(inst.dst, .table.join(.factOf(inst.a), .factOf(inst.b)))

        case .AtomicLoad, .AtomicExchange, .AtomicCompare:
            .setNumber(inst.dst, {0, 1})
            let result  = inst.type == .I64 ? .read(.factOf(inst.a), false) : NoPlace
            let written = inst.op == .AtomicLoad or isMarked((unwrap .marks).numbers, .at) ? NoPlace : .factOf(inst.b)
            if inst.type == .I64 and written != NoPlace
            {
                .pieces.clear()
                .pieces.add(BorrowPiece{0, 8, written, false, false})
                .put(.factOf(inst.a), 8, inst.position, isWeak: inst.op == .AtomicCompare)
            }

            .setFact(inst.dst, result)

        case .Call, .CallHost, .CallIndirect:
            .call(inst)

        default:
            if writesValue(inst)
            {
                .setNumber(inst.dst, {0, 1})
                .setFact(inst.dst, NoPlace)
            }
        }
    }

    // Remembers the parameters that some bytes just written belong to.
    mtd noteWritten(set: PlaceSet)
    {
        for place in .table.placesOf(set)
        {
            let region = ref .table.regions[place.region]
            if region.kind == .Parameter
            {
                .writes |= 1_u64 << Math.min(cast(u64, region.index), 63)
            }
        }
    }

    mtd setNumber(value: IrValue, number: NumberFact)
    {
        if not .isMany[value]
        {
            .numbers[value] = number
        }
    }

    mtd add(inst: *const IrInst)
    {
        if inst.type != .I64
        {
            .setNumber(inst.dst, {0, 1})
            .setFact(inst.dst, NoPlace)
            return
        }

        let first    = .factOf(inst.a)
        let second   = .factOf(inst.b)
        let left     = .numberOf(inst.a)
        let right    = .numberOf(inst.b)
        let isLess   = inst.op == .Sub
        let distance = isLess ? 0 - #wrap right.bits : right.bits
        .setNumber(inst.dst, {left.bits + #wrap distance, commonStride(left.scale, right.scale)})
        var result = NoPlace
        if first > NullPlace and second > NullPlace
        {
            // The distance between two places is a number.
            result = isLess ? NoPlace : .table.moved(.table.join(first, second), 0, 1)
        }
        else if first > NullPlace
        {
            result = .stepped(first, distance, right.scale, inst.dst)
        }
        else if second > NullPlace and not isLess
        {
            result = .stepped(second, left.bits, left.scale, inst.dst)
        }

        .setFact(inst.dst, result)
    }

    // Returns the addresses `offset` bytes after others, plus any number of times `stride`, for the value that a sum is.
    mtd stepped(set: PlaceSet, offset: u64, stride: u32, value: IrValue)->PlaceSet
    {
        // The offset is part of the index, so it does not move the bounds of the array.
        let room = stride != 0 ? (unwrap .marks).roomOf(value) : 0
        return .table.movedBy(set, {0, stride, offset, 0, room})
    }

    mtd scale(inst: *const IrInst)
    {
        const Limit = 0x1_0000
        var number = NumberFact{0, 1}
        let a      = .numberOf(inst.a)
        let b      = .numberOf(inst.b)
        if inst.type == .I64 and b.scale == 0 and a.scale < Limit and (inst.op == .Mul or b.bits < 16)
        {
            let by = inst.op == .Mul ? b.bits : 1_u64 << b.bits
            if by < Limit
            {
                number = {a.bits * #wrap by, a.scale * cast(u32, by)}
            }
        }
        else if inst.type == .I64 and
                inst.op == .Mul and
                a.scale == 0 and
                a.bits < Limit and
                b.scale < Limit
        {
            number = {b.bits * #wrap a.bits, b.scale * cast(u32, a.bits)}
        }

        .setNumber(inst.dst, number)
        .setFact(inst.dst, NoPlace)
    }

    mtd store(address: PlaceSet, size: u64, set: PlaceSet, position: u32)
    {
        .pieces.clear()
        if size == 8 and set != NoPlace
        {
            .pieces.add(BorrowPiece{0, 8, set, false, false})
            .put(address, 8, position)
            return
        }

        // A number only matters where an address was.
        for i in .table.placesOf(address).count
        {
            let place = .table.placesOf(address)[i]
            if place.stride == 0 and .hasEntry(place, size)
            {
                .put(address, size, position)
                return
            }
        }
    }

    mtd const hasEntry(place: BorrowPlace, size: u64)->bool
    {
        for index in .now.find(place.region, 0) until .now.entries.count
        {
            let entry = ref .now.entries[index]
            if entry.region != place.region or entry.offset >= place.offset + #wrap size
            {
                return false
            }

            if entry.stride == 0 and entry.offset + entry.size > place.offset
            {
                return true
            }
        }

        return false
    }

    // Forgets that a field was emptied, once it is read again.
    mtd takeBack(address: PlaceSet)
    {
        for i in .table.placesOf(address).count
        {
            let place = .table.placesOf(address)[i]
            if place.stride != 0 or .table.regions[place.region].kind != .Slot
            {
                continue
            }

            let index = .now.find(place.region, place.offset)
            if index < .now.entries.count and
               .now.entries[index].region == place.region and
               .now.entries[index].offset == place.offset and
               .now.entries[index].set <= NullPlace
            {
                .now.entries.removeAtOrdered(index)
            }
        }
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Calls

private impl BorrowAnalyzer
{
    mtd call(inst: *const IrInst)
    {
        // The checks of the program are not in the source: they change nothing that it sees.
        if inst.op == .Call and (unwrap .summaries).watchers.contains(inst.a)
        {
            return
        }

        let function = unwrap .function
        let contexts = (unwrap .marks).contexts
        if .context < contexts.count and contexts[.context].at == .at
        {
            .pieces.clear()
            .pieces.add(BorrowPiece{0, 8, Math.max(.factOf(contexts[.context].value), NullPlace), false, false})
            .put(.table.only({ContextRegion, 0, 0}), 8, inst.position)
            .context += 1
            return
        }

        .given.clear()
        for i in inst.imm
        {
            .given.add(.factOf(function.arguments[inst.b + i]))
            for place in .table.placesOf(.given.back())
            {
                // The call can release it.
                .table.regions[.table.regions[place.region].root].isForeign = false
            }
        }

        let request = .marks.requestAt(.at)
        if request != null and not .given.isEmpty()
        {
            // An allocator can move or release the block that it receives.
            .changes.end(me, .read(.table.moved(.given.back(), request.offset), false), NoPlace)
        }

        if not .given.isEmpty() and .hasMoved(.given[0]) and isMarked(.marks.ends, .at)
        {
            // Nothing is left to end.
            return
        }

        var result  = NoPlace
        var isKnown = false
        if inst.op == .Call
        {
            isKnown = .knows(inst.a)
            result  = isKnown ? .apply(inst, inst.a, false) : NoPlace
            if not isKnown and (unwrap .summaries).viewers[inst.a]
            {
                result  = .viewedBy(inst.a)
                isKnown = result != NoPlace
            }
        }
        else if inst.op == .CallHost
        {
            let target = cast(u32, (unwrap .module).functions.count) + inst.a
            isKnown = (unwrap .summaries).isKnown(target)
            result  = isKnown ? .apply(inst, target, false) : NoPlace
        }
        else if inst.op == .CallIndirect
        {
            let target = .factOf(inst.a)
            let count  = .table.placesOf(target).count
            isKnown = count != 0
            for i in count
            {
                isKnown = isKnown and .targetAt(.table.placesOf(target)[i]) != NoValue
            }

            if isKnown
            {
                for i in count
                {
                    result = .table.join(result, .apply(inst, .targetAt(.table.placesOf(target)[i]), count > 1))
                }
            }
        }

        if not isKnown
        {
            // What a variable of others holds can read this variable while it runs.
            if inst.op == .CallIndirect and .factOf(inst.a) > NullPlace
            {
                .leak(.factOf(inst.a))
            }

            .openLoss()
            for i in .given.count
            {
                .noteWritten(.given[i])
                .loseMore(.given[i])
            }

            .lose()
        }

        .changes.endSet(me, inst)
        if inst.dst != NoValue
        {
            .setNumber(inst.dst, {0, 1})
            if inst.type == .I64 and result <= NullPlace
            {
                let count  = .table.regions.count
                let region = .resultRegion()
                if not isKnown and inst.op == .CallIndirect and .table.regions.count != count
                {
                    .table.regions[region].isForeign = true
                }

                result = .table.only({region, 0, 0})
            }

            .setFact(inst.dst, inst.type == .I64 ? result : NoPlace)
        }
    }

    // Returns whether the value at an address was moved, and nothing was written there since.
    mtd hasMoved(address: PlaceSet)->bool
    {
        let places = .table.placesOf(address)
        return places.count == 1 and
               places[0].stride == 0 and
               .now.goalAt(ref .table, places[0]) != NoPlace
    }

    // Returns the function whose code is at an address, when its summary is known, or `NoValue`.
    mtd targetAt(place: BorrowPlace)->u32
    {
        let summaries = unwrap .summaries
        let region    = ref .table.regions[place.region]
        var result    = NoValue
        if region.kind == .Code
        {
            result = region.index
        }
        else if region.kind == .Content and region.parent == GlobalRegion and region.stride == 0
        {
            // The methods of an interface are in a constant table.
            .table.noteRead(region.offset)
            result = summaries.functionAt(region.offset)
        }

        if .table.keepsRead and result != NoValue
        {
            .table.found.add(result)
        }

        return result != NoValue and .knows(result) ? result : NoValue
    }

    // Returns whether the summary of a function is known, and remembers the one that is still to come.
    mtd knows(function: u32)->bool
    {
        switch (unwrap .summaries).stateFor(function, .reader)
        {
        case .Known:
            return true

        case .Unknown:
            return false

        case .ToCome:
            .missed = function
            return false
        }
    }

    // Does what function `target` does to the memory, and returns what it returns.
    mtd apply(inst: *const IrInst, target: u32, isWeak: bool)->PlaceSet
    {
        let all     = unwrap .summaries
        let summary = ref all.records[target]
        .mapped.clear()
        for ref region in summary.regions
        {
            if region.parent == NoValue
            {
                .mapped.add(region.index == FreshEntry
                            ? .table.only({.resultRegion(), 0, 0})
                            : region.index < .given.count ? .given[region.index] : NullPlace)
                continue
            }

            let address = .table.movedBy(.mapped[region.parent], region.place())
            let found   = .read(address, region.isOwned)
            .mapped.add(found)
        }

        // What the language ends by itself, such as the value that an assignment replaces, is not a change. A foreign
        // function ends nothing here.
        let marks = unwrap .marks
        if summary.ended.count != 0 and marks.isEnd(.at)
        {
            for region in summary.ended
            {
                .addDropped(.mapped[region])
            }
        }

        if summary.ended.count != 0 and (not marks.isEnd(.at) or marks.changes.isDrop(.at) or marks.changes.isBlockEnd(.at))
        {
            let place    = (unwrap .module).functions[target].hasNewResult ? 1_u32 : 0
            let receiver = all.changers[target] and place < .given.count ? .given[place] : NoPlace
            let drop     = receiver != NoPlace ? all.droppers[target] : NoValue
            let isEnding = drop != NoValue and .knows(drop)
            for region in summary.ended
            {
                let isHeld = receiver != NoPlace and (all.isOwnedBy(target, region, place) or isEnding and all.isHeld(target, region, place))
                .changes.end(me, .mapped[region], receiver, isHeld, summary.regions[region].parent == NoValue)
            }
        }

        for i in .given.count where summary.writes >> Math.min(i, 63_u64) & 1 != 0
        {
            .noteWritten(.given[i])
        }

        if summary.isLeaky
        {
            .isLeaky = true
            .leak(NoPlace)
        }

        let renewals = marks.renewals
        while .renewal < renewals.count and renewals[.renewal] < .at
        {
            .renewal += 1
        }

        let isRenewal = .renewal < renewals.count and renewals[.renewal] == .at

        let isEnd = isMarked(.marks.ends, .at)

        // Everything is read before anything is written.
        let result = .mappedSet(summary, 0, summary.resultCount)
        var copies: Array!{BorrowPiece}
        var starts: Array!{u64}
        for ref entry in summary.entries
        {
            starts.add(copies.count)
            let set = .mappedSet(summary, entry.firstPlace, entry.placeCount)
            if entry.isRange
            {
                .gather(set, entry.size)
                for ref piece in .pieces where isRenewal and not piece.isRange
                {
                    piece.set = .withoutOwned(piece.set, .given[0])
                }

                for ref piece in .pieces where isEnd and not piece.isRange
                {
                    piece.set = .afterTake(piece.set, .given[0], EndedSize)
                }

                let isAlone = .table.placesOf(set).count == 1
                for ref piece in .pieces where entry.fix != NotFixed
                {
                    piece.fix = Math.max(piece.fix, entry.fix)
                    piece.set = piece.isRange or not isAlone ? piece.set : .table.without(piece.set, set, entry.size)
                }

                copies.add(.pieces.toSlice())
            }
            else
            {
                // What a value keeps of itself at its end is an address that nobody has to read.
                let kept = isRenewal ? .withoutOwned(set, .given[0]) : isEnd ? .afterTake(set, .given[0], EndedSize) : set
                copies.add(BorrowPiece{0, entry.size, Math.max(kept, NullPlace), false, false})
            }
        }

        starts.add(copies.count)
        .cede(summary)
        .openResult(target)
        .openBlocks(summary)
        for ref entry, i in summary.entries
        {
            var address = entry.region == NoValue
                          ? NullPlace
                          : entry.region == ContextEntry
                          ? .table.only({ContextRegion, 0, 0})
                          : .table.movedBy(.mapped[entry.region], entry.place())
            if entry.region != NoValue and (address <= NullPlace or entry.isWeak and all.isDoubtful(summary, entry))
            {
                continue
            }

            // What a copy came from does not change.
            if isRenewal and entry.region != NoValue
            {
                address = .reachedFrom(address, .given[0])
            }

            if entry.isOther
            {
                .open(address, entry.size)
                continue
            }

            .pieces.clear()
            .pieces.add(copies.toSlice()[starts[i] until starts[i + 1]])
            .isUnsure = isWeak or
                        not .isGiven(summary, entry) or
                        entry.isWeak and
                        entry.region != NoValue and
                        not all.isArgument(summary, entry) and
                        not all.isMade(summary, entry)

            // One of several places is only a guess.
            .isUnsure = .isUnsure or .table.placesOf(address).count > 1

            // The hook of a copy can note its address, for as long as the copy lives.
            .isUnsure = .isUnsure or isRenewal
            .put(address, entry.size, inst.position, true, isWeak or entry.isWeak, entry.region == NoValue)
        }

        if not isWeak
        {
            .judgeBlockStores(summary, inst.position)
        }

        if not all.watchers.contains(target)
        {
            // The checks that only a build adds are not in the source.
            .callTrap(summary)
        }

        .openLoss()
        for region in summary.lost
        {
            .loseMore(.mapped[region])
        }

        .lose()

        return result
    }

    // Writes an address that nothing tells about where a call can put one. Only what was null has to say it.
    mtd open(address: PlaceSet, size: u64)
    {
        if .table.placesOf(address).count != 1
        {
            return
        }

        let place = .table.placesOf(address)[0]
        for i in reversed(.now.entries.count)
        {
            let entry = .now.entries[i]
            if entry.region != place.region or entry.set > NullPlace or not entry.touches(place, size)
            {
                continue
            }

            .now.cut(ref .table, {place.region, 0, entry.offset}, entry.size)
            if place.stride == 0 and entry.stride == 0
            {
                // The field no longer leads to what it did before it was null.
                let given = .table.join(NullPlace, .table.only({.resultRegion(), 0, 0}))
                discard .now.insert(ref .table, BorrowEntry{region: place.region, offset: place.offset, size: size, set: given, isCall: true, isUnsure: true})
            }
        }
    }

    // Keeps the blocks that a variable releases when it ends, and that no field owns for the language.
    mtd addDropped(set: PlaceSet)
    {
        for place in .table.placesOf(set)
        {
            let region = ref .table.regions[place.region]
            if region.kind == .Content and
               .table.regions[region.root].kind == .Slot and
               .table.isOne(place.region) and
               not .table.isOwnedByRoot(place.region) and
               not .dropped.contains(place.region)
            {
                .dropped.add(place.region)
            }
        }
    }

    // Judges the values without name that a call stores in a block of a variable, as an element of an array.
    mtd judgeBlockStores(summary: *const CallSummary, position: u32)
    {
        let all = unwrap .summaries
        for ref entry in summary.entries
        {
            if entry.isRange or
               entry.placeCount == 0 or
               entry.region == NoValue or
               entry.region == ContextEntry or
               not .isGiven(summary, entry) or
               not all.isArgument(summary, entry) and
               not all.isMade(summary, entry)
            {
                continue
            }

            let holder = .holderOfBlock(summary, entry.region)
            if holder == NoValue
            {
                continue
            }

            let set = .mappedSet(summary, entry.firstPlace, entry.placeCount)
            for place in .table.placesOf(set)
            {
                let source = .sourceOf(place.region)
                if source != NoValue and .isTemporary(source) and .outlives(holder, source)
                {
                    .report(.SanityErrBorrowTemporary, position, source, holder, "a stored call argument")
                }
            }
        }
    }

    // Returns the mark of the named variable that leads to a block of a summary, or `NoValue`.
    mtd const holderOfBlock(summary: *const CallSummary, block: u32)->u32
    {
        var root = block
        while summary.regions[root].parent != NoValue
        {
            root = summary.regions[root].parent
        }

        if summary.regions[root].index == FreshEntry
        {
            let made = root
            for ref entry in summary.entries
            {
                for j in entry.placeCount where entry.region < NoValue and summary.places[entry.firstPlace + j].region == made
                {
                    if entry.region != ContextEntry and summary.regions[entry.region].parent == NoValue
                    {
                        root = entry.region
                    }
                }
            }
        }

        let places = .table.placesOf(.mapped[root])
        if places.count != 1 or .table.regions[places[0].region].kind != .Slot
        {
            return NoValue
        }

        let holder = .slotMark[.table.regions[places[0].region].index]
        return holder != NoValue and (unwrap .marks).places[holder].kind == .Named ? holder : NoValue
    }

    // Keeps the blocks that a call gives out of a value that it writes: it can have taken them from this value.
    mtd cede(summary: *const CallSummary)
    {
        for ref place in summary.places
        {
            .cedeFrom(summary, place.region)
        }
    }

    mtd cedeFrom(summary: *const CallSummary, given: u32)
    {
        var root = summary.regions[given]
        if root.parent == NoValue
        {
            return
        }

        while root.parent != NoValue
        {
            root = summary.regions[root.parent]
        }

        if root.index == FreshEntry or summary.writes >> Math.min(root.index, 63_u32) & 1 == 0
        {
            return
        }

        for place in .table.placesOf(.mapped[given])
        {
            if .table.regions[place.region].kind == .Content and not .ceded.contains(place.region)
            {
                .ceded.add(place.region)
            }
        }
    }

    // Gives a block to each field that was null before a call that writes an address through it: the call made one.
    mtd openBlocks(summary: *const CallSummary)
    {
        let all = unwrap .summaries
        for ref entry in summary.entries
        {
            if entry.region == NoValue or
               entry.region == ContextEntry or
               entry.placeCount == 0 or
               .mapped[entry.region] != NullPlace or
               all.isDoubtful(summary, entry)
            {
                continue
            }

            let region = ref summary.regions[entry.region]
            if region.parent == NoValue or region.stride != 0
            {
                continue
            }

            let address = .table.moved(.mapped[region.parent], region.offset)
            let places  = .table.placesOf(address)
            if places.count != 1 or places[0].stride != 0
            {
                continue
            }

            let place = places[0]
            let block = .table.only({.resultRegion(), 0, 0})
            .now.cut(ref .table, place, 8)
            discard .now.insert(ref .table, BorrowEntry{region: place.region, offset: place.offset, size: 8, set: block, isCall: true})
            .mapped[entry.region] = block
        }
    }

    // Returns whether what a call writes is a value that it was given, or that it found in a variable of the function.
    //
    // What it found elsewhere was there before the call, and the function only knows what can be there.
    mtd const isGiven(summary: *const CallSummary, entry: SummaryEntry)->bool
    {
        for i in entry.placeCount
        {
            let index  = summary.places[entry.firstPlace + i].region
            let parent = entry.isRange ? index : summary.regions[index].parent
            if parent == NoValue
            {
                continue
            }

            let places = .table.placesOf(.mapped[parent])
            if places.count != 1 or .table.regions[places[0].region].kind != .Slot
            {
                return false
            }
        }

        return true
    }

    // Returns the addresses of a set that are in the variables of another one, or in what these own.
    mtd reachedFrom(set, roots: PlaceSet)->PlaceSet
    {
        var result = NullPlace
        for i in .table.placesOf(set).count
        {
            let place = .table.placesOf(set)[i]
            for root in .table.placesOf(roots) where .table.regions[root.region].root == .table.regions[place.region].root
            {
                result = .table.join(result, .table.only(place))
                break
            }
        }

        return result
    }

    // Returns a set without what the variables other than those of `roots` own: a value that was put right has its own.
    //
    // The place it came from is not one it shows either.
    mtd withoutOwned(all, roots: PlaceSet)->PlaceSet
    {
        var result = NullPlace
        var set    = all
        let takes  = (unwrap .marks).takes
        if .nextTake < takes.count and takes[.nextTake].at == .at + 1
        {
            let mark = ref takes[.nextTake]
            set = .table.without(set, .table.moved(.factOf(mark.source), mark.sourceOffset), mark.size)
        }

        for i in .table.placesOf(set).count
        {
            let place = .table.placesOf(set)[i]
            let only  = .table.only(place)
            if not .table.isOwnedByRoot(place.region) or
               .table.regions[place.region].kind != .Content or
               .reachedFrom(only, roots) != NullPlace
            {
                result = .table.join(result, only)
            }
        }

        return result
    }

    // Forgets what a place without name held before a call writes its result there.
    mtd openResult(target: u32)
    {
        if target >= (unwrap .module).functions.count or
           not .module.functions[target].hasNewResult or
           .given.isEmpty() or
           .table.placesOf(.given[0]).count != 1
        {
            return
        }

        let place = .table.placesOf(.given[0])[0]
        let slot  = ref .table.regions[place.region]
        if slot.kind == .Slot and place.offset == 0
        {
            let mark = .slotMark[slot.index]
            if mark == NoValue or (unwrap .marks).places[mark].kind != .Named
            {
                .now.forget(place.region)
            }
        }
    }

    mtd mappedSet(summary: *const CallSummary, first, count: u32)->PlaceSet
    {
        var result = NoPlace
        for i in count
        {
            let place = summary.places[first + i]
            result = .table.join(result, .table.movedBy(.mapped[place.region], place))
        }

        return result
    }
}
