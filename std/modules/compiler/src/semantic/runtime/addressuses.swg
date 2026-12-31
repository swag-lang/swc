#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Tells what the functions of a module do with the addresses that they receive, and from this what the calls of a
// function do with its stack variables.
//
// An address escapes when it can still be known once the call returns, or to a function that is not known: it is
// stored, returned, or computed into something that no longer tells where it leads. What happens to it is the same for
// every caller, so each parameter is judged once.
struct AddressUses
{
    // What is known of the stack variables of the last function given to `readSlots`, by number.
    slotEscapes: Array!{bool}

    private
    {
        checks:  [4] u32          // Functions that note a value or a write for the runtime, and keep no address
        first:   Array!{u32}      // For each function, the place of its first parameter in the next ones
        escapes: Array!{bool}     // The address can be known after the call, by function and parameter
        writes:  Array!{bool}     // The function, or one that it calls, can write there. It is set when `escapes` is
        links:   Array!{Link}
        base:    u32 = NoValue     // First parameter of the function being read, or `NoValue` to read its stack variables
    }
}

// The parameter `giver` is given as it is to the parameter `taker` of another function.
private struct Link
{
    giver, taker: u32
}

impl AddressUses
{
    // Reads all the functions. `isMissing` tells those about which nothing is known.
    mtd build(functions: [..] IrFunction, sources: [..] const AddressRoots, isMissing: [..] const bool, checks: [4] u32)
    {
        .checks = checks
        .first.reserve(functions.count + 1)
        var count = 0_u32
        for ref code in functions
        {
            .first.add(count)
            count += code.paramCount
        }

        .first.add(count)
        .escapes.resize(count)
        .writes.resize(count)
        for ref code, i in functions
        {
            .base = .first[i]
            if isMissing[i]
            {
                for param in code.paramCount
                {
                    .note(ParamRoots + param, true, true)
                }

                continue
            }

            for ref inst in code.code
            {
                .read(code, ref sources[i], inst)
            }
        }

        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for link in .links
            {
                if .writes[link.taker] and not .writes[link.giver] or .escapes[link.taker] and not .escapes[link.giver]
                {
                    .writes[link.giver]  = true
                    .escapes[link.giver] = .escapes[link.giver] or .escapes[link.taker]
                    hasChanged = true
                }
            }
        }

        .links.free()
        .base = NoValue
    }

    // Finds which stack variables of a function have an address that escapes.
    mtd readSlots(code: *IrFunction, roots: *const AddressRoots)
        where ends .slotEscapes
    {
        .slotEscapes.clear()
        .slotEscapes.resize(code.slots.count)
        for ref inst in code.code
        {
            .read(code, roots, inst)
        }
    }

    // Returns whether an instruction can write in the stack variable `slot`, whose address does not escape.
    mtd const writesSlot(code: *const IrFunction, roots: *const AddressRoots, inst: IrInst, slot: u32)->bool
    {
        if writesMemory(inst.op)
        {
            return roots.slotOf(inst.a) == slot
        }

        if inst.op != .Call or Slice.contains(.checks, inst.a)
        {
            return false
        }

        for i in cast(u32, inst.imm)
        {
            if roots.slotOf(code.arguments[inst.b + i]) == slot and .writes[.first[inst.a] + i]
            {
                return true
            }
        }

        return false
    }

    // Returns the number of a parameter among those of all the functions.
    mtd const indexOf(function, param: u32)->u32 => .first[function] + param

    // Returns how many parameters the functions have.
    mtd const paramCount()->u64 => .writes.count

    // Notes what happens to the variable or to the parameter that `root` stands for, when it is of the kind being read.
    private mtd note(root: u32, isWriting, isEscaping: bool)
    {
        if .base == NoValue
        {
            if root < ParamRoots and isEscaping
            {
                .slotEscapes[root] = true
            }
        }
        else if root >= ParamRoots and root < AnyRoot
        {
            let param = .base + (root - ParamRoots)
            .writes[param]  = .writes[param] or isWriting
            .escapes[param] = .escapes[param] or isEscaping
        }
    }

    private mtd read(code: *IrFunction, roots: *const AddressRoots, inst: IrInst)
    {
        switch inst.op
        {
        case .Load, .AtomicLoad, .Prefetch, .MemEqual, .Eq, .Ne:

            // The address itself goes nowhere.
            break

        case .SlotAddress:
            if roots.rootOf(inst.dst) != inst.a
            {
                .note(inst.a, true, true)
            }

        case .Copy, .Add, .Sub, .And, .Select:

            // The result is still known to be in the same place, or nothing follows it.
            let root = roots.rootOf(inst.dst)
            if roots.rootOf(inst.a) != root
            {
                .note(roots.rootOf(inst.a), true, true)
            }

            if inst.op != .Copy and roots.rootOf(inst.b) != root
            {
                .note(roots.rootOf(inst.b), true, true)
            }

        case .MemCopy, .MemZero, .Vector:

            // The other operands are the addresses of what is read.
            .note(roots.rootOf(inst.a), true, false)

        case .Store where roots.slotOf(inst.a) != NoValue and code.slots[roots.slotOf(inst.a)].isCopy:

            // Only a debugger reads it.
            break

        case .Call:
            if Slice.contains(.checks, inst.a)
            {
                break
            }

            for i in cast(u32, inst.imm)
            {
                let root  = roots.rootOf(code.arguments[inst.b + i])
                let taker = .first[inst.a] + i
                if .base == NoValue
                {
                    .note(root, .writes[taker], .escapes[taker])
                }
                else if root >= ParamRoots and root < AnyRoot
                {
                    .links.add({.base + (root - ParamRoots), taker})
                }
            }

        default:
            let isWriting = writesMemory(inst.op)
            if isWriting
            {
                .note(roots.rootOf(inst.a), true, false)
            }

            var copy = inst
            visitReads(code, ref copy)
            {
                if not isWriting or operand != ref copy.a
                {
                    .note(roots.rootOf(deref operand), true, true)
                }
            }
        }
    }
}
