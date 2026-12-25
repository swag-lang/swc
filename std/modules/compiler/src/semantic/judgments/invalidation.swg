#global internal
#global namespace Semantic

using Core, Swag

// Holds the storage that an instruction ends or replaces, on one path at least.
private struct ChangedPlace
{
    at:     u32     // Index of the instruction
    region: u32     // In the table of the function
    first:  u64     // Bytes of the region that change, up to `last`
    last:   u64
    whole:  PlaceSet          // All that the block that ends can be, or `NoPlace` when each place ends
    owner:  u32 = NoValue     // Region that leads to a block that a call made, or `NoValue`
    isEnd:  bool              // A variable that owns it ends with its block
}

// Holds a variable that can show some of this storage when the instruction runs.
private struct KeptView
{
    change: u32             // In the changes of the function
    mark:   u32             // Place of the variable in the marks of the function
    slot:   u32             // Region of the variable when it is in memory, or `NoValue`
    place:  BorrowPlace     // Where the address is, in this region or in one that it leads to
    isAny:  bool            // An element at an index that is not known counts as the one that holds the address
}

// Holds a view that is read after the storage it shows was changed.
struct ChangedView
{
    at:      u32      // Index of the instruction that changed it
    region:  u32      // Region of this storage
    mark:    u32      // Place of the variable in the marks of the function
    readAt:  u32      // Index of an instruction that reads the variable
    isNamed: bool     // The call that changed it received the address of this storage
    isEnd:   bool     // The storage ended with the block of its variable
}

// Holds a change of a value that a loop visits, after which the loop goes on.
struct ChangedVisit
{
    change: u32     // In the marks of the function
    visit:  u32
}

// Holds a value of a type with a lifetime that keeps a view given to its `opSet`.
struct KeptSource
{
    at:   u32     // Index of the call
    type: TypeId
}

// Finds the views that are read after the storage they show was released, moved, or given to something else.
//
// The analysis of the views tells what each variable can show, and gives each change as it meets it. Only a variable
// that the source names is followed. The paths are walked at the end, for the few variables that show what changes.
struct ViewChanges
{
    views:  Array!{ChangedView}     // Mistakes of the last function
    visits: Array!{ChangedVisit}
    sets:   Array!{KeptSource}
    ended:  Array!{u32}     // Regions, among those that the caller gave, that the function can end

    private
    {
        changes: Array!{ChangedPlace}
        kept:    Array!{KeptView}
        setting: maybe *const ChangeMark     // The mark of the current call, when it makes a value
        visited: Array!{bool}
        pending: Array!{u32}
    }
}

impl ViewChanges
{
    mtd clear()
    {
        .views.clear()
        .visits.clear()
        .sets.clear()
        .setting = null
        .ended.clear()
        .changes.clear()
        .kept.clear()
    }

    mtd const hasMistakes()->bool => not .views.isEmpty() or not .visits.isEmpty() or not .sets.isEmpty()

    // Tells that the current instruction of `analyzer` ends the blocks that a set of addresses shows.
    //
    // Only a method that changes its receiver is a mistake here, for the views of what this one owns. The rest matters
    // to the callers of the function. `isHeld` tells that the receiver owns these blocks, or that its end would end them,
    // and `isNamed` that the caller gave the address of the one that ends.
    mtd end(analyzer: *BorrowAnalyzer, set, receiver: PlaceSet, isHeld = false, isNamed = false)
        where ends .changes
        where ends .kept
        where ends .pending
        where ends .visited
    {
        let table = ref analyzer.table
        let isEnd = (unwrap analyzer.marks).changes.isBlockEnd(analyzer.at)
        for i in table.placesOf(set).count
        {
            let place = table.placesOf(set)[i]
            if isHeld and
               place.stride == 0 and
               place.offset == 0 and
               leadsElsewhere(table, receiver, place.region) and
               .isMadeOnce(analyzer, place.region) and
               isOnlyIn(analyzer, set, place.region)
            {
                // A call gave the receiver this block, and returned its address.
                let owner = table.placesOf(receiver)[0].region
                .add(analyzer, {analyzer.at, place.region, 0, Swag.U64.Max, isNamed ? set : NoPlace, owner, isEnd}, true)
            }
            else if table.isOne(place.region)
            {
                .add(analyzer, {analyzer.at, place.region, 0, Swag.U64.Max, isNamed ? set : NoPlace, NoValue, isEnd}, leadsTo(table, receiver, place.region, isHeld))
            }
        }
    }

