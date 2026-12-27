#global internal
#global namespace Semantic

using Core

// What another task can change ends the views of it: what a lock guards when this lock is given back, and the variables `tls` when
// another task can run on this thread.

impl MemoryChecker
{
    // Binds the address of a variable `tls`, which the runtime gives, to this variable. Returns whether the call is the one of the runtime.
    private mtd bindThread(inst: *const IrInst)->bool
    {
        for ref mark in .threads where mark.first == inst.dst
        {
            .bind(inst.dst, .globalRegion(mark.what), 0)
            return true
        }

        return false
    }

    // Adds what each call ends because it lets another task run.
    private mtd readShared()
    {
        let code     = unwrap .code
        let program  = unwrap .program
        let effects  = unwrap .effects
        var hasThread: bool
        for ref known in .globalList
        {
            hasThread = hasThread or isThreadLocal(program, known.symbol)
        }

        var places: ThreadPlaces
        if hasThread
        {
            places.readClosure(program, code, ref program.functions[.index], effects.testCalls())
        }

        for ref inst, i in code.code where inst.op == .Call or inst.op == .CallIndirect
        {
            let at = cast(u32, i)
            if hasThread and effects.runsOthers(program, .index, ref places, at, inst)
            {
                .endThread(at, inst)
            }

            if inst.op != .Call
            {
                continue
            }

            let callee = program.owners[inst.a]
            switch effects.callOf(callee)
            {
            case .Unlock, .WaitUntil:
                .endGuarded(at, callee, .placeAt(code.arguments[inst.b], 0, 0))

            case .Wait, .WaitLimited:
                // A condition receives the lock that it gives back.
                let info = ref program.functions[callee]
                for k in info.paramCount where k < inst.imm and isLock(program, .types.targetOf(program.params[info.firstParam + k].type))
                {
                    .endGuarded(at, callee, .placeAt(code.arguments[inst.b + k], 0, 0))
                }

            case .UnlockTwo:
                .endGuarded(at, callee, .placeAt(code.arguments[inst.b], 0, 0))
                .endGuarded(at, callee, .placeAt(code.arguments[inst.b + 1], 0, 0))

            case .None where effects.of(program, callee).waits:
                .endHeld(at, inst, callee)

            default:
                break
            }
        }
    }

    // Ends the views of the variables `tls`.
    private mtd endThread(at: u32, inst: *const IrInst)
    {
        let program = unwrap .program
        let callee  = inst.op == .Call ? program.owners[inst.a] : NoValue
        for ref known in .globalList where isThreadLocal(program, known.symbol)
        {
            .graph.steps += 1
            .events.add(MemoryEvent{
                at: at,
                kind: .Ends,
                place: {region: known.region, type: program.symbols[known.symbol].type, flags: .Global, root: known.symbol},
                isStorage: true,
                isGiven: true,
                callee: callee})
        }
    }

    // Ends the views of what the locks guard that a call needs and can give back while it waits.
    private mtd endHeld(at: u32, inst: *const IrInst, callee: u32)
    {
        let program = unwrap .program
        let info    = ref program.functions[callee]
        var params: Array!{MemoryPlace}
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Holds
        {
            if params.isEmpty()
            {
                let isStored = returnsInMemory(program, info.returnType)
                .readArguments(rangeOf(ref .code!.arguments, inst.b, inst.imm)[isStored ? 1_u64 : 0 to], info, ref params)
            }

            let written = ref program.clausePlaces[program.clauses[i].firstPlace]
            let place   = placeOf(program, info, written)
            .endGuarded(at, callee, .resolve(ref place, params.toSlice()))
        }
    }

