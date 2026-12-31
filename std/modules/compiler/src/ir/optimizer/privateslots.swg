#global #[Swag.StrictSafety]
#global internal

using Core

// Finds the stack variables that only the function can reach, but for the calls that receive their address.
//
// Such a call does not keep the address, so that what the program writes elsewhere leaves the variable as it is, and
// nothing reads it once the function returns.
struct PrivateSlots
{
    roots:     Array!{u32}      // Slot that each value is an address in, or `NoValue`
    isPrivate: Array!{bool}     // For each slot
    isRead:    Array!{bool}     // For each slot, when something can read it
    hasAny:    bool             // There is one

    private left: u64     // Number of them
}

// Tells what a function that is being optimized knows of the ones that it calls.
struct CalleeUses
{
    #[Swag.View]
    uses:  maybe *const ParameterUses
    #[Swag.View]
    links: maybe *const CallOrder
    cycle: u32
}

impl CalleeUses
{
    // Tells what a call does with the address that it gives as argument `index`.
    //
    // The functions of the same cycle may be finished or not, which must not change the code.
    mtd const ofArgument(inst: *const IrInst, index: u64)->struct {isKept, isRead, isWritten: bool}
    {
        if not .uses or inst.op != .Call or .links!.cycleOf[inst.a] == .cycle
        {
            return {true, true, true}
        }

        return .uses.ofArgument(inst, index)
    }
}

impl PrivateSlots
{
    // `definitions` describes the values of `function`, whose blocks `graph` holds.
    mtd find(function: *IrFunction, graph: *const FlowGraph, definitions: *const Definitions, callees: *const CalleeUses)
        where ends .isPrivate
        where ends .isRead
        where ends .roots
    {
        .hasAny = false
        .isPrivate.clear()
        .roots.clear()
        if function.slots.isEmpty()
        {
            return
        }

        reset(ref .roots, function.values.count, NoValue)
        reset(ref .isPrivate, function.slots.count, true)
        reset(ref .isRead, function.slots.count, false)
        .left = function.slots.count
        for ref slot, i in function.slots where slot.isShown
        {
            .lose(cast(u32, i))
        }

        // A value that is written once comes before what reads it in this order. The rest of the function says nothing
        // more once no variable is left.
        for index in graph.order where .left != 0
        {
            let block = function.blocks[index]
            for at in block.first until block.first + block.count
            {
                .visit(function, ref function.code[at], definitions, callees)
            }
        }

        .hasAny = .left != 0
    }

    // Returns the slot that only the function can reach and that `value` is an address in, or `NoValue`.
    #[Swag.Inline]
    mtd const of(value: u32)->u32
    {
        let root = value < .roots.count ? .roots[value] : NoValue
        return root != NoValue and .isPrivate[root] ? root : NoValue
    }

    // Tells whether slot `root`, or `NoValue`, is one that only the function can reach.
    #[Swag.Inline]
    mtd const holds(root: u32)->bool => root < .isPrivate.count and .isPrivate[root]

    // Tells whether nothing can find what is written at `value`.
    #[Swag.Inline]
    mtd const isUseless(value: u32)->bool => .of(value) != NoValue and not .isRead[.roots[value]]
}

private impl PrivateSlots
{
    // Notes that something else can reach slot `root`.
    mtd lose(root: u32)
    {
        if .isPrivate[root]
        {
            .isPrivate[root] = false
            .left -= 1
        }
    }

    mtd visit(function: *IrFunction, inst: *IrInst, definitions: *const Definitions, callees: *const CalleeUses)
    {
        switch inst.op
        {
        case .SlotAddress:
            if definitions.isVariable[inst.dst]
            {
                .lose(inst.a)
            }
            else
            {
                .roots[inst.dst] = inst.a
            }

        case .Copy:
            .follow(inst, .roots[inst.a], definitions)

        case .Add:
            let a = .roots[inst.a]
            let b = .roots[inst.b]
            if a != NoValue and b != NoValue
            {
                .expose(inst.a)
                .expose(inst.b)
            }
            else
            {
                .follow(inst, a != NoValue ? a : b, definitions)
            }

        case .Sub:
            .expose(inst.b)
            .follow(inst, .roots[inst.a], definitions)

        case .Load:
            .read(inst.a)

        case .MemZero:
            break

        case .MemCopy:
            .read(inst.b)

        case .Store:
            .expose(inst.b)

        case .MemEqual:
            .read(inst.a)
            .read(inst.b)
            .expose(cast(u32, inst.imm))

        case .Call:
            for value, i in function.argumentsOf(inst) where .roots[value] != NoValue
            {
                let use = callees.ofArgument(inst, i)
                if use.isKept
                {
                    .expose(value)
                }
                else if use.isRead
                {
                    .read(value)
                }
            }

        default:
            if not (traitsOf(inst.op) & .Compares)
            {
                visitReads(function, inst)
                {
                    .expose(deref operand)
                }
            }
        }
    }

    // An address that several paths give is not followed.
    mtd follow(inst: *const IrInst, root: u32, definitions: *const Definitions)
    {
        if root == NoValue
        {
            return
        }

        if definitions.isVariable[inst.dst]
        {
            .lose(root)
        }
        else
        {
            .roots[inst.dst] = root
        }
    }

    mtd read(address: u32)
    {
        if .roots[address] != NoValue
        {
            .isRead[.roots[address]] = true
        }
    }

    mtd expose(value: u32)
    {
        if value < .roots.count and .roots[value] != NoValue
        {
            .lose(.roots[value])
        }
    }
}