    // Returns whether a region is what a call returned that runs once at most, and so is one block.
    private mtd isMadeOnce(analyzer: *BorrowAnalyzer, region: u32)->bool
    {
        let item = ref analyzer.table.regions[region]
        if item.kind != .Result
        {
            return false
        }

        let function = unwrap analyzer.function
        let first    = .blockOf(function, item.index)
        .start(function, first)
        while not .pending.isEmpty() and not .visited[first]
        {
            .addNext(function, .pending.popBack())
        }

        return not .visited[first]
    }

    // Tells what a mark of the source says about the current instruction.
    mtd apply(analyzer: *BorrowAnalyzer, mark: *const ChangeMark)
    {
        let table   = ref analyzer.table
        let address = table.moved(analyzer.factOf(mark.address), mark.offset)
        if mark.kind == .Set
        {
            .setting = mark
            return
        }

        if mark.kind == .End
        {
            // What the variable owns is told by the call itself.
            return
        }

        if mark.kind == .Drop
        {
            // The storage of the elements stays, and what they were ends.
            for i in table.placesOf(address).count
            {
                let place = table.placesOf(address)[i]
                if table.regions[place.region].kind == .Content and table.isAlone(place.region)
                {
                    .add(analyzer, {analyzer.at, place.region, 0, Swag.U64.Max}, false)
                }
            }

            return
        }

        if table.placesOf(address).count != 1 or table.placesOf(address)[0].stride != 0
        {
            return
        }

        let place = table.placesOf(address)[0]
        if mark.kind == .Structure
        {
            // One that only reads its receiver, to give a view of it, keeps the structure.
            let inst    = ref (unwrap analyzer.function).code[analyzer.at]
            let summary = ref (unwrap analyzer.summaries).records[inst.a]
            let index   = (unwrap analyzer.module).functions[inst.a].hasNewResult ? 1_u64 : 0
            if summary.isKnown and summary.writes >> index & 1 == 0
            {
                return
            }

            .checkVisits(analyzer, mark, place)
            return
        }

        // The start is what the value itself is seen through.
        .add(analyzer, {analyzer.at, place.region, place.offset + 1, place.offset + mark.size})
        var child = mark.kind == .Error ? table.regions[place.region].firstChild : NoValue
        while child != NoValue
        {
            let region = ref table.regions[child]
            let next   = region.next
            if region.stride == 0 and region.offset - #wrap place.offset < mark.size
            {
                .add(analyzer, {analyzer.at, child, 0, Swag.U64.Max})
            }

            child = next
        }
    }

    // Judges the call that has just made a value, when a mark tells that it does. The value then keeps nothing of what
    // it was given: the views of a value with a lifetime are its own, and one mistake is enough.
    #[Swag.Inline]
    mtd endSet(analyzer: *BorrowAnalyzer, inst: *const IrInst)
    {
        if .setting
        {
            .judgeSet(analyzer, inst, .setting)
        }
    }

    private mtd judgeSet(analyzer: *BorrowAnalyzer, inst: *const IrInst, mark: *const ChangeMark)
    {
        .setting = null
        let table   = ref analyzer.table
        let targets = table.placesOf(table.moved(analyzer.factOf(mark.address), mark.offset))
        if analyzer.at != mark.at or targets.count != 1 or targets[0].stride != 0
        {
            return
        }

        let target = targets[0]
        var isKept = false
        for i in analyzer.now.find(target.region, 0) until analyzer.now.entries.count
        {
            let entry = ref analyzer.now.entries[i]
            if entry.region != target.region
            {
                break
            }

            if entry.isCall and
               not entry.isRange and
               entry.touches(target, mark.size) and
               .isGiven(analyzer, inst, entry.set)
            {
                isKept    = true
                entry.set = NullPlace
            }
        }

        if not isKept
        {
            return
        }

        for ref known in .sets where known.at == mark.at
        {
            return
        }

        .sets.add({mark.at, mark.type})
    }