    // Ends the views of what the lock at a place guards.
    private mtd endGuarded(at, callee: u32, lock: MemoryPlace)
    {
        if lock.region == NoValue
        {
            return
        }

        let program = unwrap .program
        let levels  = ref .effects!.levels
        let region  = .graph.find(lock.region)
        for ref known in .globalList where .graph.find(known.region) == region
        {
            // A lock that is a variable guards other ones, by its name.
            let symbol = ref program.symbols[known.symbol]
            for ref other in .globalList where levels.guardOf(program, program.symbols[other.symbol].attributes.uses) == symbol.name and
                                               program.symbols[other.symbol].parent == symbol.parent
            {
                .graph.steps += 1
                .events.add(MemoryEvent{
                    at: at,
                    kind: .Ends,
                    place: {region: other.region, type: program.symbols[other.symbol].type, flags: .Global, root: other.symbol},
                    isStorage: true,
                    isGiven: true,
                    callee: callee})
            }
        }

        // The struct that has the lock, and where it starts.
        var owner = Native.Invalid
        var first = AnyOffset
        var name  = 0_u32
        for ref mark in .marks!.fields where isLock(program, mark.type) and .isAddress(mark.address)
        {
            let place = .placeAt(mark.address, mark.offset, 0)
            if .graph.find(place.region) == region and place.first == lock.first
            {
                owner = mark.owner
                name  = mark.name
                first = place.first == AnyOffset ? AnyOffset : place.first - #wrap mark.place
            }
        }

        if owner == Native.Invalid
        {
            .findOwner(.graph.regions[region].type, 0, lock.first, ref owner, ref first, ref name)
        }

        if program.types.kindOf(owner) != .Struct
        {
            return
        }

        let layout = program.types.structOf(owner)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref program.types.fields[i]
            .graph.steps += 1
            if levels.guardOf(program, field.uses) != name
            {
                continue
            }

            let type = program.types.plainOf(field.type)
            .events.add(MemoryEvent{
                at: at,
                kind: .Ends,
                place: {region: lock.region, first: shifted(first, field.offset), size: program.types.sizeOf(type), type: type},
                isGiven: true,
                callee: callee,
                guarded: type})
        }
    }

    // Finds the struct with the lock that is at an offset of a type.
    private mtd findOwner(type: TypeId, start, offset: u64, owner: *TypeId, first: *u64, name: *NameId)
    {
        let types = ref .program!.types
        if types.kindOf(type) != .Struct
        {
            return
        }

        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            let place = start + field.offset
            if isLock(.program, field.type) and place == offset
            {
                deref owner = type
                deref first = start
                deref name  = field.name
                return
            }

            if place <= offset and offset < place + types.sizeOf(field.type)
            {
                .findOwner(types.plainOf(field.type), place, offset, owner, first, name)
            }
        }
    }

    // Returns whether a function that is given at an instruction can end what a variable of the program owns, although its type does not say it.
    //
    // Nobody has a view of what a lock guards when a function that takes this lock is called, nor of what is bound to an executor when a
    // task starts there.
    private mtd const isShared(at: u32, symbol: SymbolId)->bool
    {
        let program = unwrap .program
        let effects = unwrap .effects
        let uses    = program.symbols[symbol].attributes.uses
        if effects.levels.guardOf(program, uses) != 0
        {
            return true
        }

        let inst    = ref .code!.code[at]
        let isStart = inst.op == .Call and effects.callOf(program.owners[inst.a]) == .Start
        return isStart and effects.executors.boundOf(program, uses) != 0
    }

    // Returns whether a clause `ends` only names such variables.
    private mtd const isOnlyShared(at: u32, clause: *const Clause)->bool
    {
        for ref place in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount) where place.root != .Global or not .isShared(at, place.index)
        {
            return false
        }

        return true
    }

    // Returns whether a lock guards a variable of the program and the function takes it itself: its callers then have no view of this one.
    private mtd const takesItsLock(symbol: SymbolId)->bool
    {
        let program = unwrap .program
        let info    = unwrap .info
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Holds
        {
            return false
        }

        return .effects!.levels.guardOf(program, program.symbols[symbol].attributes.uses) != 0
    }

    // Adds the addresses that lead in the field that an event ends, and not the ones of the struct with this field.
    private mtd addField(event: *const MemoryEvent)
    {
        let region = .graph.find(event.place.region)
        let place  = ref event.place
        for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
        {
            let holder = .flow.holders[h]
            let isWord = holder >= .flow.firstWord
            let shift  = isWord ? .graph.words[holder - .flow.firstWord].shift : .shiftOf[holder]
            let target = isWord ? .targetOfWord(cast(u32, holder - .flow.firstWord)) : .typeOf[holder] != Native.Invalid ? .types.targetOf(.typeOf[holder]) : 0_u32
            .graph.steps += 1
            let isIn = shift == AnyOffset or place.first == AnyOffset ? target != Native.Invalid and .types.holds(event.guarded, target) : place.first <= shift and shift < place.first + place.size
            if isIn and .types.sizeOf(target) <= place.size
            {
                .flow.inner.add(holder)
            }
        }
    }
}

// Returns whether a variable of the program has one place for each thread.
private func isThreadLocal(program: *const Program, symbol: SymbolId)->bool => program.symbols[symbol].value.count != 0
