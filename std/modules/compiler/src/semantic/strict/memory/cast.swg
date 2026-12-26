#global internal
#global namespace Semantic

using Core

// What a cast finds in an `any`, or in the interface of an object.

// Holds what a cast found in a place whose type is not known yet.
struct CastPlace
{
    region: u32     // What it found
    place:  u32     // What the dynamic value shows
}

// Returns whether two types are the same, or two slices of the same elements: a cast can add `const` to them.
private func isSameValue(types: *const TypeTable, left, right: TypeId)->bool
{
    return left == right or
           types.kindOf(left) == .Slice and
           types.kindOf(right) == .Slice and
           types.plainOf(types.get(left).element) == types.plainOf(types.get(right).element)
}

impl MemoryChecker
{
    // Reads the call of a function that the compiler writes to find a value of a type: its result is an address in what the
    // dynamic value shows, or in what the pointer that is there shows.
    private mtd readCast(inst: *const IrInst, args: [..] const IrValue, info: *const FunctionInfo)
    {
        if args.count < 2 or inst.dst == NoValue or not .isAddress(args[0])
        {
            return
        }

        let types = ref .program!.types
        let goal  = types.plainOf(info.receiver)
        var place = .placeAt(args[0], 0, WholeSize)
        let type  = .graph.regions[.graph.find(place.region)].type
        place.type = place.first == 0 ? type : Native.Invalid
        if isSameValue(types, place.type, goal)
        {
            .bind(inst.dst, place.region, 0)
        }
        else
        {
            let region = .graph.add(.Zero, 0, goal)
            discard .show(region, goal, [place], true)
            if type == Native.Invalid
            {
                .casts.add({region, place.region})
            }

            .bind(inst.dst, region, 0)
        }

        if args.count > 2 and .isAddress(args[2])
        {
            // The cast to an interface writes its two words.
            .bindWord(.placeAt(args[2], 0, 8), .regionOf[inst.dst])
        }
    }

    // Reads the call that finds the struct that has a part. This part leads to it by the word that tells its type.
    private mtd readWhole(at: u32, inst: *const IrInst, args: [..] const IrValue)
    {
        if args.count != 4 or inst.dst == NoValue or not .isAddress(args[0])
        {
            return
        }

        let types = ref .program!.types
        let place = .placeAt(args[0], 0, WholeSize)
        let type  = .graph.regions[.graph.find(place.region)].type
        let goal  = .describedBy(at, args[3])
        var word  = NoValue
        if place.first != AnyOffset and
           types.kindOf(type) == .Struct and
           types.structOf(type).isDynamic
        {
            let start  = .graph.find(place.region)
            let offset = place.first + types.structOf(type).identity
            word = .graph.wordOf(start, offset)
            word = word != NoValue ? word : .graph.addWord(start, offset, {offset, 8, Native.Invalid, goal, .View})
        }

        let region = word != NoValue ? .graph.find(.graph.words[word].target) : .graph.add(.Zero, 0, goal)
        discard .show(region, goal, [place], true)
        .wholes.add(region)
        .bind(inst.dst, region, 0)
    }

    // Returns whether a place is in a whole struct that a cast found. A clause names it by its type, since the part does not have it.
    private mtd isInWhole(region: u32)->bool
    {
        for whole in .wholes where .graph.find(whole) == .graph.find(region)
        {
            return true
        }

        return false
    }

    // Returns the type that an argument of a call describes, or `Invalid`.
    private mtd const describedBy(at: u32, value: IrValue)->TypeId
    {
        const MaxDistance = 64_u32
        let code = ref .code!.code
        for i in Math.min(at, MaxDistance)
        {
            let inst = ref code[at - 1 - i]
            if inst.dst == value
            {
                let known = inst.op == .GlobalAddress ? .program!.infos.types.tryFind(inst.imm) : null
                return known ? cast #wrap (u32, known.value) : Native.Invalid
            }
        }

        return Native.Invalid
    }

    // Ties what a cast found to what the pointer that is there shows, once the places that a dynamic value of a call can be are known.
    private mtd tieCasts()
    {
        let places = ref .queue
        for i in .casts.count
        {
            places.clear()
            places.add(.graph.find(.casts[i].place))
            var next = 0_u64
            while next < places.count and not .graph.isOver()
            {
                let place = places[next]
                next += 1
                var at = .graph.regions[place].firstLink
                while at != NoValue
                {
                    let link  = .graph.links[at]
                    let other = .graph.find(link.region)
                    let type  = .graph.regions[other].type
                    at = link.next
                    .graph.steps += 1
                    if link.kind != .Inside
                    {
                        continue
                    }

                    if type == Native.Invalid
                    {
                        .graph.steps += places.count
                        if not Slice.contains(places.toSlice(), other)
                        {
                            places.add(other)
                        }
                    }
                    else if TypeTable.isAddress(.program!.types.kindOf(type))
                    {
                        .tieTargets(.casts[i].region, .graph.words[.graph.wordAt(other, 0, ref .types)].target)
                    }
                }
            }
        }
    }

    // Tells that the address at a place shows a region, without a store that the signature would have to say.
    private mtd bindWord(place: MemoryPlace, region: u32)
    {
        let word = .graph.wordAt(place.region, place.first, ref .types)
        if .graph.words[word].use != .None
        {
            .joinWord(word, place.region, region, 0)
        }
    }
}
