#global internal
#global namespace Semantic

using Core

// The fields that own one object by a raw pointer, as `item: maybe *Item` with `Swag.Owns`.
//
// Such a field has an object that nothing else owns. A function that deletes this object, or gives it to another owner, gives another
// value to the field: before, or after and then before anything can read the field again. Only the `opDrop` of the struct leaves it as it is.

// Tells where a pointer that owns its object was read.
private struct OwnedWord
{
    region:  u32 = NoValue
    offset:  u64
    address: IrValue
}

impl MemoryChecker
{
    // Returns the field that an instruction reads, when this field owns an object, or no region.
    private mtd ownedWord(at: u32)->OwnedWord
    {
        let inst = ref .code!.code[at]
        if inst.op != .Load or inst.type != .I64 or not .isAddress(inst.a)
        {
            return {}
        }

        let place  = .placeAt(inst.a, inst.imm, 8)
        let region = .graph.find(place.region)
        let word   = place.first == AnyOffset ? NoValue : .graph.wordOf(region, place.first)
        if word == NoValue or
           .graph.words[word].use != .Owned or
           .graph.words[word].isItem or
           .graph.regions[.graph.find(.graph.words[word].target)].isOwner
        {
            return {}
        }

        return {region, place.first, inst.a}
    }

    // Returns whether an instruction gives another value to a field.
    private mtd replaces(inst: *const IrInst, word: *const OwnedWord)->bool
    {
        if inst.op != .Store and inst.op != .AtomicStore and inst.op != .MemZero or not .isAddress(inst.a)
        {
            return false
        }

        let size  = inst.op == .MemZero ? inst.imm : 8_u64
        let place = .placeAt(inst.a, inst.op == .Store ? inst.imm : 0_u64, size)
        if .graph.find(place.region) != word.region or
           place.first == AnyOffset or
           place.first > word.offset or
           word.offset + 8 > place.first + size
        {
            return false
        }

        return inst.a == word.address or .graph.isOne(word.region) and not .isShared(word.region, word.offset, 8)
    }

    // Returns whether the function is the end of the object that has a field.
    private mtd isLastUse(word: *const OwnedWord)->bool =>
        .info!.symbol != 0 and
        .program!.names.get(.program.symbols[.info.symbol].name) == "opDrop" and
        .info.paramCount != 0 and
        .graph.find(.paramPlace[0].region) == word.region

    // Returns whether an instruction can read a field, or lets something else do it.
    private mtd readsWord(at: u32, word: *const OwnedWord)->bool
    {
        let inst = ref .code!.code[at]
        switch inst.op
        {
        case .Load, .MemCopy, .AtomicLoad, .AtomicExchange, .AtomicCompare:
            let address = inst.op == .MemCopy ? inst.b : inst.a
            if not .isAddress(address) or .graph.find(.regionOf[address]) != word.region
            {
                return false
            }

            let place = .placeAt(address, inst.op == .Load ? inst.imm : 0_u64, inst.op == .MemCopy ? inst.imm : 8_u64)
            return meets(word.offset, 8, place.first, place.size)

        case .Return:
            return not .isLastUse(word)

        case .Call, .CallHost, .CallIndirect:
            if .callees[at] != NoValue and .signatures!.of(.callees[at]).isRuntime
            {
                return false
            }

            // Nobody waits for the lock of an object that ends, and a lock runs nothing of the program.
            let receiver = .callees[at] != NoValue ? .program!.functions[.callees[at]].receiver : cast(TypeId, Native.Invalid)
            if receiver != Native.Invalid and isLock(unwrap .program, .program.types.plainOf(receiver)) and .isLastUse(word)
            {
                return false
            }

            for value in rangeOf(ref .code.arguments, inst.b, inst.imm) where .isAddress(value) and .graph.find(.regionOf[value]) == word.region
            {
                return true
            }

            return .outside[word.region] != OnlyLocal and .canReadObject(at, inst, .graph.regions[word.region].type, word.region)

        default:
            return false
        }
    }

