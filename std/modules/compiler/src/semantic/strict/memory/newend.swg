#global internal
#global namespace Semantic

using Core

// What the function had before it made an object is not a part of this object, as long as nothing was put in it: an end that the new object
// does leaves it.
//
// The regions cannot tell it. They stand for the objects of the whole function, and `.cache = copy` after `copy.clean()` puts the new object
// among what the old one owns.
impl MemoryChecker
{
    // Finds the events that a call does in an object that is still as the function made it.
    private mtd readNewEnds()
    {
        var isReady: bool
        for ref event in .events where event.kind == .Ends and event.place.base != NoValue and not event.isStorage
        {
            if event.place.base < .code!.paramCount
            {
                continue
            }

            if not isReady
            {
                .readLoops()
                .readLastWrites()
                isReady = true
            }

            event.madeAt = .madeBefore(event)
        }
    }

    // Finds the last instruction that writes each value, or zero for a parameter.
    private mtd readLastWrites()
    {
        reset(ref .flow.lastWrite, .regionOf.count, 0_u32)
        for ref inst, i in .code!.code where inst.dst < .flow.lastWrite.count
        {
            .flow.lastWrite[inst.dst] = cast(u32, i)
        }

        .graph.steps += .code.code.count / 4
    }

    // Returns the call that makes the object of an event, when nothing can have put something of the function in it since, or `NoValue`.
    private mtd madeBefore(event: *const MemoryEvent)->u32
    {
        .origins.clear()
        if not .findOrigins(event.place.base, 0) or .origins.count != 1
        {
            return NoValue
        }

        let code = unwrap .code
        let made = .origins[0]
        if made >= event.at or
           code.code[made].op != .Call or
           .codeSearch.loops[made] > made or
           .givenPlaces(made) != 0
        {
            return NoValue
        }

        // Out of a loop, all that runs between two instructions is between them.
        for i in made + 1 until event.at + 1
        {
            let inst = ref code.code[i]
            .graph.steps += 1
            switch inst.op
            {
            case .Call, .CallHost, .CallIndirect:
                if .givenPlaces(cast(u32, i)) > 1
                {
                    return NoValue
                }

            case .Store, .AtomicStore, .AtomicExchange, .AtomicCompare:
                if .isPlaceGiven(inst.b)
                {
                    return NoValue
                }

            case .MemCopy:
                return NoValue

            default:
                break
            }
        }

        return made
    }

    // Returns the number of addresses that a call receives, without the ones of constants.
    private mtd const givenPlaces(at: u32)->u64
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        var result: u64
        for value in rangeOf(ref code.arguments, inst.b, inst.imm)
        {
            result += .isPlaceGiven(value) ? 1_u64 : 0
        }

        return result
    }

    private mtd const isPlaceGiven(value: IrValue)->bool => .isAddress(value) and .graph.regions[.graph.find(.regionOf[value])].flags != .Fixed

    // Returns whether a value is older than the object in which the event ends something.
    private mtd const isOlder(event: *const MemoryEvent, holder: u32)->bool
    {
        return event.madeAt != NoValue and
               holder < .flow.firstWord and
               .writes[holder] <= 1 and
               .flow.lastWrite[.baseOf[holder]] < event.madeAt
    }
}
