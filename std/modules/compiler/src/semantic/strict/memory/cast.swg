#global internal
#global namespace Semantic

using Core

// What a cast finds in an `any`, or in the interface of an object.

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
        if place.type == goal
        {
            .bind(inst.dst, place.region, 0)
        }
        else
        {
            let region = .graph.add(.Zero, 0, goal)
            discard .show(region, goal, [place], true)
            .bind(inst.dst, region, 0)
        }

        if args.count > 2 and .isAddress(args[2])
        {
            // The cast to an interface writes its two words.
            .bindWord(.placeAt(args[2], 0, 8), .regionOf[inst.dst])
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