    // Returns whether some of the addresses are among those that a call receives after its receiver, or in a value that
    // it receives. What a variable of the module shows lasts.
    private mtd const isGiven(analyzer: *BorrowAnalyzer, inst: *const IrInst, set: PlaceSet)->bool
    {
        let table    = ref analyzer.table
        let function = unwrap analyzer.function
        for i in 1_u64 until inst.imm
        {
            let given = analyzer.factOf(function.arguments[inst.b + i])
            if sharesRegion(table, set, given)
            {
                return true
            }

            for place in table.placesOf(given) where table.regions[place.region].kind == .Slot
            {
                for at in analyzer.now.find(place.region, 0) until analyzer.now.entries.count
                {
                    let entry = ref analyzer.now.entries[at]
                    if entry.region != place.region
                    {
                        break
                    }

                    if not entry.isRange and sharesRegion(table, set, entry.set)
                    {
                        return true
                    }
                }
            }
        }

        return false
    }

    private mtd checkVisits(analyzer: *BorrowAnalyzer, mark: *const ChangeMark, place: BorrowPlace)
    {
        let marks = (unwrap analyzer.marks).changes
        let table = ref analyzer.table
        for ref visit, i in marks.visits where visit.first <= mark.at and mark.at < visit.last
        {
            let source = table.moved(analyzer.factOf(visit.address), visit.offset)
            if visit.type != mark.type or
               table.placesOf(source).count != 1 or
               table.placesOf(source)[0] != place
            {
                continue
            }

            var isKnown = false
            for ref known in .visits
            {
                isKnown = isKnown or marks.changes[known.change].at == mark.at
            }

            if not isKnown and .goesOn(analyzer, mark.at, visit)
            {
                .visits.add({cast(u32, marks.find(mark.at)), cast(u32, i)})
            }
        }
    }

    // Adds a change, with the variables that can show what changes.
    private mtd add(analyzer: *BorrowAnalyzer, change: ChangedPlace, isShown = true)
    {
        if change.last == Swag.U64.Max and isDetached(analyzer, change.region)
        {
            return
        }

        var index = .changes.count
        for i in reversed(.changes.count)
        {
            let known = ref .changes[i]
            if known.at == change.at and
               known.region == change.region and
               known.first == change.first
            {
                index = i
                break
            }
        }

        if index == .changes.count
        {
            .changes.add(change)
        }

        let marks = unwrap analyzer.marks
        for ref mark, i in marks.places where isShown and mark.kind == .Named and not marks.changes.isBetween(mark.at)
        {
            let slot = analyzer.slotOf(mark.value)
            if slot == NoValue
            {
                if .shows(analyzer, analyzer.factOf(mark.value), ref change)
                {
                    .keep({cast(u32, index), cast(u32, i), NoValue})
                }

                continue
            }

            // A variable that shows itself is no view of another one.
            let leading = change.owner != NoValue ? change.owner : change.region
            if analyzer.table.regions[leading].root == slot
            {
                continue
            }

            for at in analyzer.now.find(slot, 0) until analyzer.now.entries.count
            {
                let entry = ref analyzer.now.entries[at]
                if entry.region != slot
                {
                    break
                }

                if not entry.isRange and
                   (entry.stride == 0 or change.isEnd) and
                   .shows(analyzer, entry.set, ref change)
                {
                    .keep({cast(u32, index), cast(u32, i), slot, entry.place(), change.isEnd})
                }
            }
        }

        if isShown and change.isEnd
        {
            .addHeld(analyzer, ref change, cast(u32, index))
        }
    }

