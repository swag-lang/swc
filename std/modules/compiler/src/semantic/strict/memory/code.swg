#global internal
#global namespace Semantic

using Core

// The first walk: what each instruction does to the places that addresses lead to.

impl MemoryChecker
{
    // Reads the code, and reads it again when a loop can give an address or a closure to what comes before it.
    private mtd readAll()
    {
        const MaxTurns = 8
        .readCode()
        if not .hasLoop() or .graph.codes.isEmpty() and not .isReadBefore()
        {
            return
        }

        var known = .countKnown()
        for _ in MaxTurns
        {
            if .graph.isOver()
            {
                break
            }

            .events.clear()
            .stores.clear()
            .newObjects.clear()
            .movedObjects.clear()
            .innerStores.clear()
            .items.clear()
            .gives.clear()
            .moved.clear()
            .movedPlain.clear()
            .stales.clear()
            .staleAts.clear()
            .indexed.clear()
            .moveAts.clear()
            .circles.clear()
            .stayTakes.clear()
            .drops.clear()
            .findings!.resize(.firstFinding)
            .silentFindings.resize(.firstSilent)
            reset(ref .changedAt, .regionOf.count, 0_u32)
            .readCode()
            let count = .countKnown()
            if count == known and not .isReadBefore()
            {
                break
            }

            known = count
        }
    }

    // Counts what the variables have, to know whether another walk can learn something.
    private mtd countKnown()->u64
    {
        var result: u64
        for region in .slotRegion
        {
            var word = .graph.regions[.graph.find(region)].firstWord
            while word != NoValue
            {
                result += 1
                var code = .graph.regions[.graph.find(.graph.words[word].target)].firstCode
                while code != NoValue
                {
                    result += 1
                    code   = .graph.codes[code].next
                }

                word = .graph.words[word].next
            }
        }

        return result
    }