    // Returns whether the code can go from after an instruction to `goal` while a field still has the same value, or to anything that can read
    // the field, without a goal.
    private mtd keepsWord(from, goal: u32, word: *const OwnedWord)->bool
    {
        let code = unwrap .code
        var seen, next: Array!{u32}
        next.add(from + 1)
        var at = 0_u64
        while at < next.count
        {
            let start = next[at]
            at += 1
            for ref block in code.blocks where start >= block.first and start < block.first + block.count
            {
                var isStopped: bool
                for i in start until block.first + block.count where not isStopped
                {
                    if i == goal or goal == NoValue and .readsWord(i, word)
                    {
                        return true
                    }

                    isStopped = .replaces(ref code.code[i], word)
                }

                if isStopped
                {
                    break
                }

                let ways = successorsOf(ref code.code[block.first + block.count - 1])
                for way in [ways.first, ways.second] where way != NoValue and not seen.contains(way)
                {
                    seen.add(way)
                    next.add(code.blocks[way].first)
                }

                break
            }
        }

        return false
    }

    // Returns whether the fields that a pointer was read from, in `origins`, leave their object to an instruction.
    private mtd areFree(at: u32)->bool
    {
        for origin in .origins
        {
            let word = .ownedWord(origin)
            if word.region == NoValue
            {
                continue
            }

            if .keepsWord(origin, at, ref word) and .keepsWord(at, NoValue, ref word) or .isReadTwice(origin, ref word)
            {
                return false
            }
        }

        return true
    }

    // Returns whether two reads of a field give the same object to an owner, or to a call that deletes it.
    private mtd isReadTwice(origin: u32, word: *const OwnedWord)->bool
    {
        let mine = #move .origins
        defer .origins = #move mine
        for ref event in .events where event.isDeleted
        {
            if .isSameObject(origin, word, event.place.base)
            {
                return true
            }
        }

        for ref item in .items where item.value != NoValue and .isGift(item)
        {
            if .isSameObject(origin, word, item.value)
            {
                return true
            }
        }

        return false
    }

    private mtd isSameObject(origin: u32, word: *const OwnedWord, value: IrValue)->bool
    {
        .origins.clear()
        discard .findOrigins(value, 0)
        for other in .origins where other != origin
        {
            let read = .ownedWord(other)
            if read.region != NoValue and
               read.offset == word.offset and
               .graph.regions[read.region].type == .graph.regions[word.region].type and
               (.keepsWord(origin, other, word) or .keepsWord(other, origin, ref read))
            {
                return true
            }
        }

        return false
    }

    // Returns whether a pointer goes to an owner. One that goes in an element can do it, by an address of this element.
    private mtd isGift(item: *const MemoryItem)->bool
    {
        if item.region == NoValue
        {
            return true
        }

        let types = ref .program!.types
        var ways: Array!{u32}
        ways.add(.graph.find(item.region))
        var k = 0_u64
        while k < ways.count
        {
            let region = ways[k]
            k += 1
            if .graph.regions[region].isOwner
            {
                return true
            }

            var at = .graph.regions[region].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                if link.kind != .Inside and link.kind != .Same
                {
                    continue
                }

                // A function that says less than what it shows gives a place of the whole object.
                let type = .graph.regions[next].type
                if .hasListOf(type, .types.targetOf(.graph.regions[region].type))
                {
                    return true
                }

                if TypeTable.isAddress(types.kindOf(types.plainOf(type))) and not ways.contains(next)
                {
                    ways.add(next)
                }
            }
        }

        return false
    }

    // Returns whether a value has a list that owns its objects, with pointers to a type.
    private mtd hasListOf(type, target: TypeId)->bool
    {
        let types = ref .program!.types
        let kind  = types.kindOf(types.plainOf(type))
        if kind != .Struct and kind != .Record or target == Native.Invalid
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for ref word in words where word.isList and types.plainOf(.types.targetOf(word.target)) == types.plainOf(target)
        {
            return true
        }

        return false
    }
}