    // Adds the variables that lead to an address of the storage that changes, such as a list that holds a view.
    private mtd addHeld(analyzer: *BorrowAnalyzer, change: *const ChangedPlace, index: u32)
    {
        let table = ref analyzer.table
        let marks = unwrap analyzer.marks
        let owner = table.regions[change.owner != NoValue ? change.owner : change.region].root
        for ref entry in analyzer.now.entries
        {
            if entry.region == RegisterRegion
            {
                break
            }

            let region = ref table.regions[entry.region]
            if region.kind != .Content or
               region.root == owner or
               table.regions[region.root].kind != .Slot or
               entry.isRange or
               not .shows(analyzer, entry.set, change)
            {
                continue
            }

            let mark = analyzer.markOf(region.root)
            if mark != NoValue and
               marks.places[mark].kind == .Named and
               not marks.changes.isBetween(marks.places[mark].at)
            {
                .keep({index, mark, region.root, entry.place(), true})
            }
        }
    }

    private mtd keep(view: KeptView)
    {
        for i in reversed(.kept.count)
        {
            let known = ref .kept[i]
            if known.change == view.change and
               known.mark == view.mark and
               known.place == view.place
            {
                return
            }
        }

        .kept.add(view)
    }

    // Returns whether a value can show some of the storage that changes.
    private mtd const shows(analyzer: *const BorrowAnalyzer, set: PlaceSet, change: *const ChangedPlace)->bool
    {
        let table = ref analyzer.table

        // Two elements of one list can both be the first one, and only one of them ends.
        if change.whole != NoPlace and not (isWithin(table, set, change.whole) and isWithin(table, change.whole, set))
        {
            return false
        }

        for place in table.placesOf(set) where place.region == change.region
        {
            if change.last == Swag.U64.Max
            {
                return not table.isBlurred(place)
            }

            if place.stride == 0 and place.offset >= change.first and place.offset < change.last
            {
                return true
            }
        }

        return false
    }

    // Judges what the function did, once it is known.
    mtd judge(analyzer: *BorrowAnalyzer)
    {
        let table = ref analyzer.table
        for ref change in .changes
        {
            if change.last == Swag.U64.Max and
               not change.isEnd and
               .isGiven(table, change.region) and
               not .ended.contains(change.region) and
               .comesFromStart(analyzer, change)
            {
                .ended.add(change.region)
            }
        }

        for ref view in .kept
        {
            let change  = ref .changes[view.change]
            var isKnown = false
            for ref known in .views
            {
                isKnown = isKnown or known.at == change.at
            }

            // A call that also gives the variable its new value leaves nothing of the former one to read.
            if isKnown or
               .writesView(analyzer, change.at, view) or
               not .isTakenBefore(analyzer, change, view)
            {
                continue
            }

            let read = .findRead(analyzer, change.at, view)
            if read != NoValue
            {
                .views.add({change.at, change.owner != NoValue ? change.owner : change.region, view.mark, read, change.whole != NoPlace, change.isEnd})
            }
        }
    }

    // Returns whether the caller gave what leads to a region.
    private mtd const isGiven(table: *const BorrowTable, region: u32)->bool => table.regions[table.regions[region].root].kind == .Parameter
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Paths

private impl ViewChanges
{
    // Returns the block that holds an instruction.
    mtd const blockOf(function: *const IrFunction, at: u32)->u32
    {
        for ref block, i in function.blocks where at - #wrap block.first < block.count
        {
            return cast(u32, i)
        }

        return NoValue
    }

    mtd start(function: *const IrFunction, first: u32)
    {
        reset(ref .visited, function.blocks.count, false)
        .pending.clear()
        .pending.add(first)
    }

    // Returns whether the storage that changes can be the one that the function found when it started.
    mtd comesFromStart(analyzer: *BorrowAnalyzer, change: *const ChangedPlace)->bool
    {
        return .goBack(analyzer, change, null)
    }

    // Returns whether a variable took its view before a change, and of the storage that changes.
    //
    // What replaced the address of the storage since then gave it another one.
    mtd isTakenBefore(analyzer: *BorrowAnalyzer, change: *const ChangedPlace, view: *const KeptView)->bool
    {
        return .goBack(analyzer, change, view)
    }