    // Returns whether an instruction read a value before the one that tells what this value leads to, or where.
    private mtd isReadBefore()->bool
    {
        let code = unwrap .code
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Copy, .Load, .Return:
                if .isLater(inst.a, i)
                {
                    return true
                }

            case .Select, .Add, .Sub, .And, .Store, .MemCopy, .AtomicLoad,
                 .AtomicStore, .AtomicExchange, .AtomicCompare:
                if .isLater(inst.a, i) or .isLater(inst.b, i)
                {
                    return true
                }

            case .Call, .CallHost, .CallIndirect:
                for value in rangeOf(ref code.arguments, inst.b, inst.imm)
                {
                    if .isLater(value, i)
                    {
                        return true
                    }
                }

            default:
                break
            }
        }

        return false
    }

    private mtd const isLater(value: IrValue, at: u64)->bool => value < .changedAt.count and .changedAt[value] >= at and .changedAt[value] != 0

    private mtd hasLoop()->bool
    {
        let code = unwrap .code
        for ref block, b in code.blocks
        {
            let next = successorsOf(code.lastOf(block))
            if next.first != NoValue and next.first <= b or next.second != NoValue and next.second <= b
            {
                return true
            }
        }

        return false
    }

    private mtd readCode()
    {
        let code     = unwrap .code
        let marks    = unwrap .marks
        let program  = unwrap .program
        var nextTake = 0_u64
        .codeSearch.runs.clear()
        .codeSearch.paramWrites.clear()
        for ref inst, i in code.code where not .graph.isOver()
        {
            let at = cast(u32, i)
            .current = at
            while nextTake < marks.takes.count and marks.takes[nextTake].at <= at
            {
                .readTake(ref marks.takes[nextTake])
                nextTake += 1
            }

            if inst.op == .Load and inst.type == .I64 and .writes[inst.dst] == 1
            {
                .loads[inst.dst] = at
            }

            switch inst.op
            {
            case .Copy:
                .derive(inst.dst, inst.a, 0)

            case .Select:
                .derive(inst.dst, inst.a, 0)
                .derive(inst.dst, inst.b, 0)
                .baseOf[inst.dst] = inst.dst

            case .Add where inst.type == .I64:
                if .isAddress(inst.a)
                {
                    .advance(inst.dst, inst.a, inst.b)
                }
                else if .isAddress(inst.b)
                {
                    .advance(inst.dst, inst.b, inst.a)
                }

            case .Mul where .writes[inst.dst] == 1:
                .scales[inst.dst] = .constants[inst.b] != AnyOffset ? .constants[inst.b] : .constants[inst.a] != AnyOffset ? .constants[inst.a] : 1_u64

            case .Shl where .writes[inst.dst] == 1 and .constants[inst.b] < 32:
                .scales[inst.dst] = 1_u64 << .constants[inst.b]

            case .Sub where inst.type == .I64:
                if .isAddress(inst.a) and not .isAddress(inst.b)
                {
                    let less = .constants[inst.b]
                    .derive(inst.dst, inst.a, less == AnyOffset ? AnyOffset : 0_u64 - #wrap less)
                }

            case .And where inst.type == .I64:
                if .isAddress(inst.a)
                {
                    .derive(inst.dst, inst.a, AnyOffset)
                }

            case .SlotAddress:
                .bind(inst.dst, .slotRegion[inst.a], inst.imm)

            case .GlobalAddress:
                let found = inst.detail == 1 ? null : .signatures!.globalAt(inst.imm)
                if found != null
                {
                    .bind(inst.dst, .globalRegion(found.symbol), inst.imm - found.first)
                }
                else
                {
                    let region = .graph.add(.Fixed, 0, Native.Invalid)
                    .bind(inst.dst, region, 0)
                    let closed = .signatures!.closedAt(inst.imm)
                    if closed != NoValue
                    {
                        .setCode(region, 0, closed)
                    }
                }

            case .LoadThread:
                .bind(inst.dst, .graph.add(.Global, 0, Native.Invalid), 0)

            case .Load, .AtomicLoad, .AtomicExchange, .AtomicCompare:
                if inst.type == .I64 and
                   .isAddress(inst.a) and
                   not Slice.contains(marks.counts, .originOf(inst.dst))
                {
                    .readWord(inst.dst, inst.a, inst.op == .Load ? inst.imm : 0_u64)
                }

                if inst.op == .AtomicExchange or inst.op == .AtomicCompare
                {
                    let value = inst.op == .AtomicExchange ? inst.b : cast(u32, inst.imm)
                    if inst.type == .I64 and .isAddress(value) and .isAddress(inst.a)
                    {
                        .storeView(at, .placeAt(inst.a, 0, 8), value)
                    }
                }

            case .FuncAddress:
                .given[inst.dst] = .signatures!.namedBy(inst)
                if .given[inst.dst] != NoValue
                {
                    if program.functions[.given[inst.dst]].isClosure
                    {
                        .judgeKeeper(at, .given[inst.dst])
                    }
                    else if not .isOnlyShown(inst.dst)
                    {
                        .judgeGiven(at, .given[inst.dst])
                    }
                }

            case .Store, .AtomicStore:
                if inst.type == .I64 and .given[inst.b] != NoValue and .isAddress(inst.a)
                {
                    .setCode(.regionOf[inst.a], .placeAt(inst.a, inst.op == .Store ? inst.imm : 0_u64, 8).first, .given[inst.b])
                }

                if inst.type == .I64 and .isAddress(inst.b) and .isAddress(inst.a)
                {
                    .storeView(at, .placeAt(inst.a, inst.op == .Store ? inst.imm : 0_u64, 8), inst.b)
                }

            case .MemCopy:
                if .isAddress(inst.a) and .isAddress(inst.b)
                {
                    .copyPlace(at, .placeAt(inst.a, 0, inst.imm), .placeAt(inst.b, 0, inst.imm), NoValue)
                }

            case .Call, .CallHost, .CallIndirect:
                if inst.op == .CallIndirect
                {
                    .callees[i] = .methodCalled(cast(u32, i), inst)
                }

                .readCall(at, inst)

            case .Return where inst.type == .I64 and inst.a != NoValue and .isAddress(inst.a):
                if .canReturn(program)
                {
                    .stores.add(MemoryStore{at: at, target: {region: .resultRegion()}, source: .regionOf[inst.a], first: .shiftOf[inst.a], size: .shownSize(.info!.returnType), base: .baseOf[inst.a], type: .types.targetOf(.info.returnType)})
                }

            default:
                break
            }
        }

        while nextTake < marks.takes.count
        {
            .readTake(ref marks.takes[nextTake])
            nextTake += 1
        }

        for ref leave in marks.leaves where .error != NoValue and .isAddress(.valueAt(leave.address, leave.at))
        {
            .readFail(leave)
        }
    }

    // An error owns what it says: the runtime copies each `string` that it has, and the rest of what it shows must stay.
    private mtd readFail(leave: *const LeaveMark)
    {
        var place = .placeAt(.valueAt(leave.address, leave.at), leave.offset, leave.size)
        if leave.isBoxed
        {
            // The value is copied, and not its address.
            let word = .graph.wordOf(.graph.find(place.region), place.first)
            if word == NoValue
            {
                return
            }

            place = {region: .graph.words[word].target, first: .graph.words[word].shift}
        }

        let types = ref .program!.types
        let type  = .graph.regions[.graph.find(place.region)].type
        var words: Array!{AddressWord}
        var shown: Array!{ShownPart}
        .listWords(type, place.first, ref words)
        for word in words where types.kindOf(types.plainOf(word.type)) != .String
        {
            if word.use == .View or word.use == .Up or word.use == .Unknown
            {
                .addShownParts(place.region, word.offset, word.size, word.type, ref shown, 0)
            }
            else if word.use == .Owned and word.target != Native.Invalid
            {
                let held = .graph.wordAt(place.region, word.offset, ref .types)
                .addShownParts(.graph.words[held].target, 0, WholeSize, word.target, ref shown, 1)
            }
        }

        for part in shown
        {
            .stores.add(MemoryStore{at: leave.at, target: {region: .error}, source: part.region, first: part.first, size: part.size})
        }
    }

    // Finds the method that a call through an interface asks for, or `NoValue`.
    private mtd methodCalled(at: u32, inst: *const IrInst)->u32
    {
        for ref mark in .marks!.methods where mark.at == at
        {
            return mark.function
        }

        if .loads[inst.a] == NoValue
        {
            return NoValue
        }

        let types = ref .program!.types
        let entry = ref .code!.code[.loads[inst.a]]
        var type  = Native.Invalid
        if .pairOf[entry.a] != NoValue
        {
            type = .pairType(.pairOf[entry.a])
        }
        else if .loads[entry.a] != NoValue
        {
            let table = ref .code.code[.loads[entry.a]]
            if .isAddress(table.a) and .shiftOf[table.a] != AnyOffset
            {
                let region = .graph.find(.regionOf[table.a])
                type = .typeAt(.graph.regions[region].type, .shiftOf[table.a] + #wrap table.imm - #wrap 8, 16)
            }
        }

        if type == Native.Invalid or types.kindOf(types.plainOf(type)) != .Interface or entry.imm < 8
        {
            return NoValue
        }

        let layout = types.interfaceOf(types.plainOf(type))
        let method = entry.imm / 8 - 1
        return method < layout.methodCount ? layout.firstMethod + cast(u32, method) : NoValue
    }

    // Returns the type of a variable or a parameter that takes two registers.
    private mtd const pairType(value: IrValue)->TypeId
    {
        if .typeOf[value] != Native.Invalid
        {
            return .typeOf[value]
        }

        let info = unwrap .info
        for ref place, i in .paramPlace where place.base == value and i < info.paramCount
        {
            return .program!.types.plainOf(.program.params[info.firstParam + i].type)
        }

        return Native.Invalid
    }

    private mtd const canReturn(program: *const Program)->bool
    {
        let type = .info!.returnType
        let kind = program.types.storageKind(type)
        return kind != .Function and TypeTable.isAddress(kind)
    }

    // Returns how much of a place the address of a type shows: one value for a pointer, and at least the start of the others.
    private mtd const shownSize(type: TypeId)->u64
    {
        let types  = ref .program!.types
        let target = types.kindOf(type) == .Pointer ? .types.targetOf(type) : Native.Invalid
        return target != Native.Invalid ? Math.max(types.sizeOf(target), 1) : 8
    }

    // Returns the region that stands for the result, which has no storage when it is in a register.
    private mtd resultRegion()->u32
    {
        if .result == NoValue
        {
            .result = .graph.add(.Result, 0, .info!.returnType)
        }

        return .result
    }

    // Returns how far a number takes an address: from an element to another one, the place in it is the same.
    private mtd stepOf(address, number: IrValue)->u64
    {
        if .constants[number] != AnyOffset
        {
            return .constants[number]
        }

        if .isIndex(address, number)
        {
            return 0
        }

        let size = .types.sizeOf(.graph.regions[.graph.find(.regionOf[address])].type)
        return size != 0 and .scales[number] % size == 0 ? 0_u64 : AnyOffset
    }

    // Tells where a number takes an address. The place of an array in its object can be added after the index.
    private mtd advance(target, address, number: IrValue)
    {
        let step = .stepOf(address, number)

        // A stride of a whole value of the region leads to another value of the block, as in a slice of arrays, even when it also is one
        // of an array inside that value. The values of the block are then not told apart.
        let size = .types.sizeOf(.graph.regions[.graph.find(.regionOf[address])].type)
        if .constants[number] == AnyOffset and step == 0 and (not .isIndex(address, number) or size != 0 and .scales[number] >= size)
        {
            .indexed.add(address)
        }

        .derive(target, address, step)
        if .constants[number] == AnyOffset and .shiftOf[target] == AnyOffset and .writes[target] == 1
        {
            .indexFrom[target] = .shiftOf[address]
            .scales[target]    = .scales[number]
        }
    }

    // Returns where an offset from an address is in its region.
    mtd shiftAt(address: IrValue, offset: u64)->u64
    {
        if .shiftOf[address] != AnyOffset or .indexFrom[address] == AnyOffset
        {
            return shifted(.shiftOf[address], offset)
        }

        let start = shifted(.indexFrom[address], offset)
        return .types.isIndex(.graph.regions[.graph.find(.regionOf[address])].type, start, .scales[address]) ? start : AnyOffset
    }

    // Returns whether a number takes the address of an element of a long array to another one.
    private mtd isIndex(address, number: IrValue)->bool
    {
        return .types.isIndex(.graph.regions[.graph.find(.regionOf[address])].type, .shiftOf[address], .scales[number])
    }

    #[Swag.Inline]
    mtd const isAddress(value: IrValue)->bool => value != NoValue and .regionOf[value] != NoValue

    private mtd derive(target, source: IrValue, shift: u64)
    {
        if .isAddress(source)
        {
            .bind(target, .regionOf[source], .shiftAt(source, shift))
            if .shiftOf[target] == AnyOffset and
               .indexFrom[source] != AnyOffset and
               .writes[target] == 1
            {
                .indexFrom[target] = shifted(.indexFrom[source], shift)
                .scales[target]    = .scales[source]
            }

            if .writes[target] == 1 and .typeOf[target] == Native.Invalid
            {
                .baseOf[target] = .baseOf[source]
            }
        }
    }

    // Returns the place that an address leads to. The elements of a block have the one of the first element, as the words of a region: see
    // [[RegionGraph.wordAt]].
    mtd placeAt(address: IrValue, offset, size: u64)->MemoryPlace
    {
        var result = .elementAt(address, offset, size)
        result.first = .foldedAt(.graph.find(result.region), result.first, size)
        return result
    }

    // Returns the same place with its own element.
    mtd elementAt(address: IrValue, offset, size: u64)->MemoryPlace
    {
        let first  = .shiftAt(address, offset)
        let place  = .types.sharedPlace(.graph.regions[.graph.find(.regionOf[address])].type, first)
        var result = MemoryPlace{region: .regionOf[address], first: place.first, size: size, base: .baseOf[address]}
        if place.end != 0 and size != WholeSize and place.first + size > place.start + place.size
        {
            // Several elements, with perhaps what follows them.
            result.first = place.start
            result.size  = first + size > place.end ? first + size - place.start : size
        }

        return result
    }

    // Returns where the words of a region have what one of its elements has at an offset. A part of several elements starts with the first one.
    mtd foldedAt(region: u32, first, size: u64)->u64
    {
        let width = .types.sizeOf(.graph.regions[region].type)
        if first == AnyOffset or width == 0 or first < width
        {
            return first
        }

        let rest = first % width
        return size != WholeSize and size > width - rest ? 0_u64 : rest
    }

    // Returns whether a place is a part of a long array: what is known of it is known of all the elements together, so that writing
    // one of them replaces nothing.
    mtd isShared(region: u32, first, size: u64)->bool
    {
        if first == AnyOffset or size == 0 or size == WholeSize
        {
            return false
        }

        // A span without a representable end cannot identify one exact place.
        if size > Swag.U64.Max - first
        {
            return true
        }

        let type  = .graph.regions[.graph.find(region)].type
        let start = .types.sharedPlace(type, first)
        if start.end != 0
        {
            return first + size < start.end
        }

        let last = .types.sharedPlace(type, first + size - 1)
        return last.end != 0 and first + size < last.end
    }

    private mtd readWord(target, address: IrValue, offset: u64)
    {
        let region = .regionOf[address]
        let word   = .graph.wordAt(region, .shiftAt(address, offset), ref .types)
        let found  = .graph.words[word]
        if found.use == .None
        {
            return
        }

        .bind(target, found.target, found.shift)
    }

    // Returns whether a debugger is the only one to read a value.
    private mtd const isOnlyShown(value: IrValue)->bool
    {
        let code = unwrap .code
        if code.shown.isEmpty() or code.arguments.contains(value)
        {
            return false
        }

        for ref inst in code.code
        {
            switch inst.op
            {
            case .Nop, .Jump, .Branch, .Call, .CallHost, .Const,
                 .FuncAddress, .HostAddress, .SlotAddress, .GlobalAddress:
                break

            default:
                if inst.a == value or inst.b == value
                {
                    return false
                }
            }
        }

        return true
    }

    // Leaves an address in a place.
    private mtd storeView(at: u32, target: MemoryPlace, value: IrValue)
    {
        let word = .graph.wordAt(target.region, target.first, ref .types)
        if .graph.words[word].use == .None
        {
            return
        }

        let source = .regionOf[value]
        let shift  = .shiftOf[value]
        let fact   = .types.wordAt(.graph.regions[.graph.find(target.region)].type, target.first)
        let type   = .program!.types.kindOf(.program.types.plainOf(fact.type)) == .Interface ? fact.type : fact.target
        if .graph.words[word].isItem or .graph.words[word].use == .Owned
        {
            .items.add({at: at, value: value, type: type})
        }
        else if .signatures!.structs.hasLists and TypeTable.isAddress(.program.types.kindOf(target.type != Native.Invalid ? target.type : .graph.regions[.graph.find(target.region)].type))
        {
            .items.add({at, value, target.region, type})
        }

        if .graph.words[word].use != .Owned
        {
            .stores.add(MemoryStore{at: at, target: target, source: source, first: shift, size: WholeSize, base: .baseOf[value], type: fact.target})
        }

        .joinWord(word, target.region, source, shift)
    }

    // Tells that a word shows a region. The one of a variable of the function has the same origins as what it receives.
    //
    // With `isExact`, it shows this region itself, and nothing that this one owns.
    private mtd joinWord(word, holder, source: u32, shift: u64, isExact = false)
    {
        let target = .graph.words[word].target
        if .graph.find(target) == .graph.find(source) or .graph.isFixed(source) and .graph.regions[.graph.find(source)].firstCode == NoValue
        {
            return
        }

        if .graph.regions[.graph.find(holder)].flags == .Local or .graph.words[word].isItem
        {
            .graph.words[word].shift = .graph.words[word].shift == shift or not .graph.hasWords(.graph.find(target)) ? shift : AnyOffset
            .graph.unite(target, source)
            return
        }

        .graph.putInside(target, {kind: .Inside, region: source, first: 0, size: WholeSize, from: StoredPart})
        if not isExact
        {
            .graph.regions[.graph.find(target)].isLoose = true
        }
    }

    // Copies the addresses of a value to another place.
    mtd copyPlace(at: u32, target, source: MemoryPlace, callee: u32)
    {
        var words: Array!{AddressWord}
        let into = .graph.find(target.region)
        let from = .graph.find(source.region)

        // What a closure captured has the type of what comes there.
        let isCapture = target.first != AnyOffset and
                        .isInClosure(into, target.first) and
                        .graph.regions[from].type != Native.Invalid
        let shared = .graph.regions[into].type != Native.Invalid and not isCapture ? into : from
        let type   = .graph.regions[shared].type
        let start  = shared == into ? target.first : source.first
        .noteCopied(at, .graph.regions[into].type, source, target)
        if .copyClosure(at, target, source, callee)
        {
            return
        }

        if type == Native.Invalid or start == AnyOffset and target.size == WholeSize
        {
            // Every address of one can be anywhere in the other.
            if source.size >= 8
            {
                .copyWord(at, target, source, AnyOffset, AnyOffset, .Unknown, callee)
            }

            return
        }

        // An offset in a block of elements is the same in each one.
        let size = .program!.types.sizeOf(type)
        let rest = start == AnyOffset or size == 0 ? 0_u64 : start % size
        .listWords(type, 0, ref words)
        for word in words
        {
            let isAny = start == AnyOffset or word.offset == AnyOffset
            if not isAny and .program.types.kindOf(.program.types.plainOf(word.type)) == .Closure
            {
                var into2 = target
                var from2 = source
                into2.first = shifted(into2.first, word.offset - #wrap rest)
                from2.first = shifted(from2.first, word.offset - #wrap rest)
                if .copyClosure(at, into2, from2, callee)
                {
                    continue
                }
            }

            if isAny or word.offset + word.size > rest and (target.size == WholeSize or word.offset < rest + target.size)
            {
                let offset = isAny ? AnyOffset : word.offset - #wrap rest
                .copyWord(at, target, source, offset, offset, word.use, callee, false, word.target)
            }
        }
    }

    private mtd copyWord(at: u32, target, source: MemoryPlace, targetOffset, sourceOffset: u64, use: AddressUse, callee: u32, isExact = false, type = Native.Invalid)
    {
        let into = .graph.wordAt(target.region, shifted(target.first, targetOffset), ref .types)
        let from = .graph.wordAt(source.region, shifted(source.first, sourceOffset), ref .types)
        if .graph.words[from].use == .None or .graph.words[into].use == .None
        {
            return
        }

        if .graph.words[from].use == .Owned and .isInClosure(.graph.find(target.region), shifted(target.first, targetOffset))
        {
            // Only a capture with `#move` puts an owner in a closure.
            .graph.words[into].use = .Owned
        }

        let shown = .graph.words[from].target
        if .graph.words[into].isItem and not .graph.words[from].isItem or .graph.words[into].use == .Owned and .graph.words[from].use == .View
        {
            .items.add({at, NoValue})
        }

        if use == .Owned
        {
            if .graph.isFixed(source.region)
            {
                // A constant owns nothing.
                return
            }

            // What is owned goes with it, and what this shows is the same.
            .deep.clear()
            .shareViews(at, target, .graph.words[into].target, shown, callee, 0)
            return
        }

        .stores.add(MemoryStore{
            at:         at,
            target:     target,
            source:     shown,
            first:      .graph.words[from].shift,
            size:       WholeSize,
            callee:     callee,
            copiedWord: from,
            copiedBase: source.base,
            type:       type,
            wordRegion: target.region,
            wordFirst:  .graph.words[into].offset})
        .joinWord(into, target.region, shown, .graph.words[from].shift, isExact and .graph.words[from].shift == 0)
    }

    // Tells that what a value owns shows what another one does.
    private mtd shareViews(at: u32, place: MemoryPlace, target, source: u32, callee, depth: u32)
    {
        let type = .graph.regions[.graph.find(target)].type
        if .graph.find(target) == .graph.find(source) or
           not .types.hasView(type) or
           .graph.isOver() or
           not .isNext(target, type, depth)
        {
            return
        }

        if .types.hasClosure(type)
        {
            .brought.add({target, source})
        }

        var words: Array!{AddressWord}
        if type != Native.Invalid
        {
            .listWords(type, 0, ref words)
        }

        for word in words
        {
            let into = .graph.wordAt(target, word.offset, ref .types)
            let from = .graph.wordAt(source, word.offset, ref .types)
            if .graph.words[from].use == .None or .graph.words[into].use == .None
            {
                continue
            }

            let shown = .graph.words[from].target
            if .graph.words[into].isItem
            {
                .copyItems(at, ref place, from)
            }

            if word.use == .Owned
            {
                .shareViews(at, place, .graph.words[into].target, shown, callee, depth + 1)
            }
            else
            {
                // The object of a list goes with it.
                if not .graph.words[into].isItem or not .graph.words[from].isItem
                {
                    .stores.add(MemoryStore{at: at, target: place, source: shown, first: .graph.words[from].shift, size: WholeSize, callee: callee, type: word.target, wordRegion: target, wordFirst: word.offset})
                }
                else if .signatures!.of(.index).makesResult
                {
                    .movedObjects.add({into: place.region, from: shown})
                }

                .joinWord(into, place.region, shown, .graph.words[from].shift)
            }
        }
    }

    // A value that goes elsewhere leaves nothing, and its views end.
    private mtd readTake(mark: *const TakeMark)
    {
        let from = .valueAt(mark.source, mark.at)
        let into = .valueAt(mark.target, mark.at)
        if mark.isCopied or not .isAddress(from) or mark.at == 0
        {
            return
        }

        let source = .elementAt(from, mark.sourceOffset, mark.size)
        .move(mark.at - 1, source, NoValue)
        if mark.isStale and not .isTrusted[mark.at - 1]
        {
            .stales.add(source)
            .staleAts.add(mark.at - 1)
        }
        if .isAddress(into)
        {
            .circles.add({mark.at - 1, .placeAt(into, mark.targetOffset, mark.size), .events.back().place.type})
            .readStay(mark, from, into)
        }
    }

    mtd move(at: u32, source: MemoryPlace, callee: u32)
        where ends .events
        where ends .moveAts
        where ends .moved
        where ends .movedPlain
    {
        var place = source
        let type  = .graph.regions[.graph.find(source.region)].type
        if place.type == Native.Invalid
        {
            let isCapture = .captures != NoValue and .graph.find(source.region) == .graph.find(.captures)
            place.type = isCapture ? .captureAt(source.first, source.size) : source.first == 0 ? type : .typeAt(type, source.first, source.size)
        }

        var folded = place
        folded.first = .foldedAt(.graph.find(place.region), place.first, place.size)
        .events.add(MemoryEvent{at: at, kind: .Moves, place: folded, callee: callee, name: .nameOf[source.base]})
        if place.type == Native.Invalid or .types.isLost(place.type)
        {
            .addMoved(at, ref place, place.type != Native.Invalid and not .types.hasObject(place.type))
        }
    }

    // Remembers a place that has no value any more, part by part: each one can get a value alone.
    private mtd addMoved(at: u32, place: *const MemoryPlace, isPlain: bool)
        where ends .moveAts
        where ends .moved
        where ends .movedPlain
    {
        const MaxParts = 16_u64
        const MaxSize  = 256_u64
        let types  = ref .program!.types
        let type   = types.plainOf(place.type)
        let item   = types.get(type)
        let canCut = place.first != AnyOffset and types.sizeOf(type) <= MaxSize
        var part   = deref place
        if canCut and item.kind == .Struct and not (item.flags & .Union)
        {
            let layout = types.structOf(type)
            if layout.fieldCount != 0 and layout.fieldCount <= MaxParts
            {
                for i in layout.firstField until layout.firstField + layout.fieldCount
                {
                    part.first = place.first + types.fields[i].offset
                    part.size  = types.sizeOf(types.fields[i].type)
                    part.type  = types.fields[i].type
                    .addMoved(at, ref part, isPlain)
                }

                return
            }
        }

        if canCut and item.kind == .Array
        {
            let width = types.sizeOf(item.element)
            let count = width != 0 ? types.sizeOf(type) / width : 0_u64
            if count != 0 and count <= MaxParts
            {
                part.size = width
                part.type = item.element
                for i in count
                {
                    part.first = place.first + i * width
                    .addMoved(at, ref part, isPlain)
                }

                return
            }
        }

        .moved.add(deref place)
        .moveAts.add(at)
        .movedPlain.add(isPlain)
    }

    // Returns the type of what this closure captured at a place, or `Invalid`.
    private mtd const captureAt(offset, size: u64)->TypeId
    {
        let program = unwrap .program
        let info    = unwrap .info
        for ref capture in rangeOf(ref program.closureCaptures, info.firstCapture, info.captureCount)
        {
            let width = program.types.sizeOf(capture.type)
            if not capture.isAddress and offset >= capture.offset and offset < capture.offset + width
            {
                return .typeAt(capture.type, offset - capture.offset, size)
            }
        }

        return 0
    }

    // Returns the type of a field of a type by its place, or `Invalid`. With `unshared`, reject offset overlays along the path.
    mtd const typeAt(type: TypeId, offset, size: u64, unshared = false)->TypeId
    {
        let types = ref .program!.types
        var item  = types.plainOf(type)
        var rest  = offset
        if offset == AnyOffset
        {
            return size == types.sizeOf(item) ? item : 0_u32
        }

        while item != Native.Invalid
        {
            let record = types.get(item)
            if types.sizeOf(item) == size and rest == 0 and record.kind != .Record
            {
                return item
            }

            if record.kind == .Array
            {
                let width = types.sizeOf(record.element)
                rest = width != 0 ? rest % width : 0_u64
                item = types.plainOf(record.element)
                continue
            }

            if not TypeTable.hasFields(record.kind)
            {
                return 0
            }

            let layout = types.structOf(item)
            if unshared
            {
                for ref field in types.fieldsOf(layout) where field.shares != 0 and meets(field.offset, types.sizeOf(field.type), rest, size)
                {
                    return Native.Invalid
                }
            }

            var next   = Native.Invalid
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset <= rest and rest < field.offset + types.sizeOf(field.type)
                {
                    next = types.plainOf(field.type)
                    rest -= field.offset
                    break
                }
            }

            item = next
        }

        return 0
    }

    // The end of a block is the one of its variables, whichever way the code leaves it.
    private mtd readScopes()
    {
        let code   = unwrap .code
        let marks  = unwrap .marks
        let slotOf = ref .slotOf
        reset(slotOf, code.values.count, NoValue)
        for ref inst in code.code where inst.op == .SlotAddress and .writes[inst.dst] == 1
        {
            slotOf[inst.dst] = inst.a
        }

        // The variables of each scope, in the order of the source.
        reset(ref .firstOf, marks.scopes.count, NoValue)
        .nextOf.resize(marks.places.count)
        for i in reversed(marks.places.count)
        {
            let place = ref marks.places[i]
            if place.extent < marks.scopes.count and
               slotOf[place.value] != NoValue and
               place.kind != .Temporary
            {
                .nextOf[i] = .firstOf[place.extent]
                .firstOf[place.extent] = cast(u32, i)
            }
        }

        for ref scoped in marks.strict where scoped.kind == .Scope
        {
            var firstBlock = Swag.U64.Max
            var named      = scoped.what < marks.scopes.count ? .firstOf[scoped.what] : NoValue
            while named != NoValue
            {
                let place = ref marks.places[named]
                named = .nextOf[named]
                let region = .slotRegion[slotOf[place.value]]
                var event  = MemoryEvent{at: scoped.last, kind: .Leaves, place: {region: region, type: .graph.regions[.graph.find(region)].type}, isStorage: true, isEntry: true, isGiven: true, name: place.name}
                event.isStay = .holdsForBlock(slotOf[place.value])
                if firstBlock == Swag.U64.Max
                {
                    firstBlock = blockAt(ref code.blocks, scoped.first)
                }

                for ref block in code.blocks[firstBlock until code.blocks.count]
                {
                    if block.first >= scoped.last
                    {
                        break
                    }

                    let last = block.first + block.count - 1
                    if scoped.last <= last and
                       block.first + block.count > scoped.first
                    {
                        // The code goes on after the block.
                        event.at = scoped.last
                        .events.add(event)
                    }

                    if last < scoped.first or last >= scoped.last
                    {
                        continue
                    }

                    for goal in successorsOf(ref code.code[last])
                    {
                        let first = code.blocks[goal].first
                        if first < scoped.first or first >= scoped.last
                        {
                            event.at = first
                            .events.add(event)
                        }
                    }
                }
            }
        }
    }
}

// Returns the first block with an instruction at a place of the code or after it: they follow each other.
private func blockAt(blocks: *const Array!{IrBlock}, at: u32)->u64
{
    var low  = 0_u64
    var high = blocks.count
    while low < high
    {
        let middle = (low + high) / 2
        let block  = ref blocks[middle]
        if block.first + block.count <= at
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low
}