    mtd goBack(analyzer: *BorrowAnalyzer, change: *const ChangedPlace, view: maybe *const KeptView)->bool
    {
        let function = unwrap analyzer.function
        let first    = .blockOf(function, change.at)
        var end      = change.at
        .start(function, first)
        while not .pending.isEmpty()
        {
            let block   = .pending.popBack()
            let range   = function.blocks[block]
            var isEnded = false
            for i in reversed(end - range.first)
            {
                let at = range.first + i
                if view != null and .writesView(analyzer, at, view)
                {
                    return true
                }

                if .replaces(analyzer, at, change)
                {
                    isEnded = true
                    break
                }
            }

            if not isEnded
            {
                if view == null and block == 0
                {
                    return true
                }

                for before in analyzer.graph.predecessorsOf(block)
                {
                    if not .visited[before] and (view == null or not .isNullAfter(analyzer, before, block, view))
                    {
                        .visited[before] = true
                        .pending.add(before)
                    }
                }
            }

            if not .pending.isEmpty()
            {
                let next = function.blocks[.pending.back()]
                end = next.first + next.count
            }
        }

        return false
    }

    // Returns the index of an instruction that reads a variable after a change, or `NoValue`.
    mtd findRead(analyzer: *BorrowAnalyzer, change: u32, view: *const KeptView)->u32
    {
        let function = unwrap analyzer.function
        let first    = .blockOf(function, change)
        var from     = change + 1
        .start(function, first)
        while not .pending.isEmpty()
        {
            let block   = .pending.popBack()
            let range   = function.blocks[block]
            var isEnded = false
            for at in from until range.first + range.count
            {
                if .readsView(analyzer, at, view)
                {
                    return at
                }

                if .writesView(analyzer, at, view)
                {
                    isEnded = true
                    break
                }
            }

            if not isEnded
            {
                .addNext(function, block)
            }

            if not .pending.isEmpty()
            {
                from = function.blocks[.pending.back()].first
            }
        }

        return NoValue
    }

    mtd addNext(function: *IrFunction, block: u32)
    {
        let next = successorsOf(function.terminatorOf(block))
        for target in [next.first, next.second] where target != NoValue and not .visited[target]
        {
            .visited[target] = true
            .pending.add(target)
        }
    }

    // Returns whether a loop goes to its next element after one of its instructions.
    //
    // It does when the instruction can run again once what the loop runs on an element is over.
    mtd goesOn(analyzer: *BorrowAnalyzer, change: u32, visit: *const VisitMark)->bool
    {
        let function = unwrap analyzer.function
        let first    = .blockOf(function, change)
        var turn     = TurnMark{visit.first, visit.last, visit.body}
        for ref item in (unwrap analyzer.marks).changes.turns
        {
            if item.position == visit.body and
               item.first <= change and
               change < item.last and
               item.first >= visit.first and
               item.last <= visit.last
            {
                turn = item
            }
        }

        .start(function, first)
        var left: Array!{u32}
        var isStart = true
        while not .pending.isEmpty()
        {
            let block = .pending.popBack()
            let range = function.blocks[block]
            let from  = isStart ? change : range.first
            isStart = false
            if from < turn.first or range.first + range.count > turn.last
            {
                left.add(block)
            }

            .addNext(function, block)
            .keepInside(function, visit)
        }

        if .visited[first] and (left.contains(first) or function.blocks[first].first < turn.first)
        {
            return true
        }

        reset(ref .visited, function.blocks.count, false)
        .pending = left
        while not .pending.isEmpty() and not .visited[first]
        {
            .addNext(function, .pending.popBack())
            .keepInside(function, visit)
        }

        return .visited[first]
    }

    // Leaves out the blocks that are not in a loop.
    mtd keepInside(function: *const IrFunction, visit: *const VisitMark)
    {
        for i in reversed(.pending.count)
        {
            let start = function.blocks[.pending[i]].first
            if start < visit.first or start >= visit.last
            {
                .pending.removeAt(i)
            }
        }
    }

    // Returns whether a branch only goes from a block to the next one when a variable is null.
    mtd const isNullAfter(analyzer: *BorrowAnalyzer, block, next: u32, view: *const KeptView)->bool
    {
        let function = unwrap analyzer.function
        let last     = function.terminatorOf(block)
        if view.slot != NoValue or last.op != .Branch or last.a == last.b
        {
            return false
        }

        let value  = (unwrap analyzer.marks).places[view.mark].value
        let range  = function.blocks[block]
        var wanted = last.dst
        var isNull = next == last.b
        for i in reversed(range.count)
        {
            // The condition is a test against null, or one of these compared with false.
            let inst = ref function.code[range.first + i]
            if inst.dst != wanted or inst.op != .Eq and inst.op != .Ne
            {
                continue
            }

            if analyzer.numberOf(inst.b).scale != 0 or analyzer.numberOf(inst.b).bits != 0
            {
                return false
            }

            isNull = inst.op == .Eq ? not isNull : isNull
            if inst.a == value
            {
                return isNull
            }

            wanted = inst.a
        }

        return false
    }
}

////////////////////////////////////////////////////////////////////////////////////////////////////
// Instructions

private impl ViewChanges
{
    // Returns whether an instruction reads a variable.
    mtd readsView(analyzer: *BorrowAnalyzer, at: u32, view: *const KeptView)->bool
    {
        let function = unwrap analyzer.function
        let inst     = ref function.code[at]
        if view.slot == NoValue
        {
            let value  = (unwrap analyzer.marks).places[view.mark].value
            var isRead = false
            visitReads(function, inst)
            {
                isRead = isRead or deref operand == value
            }

            return isRead
        }

        switch inst.op
        {
        case .Load:
            return .covers(analyzer, inst.a, inst.imm, sizeOf(inst.type), view)

        case .MemCopy:
            return .covers(analyzer, inst.b, 0, inst.imm, view)

        case .Call, .CallIndirect, .CallHost:

            // What runs at the end of a value is not in the source, nor is what the checks of the program add.
            if (unwrap analyzer.marks).isEnd(at) or
               inst.op == .Call and
               (unwrap analyzer.summaries).watchers.contains(inst.a) or
               .changesHolder(analyzer, inst, view)
            {
                return false
            }

            let isResult = inst.op == .Call and (unwrap analyzer.module).functions[inst.a].hasNewResult
            for i in inst.imm where i != 0 or not isResult
            {
                if .isInside(analyzer, function.arguments[inst.b + i], view)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns whether an instruction gives another value to a variable.
    mtd writesView(analyzer: *BorrowAnalyzer, at: u32, view: *const KeptView)->bool
    {
        let function = unwrap analyzer.function
        let inst     = ref function.code[at]
        if view.slot == NoValue
        {
            return writesValue(inst) and inst.dst == (unwrap analyzer.marks).places[view.mark].value
        }

        switch inst.op
        {
        case .Store:                   return .covers(analyzer, inst.a, inst.imm, sizeOf(inst.type), view) or .startsAgain(analyzer, inst.a, view)
        case .MemCopy, .MemZero:       return .covers(analyzer, inst.a, 0, inst.imm, view) or .startsAgain(analyzer, inst.a, view)
        case .Call:                    return .fillsResult(analyzer, inst) and .isInside(analyzer, function.arguments[inst.b], view) or .changesHolder(analyzer, inst, view)
        case .CallIndirect, .CallHost: return .changesHolder(analyzer, inst, view)
        default:                       return false
        }
    }

    // Returns whether an instruction writes in a variable that only leads to a view, which can then lead elsewhere.
    mtd const startsAgain(analyzer: *const BorrowAnalyzer, address: IrValue, view: *const KeptView)->bool
    {
        let places = analyzer.table.placesOf(analyzer.fixedFact(address))
        return view.place.region != view.slot and places.count == 1 and places[0].region == view.slot
    }

    // Returns whether a call can write the variable that holds a view, or that leads to it, such as a method that adds to
    // a list. For the end of a block, nothing tells then that the view is still there.
    mtd const changesHolder(analyzer: *const BorrowAnalyzer, inst: *const IrInst, view: *const KeptView)->bool
    {
        if not view.isAny
        {
            return false
        }

        let all     = unwrap analyzer.summaries
        let isKnown = inst.op == .Call and all.isKnown(inst.a)
        for i in inst.imm where not isKnown or all.records[inst.a].writes >> Math.min(cast(u64, i), 63) & 1 != 0
        {
            for place in analyzer.table.placesOf(analyzer.fixedFact((unwrap analyzer.function).arguments[inst.b + i]))
            {
                if place.region == view.slot
                {
                    return true
                }
            }
        }

        return false
    }

    mtd const fillsResult(analyzer: *const BorrowAnalyzer, inst: *const IrInst)->bool
    {
        return inst.imm != 0 and (unwrap analyzer.module).functions[inst.a].hasNewResult
    }

    // Returns whether `size` bytes at an address hold the view that a variable in memory keeps.
    mtd const covers(analyzer: *const BorrowAnalyzer, address: IrValue, offset, size: u64, view: *const KeptView)->bool
    {
        let places = analyzer.table.placesOf(analyzer.fixedFact(address))
        if places.count != 1 or places[0].region != view.place.region
        {
            return false
        }

        if view.isAny
        {
            let held = BorrowEntry{
                region: view.place.region,
                stride: view.place.stride,
                offset: view.place.offset,
                first: view.place.first,
                last: view.place.last,
                size: 8}
            return held.touches(places[0].after({0, 0, offset}), size)
        }

        return places[0].stride == 0 and view.place.offset - #wrap (places[0].offset + #wrap offset) < size
    }

    // Returns whether an address is the one of the value around a view, or of the view.
    mtd const isInside(analyzer: *const BorrowAnalyzer, address: IrValue, view: *const KeptView)->bool
    {
        let places = analyzer.table.placesOf(analyzer.fixedFact(address))
        return places.count == 1 and
               places[0].region == view.place.region and
               (places[0].stride == 0 and view.place.stride == 0
                ? places[0].offset <= view.place.offset
                : view.isAny)
    }

    // Returns whether an instruction always gives another address to the field that leads to the storage of a change.
    mtd replaces(analyzer: *BorrowAnalyzer, at: u32, change: *const ChangedPlace)->bool
    {
        let region = analyzer.table.regions[change.region]
        if region.kind != .Content or region.stride != 0
        {
            return false
        }

        let function = unwrap analyzer.function
        let inst     = ref function.code[at]
        switch inst.op
        {
        case .Store:
            return .isField(analyzer, analyzer.fixedFact(inst.a), inst.imm, sizeOf(inst.type), ref region)

        case .MemZero:
            return .isField(analyzer, analyzer.fixedFact(inst.a), 0, inst.imm, ref region)

        case .MemCopy:
            return .isField(analyzer, analyzer.fixedFact(inst.a), 0, inst.imm, ref region)

        case .Call:
            let all = unwrap analyzer.summaries
            if not all.isKnown(inst.a)
            {
                return false
            }

            let summary = ref all.records[inst.a]
            for ref entry in summary.entries
            {
                if entry.isWeak or
                   entry.stride != 0 or
                   entry.region == NoValue or
                   entry.region == ContextEntry
                {
                    continue
                }

                let target = ref summary.regions[entry.region]
                if target.parent == NoValue and
                   target.index < inst.imm and
                   .isField(analyzer, analyzer.fixedFact(function.arguments[inst.b + target.index]), entry.offset, entry.size, ref region)
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    // Returns whether `size` bytes after an address hold the field that leads to a region.
    mtd const isField(analyzer: *const BorrowAnalyzer, address: PlaceSet, offset, size: u64, region: *const BorrowRegion)->bool
    {
        let places = analyzer.table.placesOf(address)
        return places.count == 1 and
               places[0].region == region.parent and
               places[0].stride == 0 and
               region.offset - #wrap (places[0].offset + #wrap offset) < size
    }
}

// Returns whether all the regions of a set are in another one.
private func isWithin(table: *const BorrowTable, set, other: PlaceSet)->bool
{
    for place in table.placesOf(set)
    {
        var isFound = false
        for known in table.placesOf(other)
        {
            isFound = isFound or known.region == place.region
        }

        if not isFound
        {
            return false
        }
    }

    return true
}

// Returns whether a set has addresses, all in other regions than `region`: what a call returned is one with its fields.
private func leadsElsewhere(table: *const BorrowTable, set: PlaceSet, region: u32)->bool
{
    for place in table.placesOf(set) where place.region == region
    {
        return false
    }

    return table.placesOf(set).count != 0
}

// Returns whether the field whose addresses are `set` holds the one of `wanted` on every path.
//
// An owned field also gives the block that it led to before.
private func isOnlyIn(analyzer: *BorrowAnalyzer, set: PlaceSet, wanted: u32)->bool
{
    let table = ref analyzer.table
    for place in table.placesOf(set) where place.region != wanted
    {
        let field = ref table.regions[place.region]
        if field.kind != .Content or field.stride != 0
        {
            return false
        }

        var isTold = false
        for i in analyzer.now.find(field.parent, 0) until analyzer.now.entries.count
        {
            let entry = ref analyzer.now.entries[i]
            if entry.region != field.parent
            {
                break
            }

            if entry.touches({field.parent, 0, field.offset}, 8)
            {
                let shown = table.placesOf(entry.set)
                isTold = not entry.isWeak and
                         not entry.isRange and
                         entry.stride == 0 and
                         shown.count == 1 and
                         shown[0].region == wanted
                if not isTold
                {
                    return false
                }
            }
        }

        if not isTold
        {
            return false
        }
    }

    return true
}

// Returns whether the field that led to a region has another address now, on every path.
private func isDetached(analyzer: *BorrowAnalyzer, wanted: u32)->bool
{
    let table  = ref analyzer.table
    let region = table.regions[wanted]
    if region.kind != .Content or region.stride != 0
    {
        return false
    }

    let place  = BorrowPlace{region.parent, 0, region.offset}
    var isTold = false
    for i in analyzer.now.find(place.region, 0) until analyzer.now.entries.count
    {
        let entry = ref analyzer.now.entries[i]
        if entry.region != place.region
        {
            break
        }

        if not entry.touches(place, 8)
        {
            continue
        }

        if entry.isRange or entry.stride != 0
        {
            return false
        }

        for shown in table.placesOf(entry.set) where shown.region == wanted
        {
            return false
        }

        isTold = isTold or not entry.isWeak and entry.offset <= place.offset and entry.offset + entry.size >= place.offset + 8
    }

    return isTold
}

// Returns whether a region is what the values at some addresses own, with nothing else on the way unless `isHeld` is set.
private func leadsTo(table: *const BorrowTable, set: PlaceSet, region: u32, isHeld: bool)->bool
{
    var item = ref table.regions[region]
    while item.kind == .Content and (item.isOwned or isHeld)
    {
        for place in table.placesOf(set) where place.region == item.parent
        {
            return true
        }

        item = ref table.regions[item.parent]
    }

    return false
}

// Returns whether two sets lead to one region that can end: a variable of the function, what one owns, or what the
// caller gave. An address that a variable only holds, such as a text that a call returned, can be one that lasts.
private func sharesRegion(table: *const BorrowTable, first, second: PlaceSet)->bool
{
    for a in table.placesOf(first)
    {
        let region = ref table.regions[a.region]
        let kind   = table.regions[region.root].kind
        let isHeld = region.kind == .Content and not table.isOwnedByRoot(a.region)
        if kind != .Parameter and (kind != .Slot or isHeld)
        {
            continue
        }

        for b in table.placesOf(second) where a.region == b.region
        {
            return true
        }
    }

    return false
}
