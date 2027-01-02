#global #[Swag.StrictSafety]
#global internal

using Core

// Tells how the code that a shader runs reads a value. An instruction whose value has no form is not written.
#[Swag.EnumFlags]
enum ValueForm: u8
{
    Whole     // As its type says
    Low       // The low 32 bits of an integer of 64 bits
    Place     // As a part of an address: what it adds up is known, see [[Compiler.SpirvPlace]]
    Mask      // As one truth value for each lane, rather than as lanes whose bits are all the same
}

// Tells whether the invocations of a dispatch or of a draw have the same value.
enum Sameness: u8
{
    Varies
    Likely     // A variable, or a number of a memory that another invocation can write meanwhile
    Always
}

// Finds the forms of the values of a function.
//
// The IR counts addresses in 64 bits, which a device rarely has and never does fast. Starting from what the program
// writes, most of these integers are only read as an index or as an address, and 32 bits are enough.
struct ValueNeeds
{
    forms:     Array!{ValueForm}
    isBoolean: Array!{bool}     // Values of 8 bits that are always 0 or 1
    sameness:  Array!{Sameness}
    slots:     Array!{bool}     // Stack variables that are read or written

    private
    {
        reads:       Array!{u32}     // Number of times that the code reads each value
        #[Swag.View]
        function:    maybe *IrFunction
        #[Swag.View]
        definitions: maybe *Definitions
        hasChanged:  bool
    }
}

impl ValueNeeds
{
    mtd build(module: *const IrModule, shader: *const IrShader, function: *IrFunction, definitions: *Definitions)
        where .function keeps function
        where .definitions keeps definitions
        where ends .forms
        where ends .slots
        where ends .isBoolean
        where ends .sameness
        where ends .reads
    {
        .function    = function
        .definitions = definitions
        reset(ref .forms, function.values.count, cast(ValueForm, 0))
        reset(ref .slots, function.slots.count, false)
        .findBooleans()
        .compareInvocations(module, shader)
        countReads(function, ref .reads)

        .hasChanged = true
        while .hasChanged
        {
            .hasChanged = false
            var i = function.blocks.count
            while i != 0
            {
                i -= 1
                let block = function.blocks[i]
                var at    = block.first + block.count
                while at != block.first
                {
                    at -= 1
                    .visit(ref function.code[at])
                }
            }
        }
    }

    // Returns the only instruction that writes `value`, or null for a parameter and for a variable.
    mtd definitionOf(value: u32)->maybe *IrInst
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue ? null : ref .function!.code[at]
    }

    // Tells whether `value` only holds truth values, one for each lane.
    mtd isMask(value: u32, depth = 0_u32)->bool
    {
        let inst = .definitionOf(value)
        if not inst or depth > 8 or not hasLanes(inst.type)
        {
            return false
        }

        if inst.op == .Const
        {
            return cast(u32, inst.imm) == 0 or cast(u32, inst.imm) == Swag.U32.Max
        }

        if inst.op != .Each
        {
            return false
        }

        let op = eachOpOf(inst.detail)
        return traitsOf(op) & .Compares or
               op == .Not and
               .isMask(inst.a, depth + 1) or
               (op == .And or op == .Or or op == .Xor) and
               .isMask(inst.a, depth + 1) and
               .isMask(inst.b, depth + 1)
    }

    // Finds the lane that lane `lane` of `value` is a copy of, behind the operations that only move lanes.
    //
    // It stops at a variable, which can have changed since.
    mtd sourceOf(value, lane: u32)->struct {value: u32, lane: u32}
    {
        var at    = value
        var index = lane
        for
        {
            let inst = .definitionOf(at)
            if not inst or inst.op != .Insert and inst.op != .Shuffle and inst.op != .Spread
            {
                return {at, index}
            }

            let next = .laneIn(inst, index)
            if .definitions!.isVariable[next.value]
            {
                return {at, index}
            }

            at    = next.value
            index = next.lane
        }
    }

    // Returns the vector and the number that a product on lanes multiplies, or `NoValue` as the number when both sides are
    // vectors.
    mtd factorOf(inst: *const IrInst)->struct {vector: u32, lane: u32}
    {
        for sides in [[inst.a, inst.b], [inst.b, inst.a]]
        {
            let factor = .definitionOf(sides[1])
            if factor and factor.op == .Spread and not .definitions!.isVariable[factor.a]
            {
                return {sides[0], factor.a}
            }
        }

        return {inst.a, NoValue}
    }

    // Returns the product to write in one operation with the sum that `inst` makes, or null.
    //
    // It is each product of a sum that starts with something else, when nothing else reads it: a driver moves this start
    // to the end, where it costs an operation of its own. The driver finds the others, and knows better which one of two
    // products to take. It only misses the ones that read three numbers that all the invocations share.
    mtd productIn(inst: *const IrInst)->maybe *IrInst
    {
        let product = .addedProduct(inst)
        var added   = product
        var sum     = inst
        while added
        {
            let rest = .definitionOf(added.dst == sum.b ? sum.a : sum.b)
            if not rest
            {
                return product
            }

            if laneOpOf(rest) == .MulF
            {
                return .sameness[inst.dst] == .Varies ? null : product
            }

            sum   = rest
            added = .addedProduct(sum)
        }

        return product
    }

    // Returns the product that a sum adds and that nothing else reads, or null.
    //
    // The driver fuses a difference as well, and the order it finds costs less than one more operation to negate a factor.
    mtd addedProduct(inst: *const IrInst)->maybe *IrInst
    {
        if laneOpOf(inst) != .AddF or isRounded(inst)
        {
            return null
        }

        for value in [inst.b, inst.a]
        {
            let product    = .definitionOf(value)
            let isVariable = ref .definitions!.isVariable

            // An operation on lanes reads its first operand again as the third one, when it has no other.
            if product and
               .reads[value] == (inst.op == .Each and value == inst.a ? 2_u32 : 1) and
               laneOpOf(product) == .MulF and
               not isRounded(product) and
               not isVariable[product.a] and
               not isVariable[product.b]
            {
                return product
            }
        }

        return null
    }

    // Returns which lane of its operands lane `lane` of an insertion, of a shuffle or of a filled vector is.
    mtd laneIn(inst: *const IrInst, lane: u32)->struct {value: u32, lane: u32}
    {
        if inst.op == .Insert
        {
            return inst.detail == lane ? {inst.b, 0_u32} : {inst.a, lane}
        }

        if inst.op == .Spread
        {
            return {inst.a, 0_u32}
        }

        let place = shuffledLane(inst.detail, lane)
        let count = laneCount(.function!.values[inst.a])
        return place < count ? {inst.a, place} : {inst.b, place - count}
    }
}

private impl ValueNeeds
{
    // Finds the values that do not depend on the invocation.
    mtd compareInvocations(module: *const IrModule, shader: *const IrShader)
    {
        // Each value starts as the same everywhere, and stays so when nothing that makes it differs.
        let function = unwrap .function
        reset(ref .sameness, function.values.count, Sameness.Always)
        for i in function.paramCount where shader.parameters[i].memory > .Specialization
        {
            if shader.parameters[i].memory == .Payload and shader.stage == .Mesh
            {
                // The whole workgroup gets the same one.
                continue
            }

            .sameness[i] = .Varies
        }

        .hasChanged = true
        while .hasChanged
        {
            .hasChanged = false
            for ref inst in function.code where writesValue(inst)
            {
                var same = .samenessOf(module, inst)
                visitReads(function, inst)
                {
                    let other = .sameness[deref operand]
                    same = other < same ? other : same
                }

                if same < .sameness[inst.dst]
                {
                    .sameness[inst.dst] = same
                    .hasChanged         = true
                }
            }
        }
    }

    // Returns the same for an instruction whose operands do not depend on the invocation.
    mtd samenessOf(module: *const IrModule, inst: *const IrInst)->Sameness
    {
        // The choices that lead to each write can differ.
        if .definitions!.isVariable[inst.dst]
        {
            return .Likely
        }

        switch inst.op
        {
        case .ResourceAddress:
            let kind = module.device.resources[inst.detail].kind
            return kind == .Workgroup ? .Varies : kind == .Buffer or kind == .CoherentBuffer or kind == .Image ? .Likely : .Always

        case .Compute:
            let call = deviceCallOf(inst.detail)
            return call < FirstDeviceInput or call == .WorkgroupId or call == .WorkgroupCount ? .Always : .Varies

        case .Load:
            return .Always

        default:
            return traitsOf(inst.op) & (.Effect | .LoadsMemory) or inst.op == .SlotAddress ? .Varies : .Always
        }
    }

    mtd findBooleans()
    {
        let function = unwrap .function
        reset(ref .isBoolean, function.values.count, false)
        for type, i in function.values
        {
            .isBoolean[i] = type == .I8 and i >= function.paramCount
        }

        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for ref inst in function.code where writesValue(inst) and .isBoolean[inst.dst] and not .givesBoolean(inst)
            {
                .isBoolean[inst.dst] = false
                hasChanged = true
            }
        }
    }

    mtd givesBoolean(inst: *const IrInst)->bool
    {
        switch inst.op
        {
        case .Const:   return inst.imm <= 1
        case .Copy:    return .isBoolean[inst.a]
        case .And, .Or, .Xor, .Select: return .isBoolean[inst.a] and .isBoolean[inst.b]
        case .Compute: return true
        case .Device:  return followsRay(deviceCallOf(inst.detail))
        default:       return (traitsOf(inst.op) & .Compares) != 0
        }
    }

    mtd ask(value: u32, wanted: ValueForm)
    {
        let form: ValueForm = wanted == .Mask and not .isMask(value) ? .Whole : wanted
        if .forms[value] & form != form
        {
            .forms[value] |= form
            .hasChanged   = true
        }
    }

    // Asks for the low bits of an integer.
    mtd askLow(value: u32) { .ask(value, .function!.values[value] == .I64 ? .Low : .Whole) }

    // Asks for the operands of an instruction, given how its own value is read.
    mtd visit(inst: *IrInst)
    {
        let function = unwrap .function
        switch inst.op
        {
        case .Nop, .Jump, .Trap, .Prefetch, .Breakpoint:
            return

        case .Return:
            if inst.type != .Void
            {
                .ask(inst.a, .Whole)
            }

            return

        case .Branch:
            .ask(inst.dst, .Whole)
            return

        case .Store:
            .askPlace(inst.a)
            .ask(inst.b, .Whole)
            return

        case .MemCopy:
            .askPlace(inst.a)
            .askPlace(inst.b)
            return

        case .MemZero:
            .askPlace(inst.a)
            return

        case .Device:
            for i in inst.imm
            {
                // The memory comes first, then numbers.
                let argument = function.arguments[inst.b + i]
                if i == 0
                {
                    .askArgument(argument, .Whole)
                }
                else
                {
                    .ask(argument, .Whole)
                }
            }

            return

        default:
            break
        }

        if inst.dst == NoValue or .forms[inst.dst] == 0
        {
            return
        }

        let product = .productIn(inst)
        if product
        {
            .ask(product.dst == inst.b ? inst.a : inst.b, .Whole)
            .askFactors(product)
            return
        }

        let form = .forms[inst.dst]
        if function.values[inst.dst] == .I64
        {
            .visitWide(inst, form)
            return
        }

        switch inst.op
        {
        case .Load:
            .askPlace(inst.a)

        case .Truncate:
            .askLow(inst.a)

        case .Extract:
            let source = .sourceOf(inst.a, inst.detail)
            .ask(source.value, .Whole)

        case .Insert, .Shuffle:
            for i in laneCount(inst.type)
            {
                let next   = .laneIn(inst, i)
                let source = .sourceOf(next.value, next.lane)
                .ask(source.value, .Whole)
            }

        case .Each:
            .visitEach(inst, form)

        case .Compute:
            let call = deviceCallOf(inst.detail)
            for i in inst.imm
            {
                .askArgument(function.arguments[inst.b + i], call == .Any or call == .All ? .Mask : .Whole)
            }

        default:
            visitReads(function, inst)
            {
                .ask(deref operand, .Whole)
            }
        }
    }

    // Does the same for an instruction that gives 64 bits.
    mtd visitWide(inst: *IrInst, form: ValueForm)
    {
        if form & .Place and .definitionOf(inst.dst)
        {
            .askTerms(inst)
        }

        if form & .Whole
        {
            if inst.op == .Load
            {
                .askPlace(inst.a)
                return
            }

            visitReads(unwrap .function, inst)
            {
                .ask(deref operand, .Whole)
            }
        }
        else if form & .Low or form & .Place and not .definitionOf(inst.dst)
        {
            switch inst.op
            {
            case .Copy, .Neg, .Not:
                .askLow(inst.a)

            case .Add, .Sub, .Mul, .And, .Or, .Xor:
                .askLow(inst.a)
                .askLow(inst.b)

            case .Select:
                .askLow(inst.a)
                .askLow(inst.b)
                .ask(cast(u32, inst.imm), .Whole)

            case .Shl where .isSmall(inst.b):
                .askLow(inst.a)
                .askLow(inst.b)

            case .ExtendS, .ExtendU:
                .ask(inst.a, .Whole)

            case .Const:
                break

            default:

                // The other bits change these ones.
                .ask(inst.dst, .Whole)
            }
        }
    }

    // Tells whether an amount of bits is known to leave some of the low 32 bits.
    mtd isSmall(value: u32)->bool
    {
        let inst = .definitionOf(value)
        if not inst
        {
            return false
        }

        switch inst.op
        {
        case .Const:   return inst.imm < 32
        case .And:     return .isSmall(inst.a) or .isSmall(inst.b)
        case .ExtendU: return .isSmall(inst.a)
        default:       return false
        }
    }

    // Asks for what an address is the sum of.
    mtd askTerms(inst: *IrInst)
    {
        switch inst.op
        {
        case .Add, .Sub:
            .askPlace(inst.a)
            .askPlace(inst.b)

        case .Mul, .Shl:
            .askPlace(inst.a)
            if .isConstant(inst.b)
            {
                return
            }

            .askLow(inst.dst)

        case .ExtendU, .ExtendS, .ResourceAddress:
            .ask(inst.a, .Whole)

        case .SlotAddress:
            .slots[inst.a] = true

        case .Const, .GlobalAddress:
            break

        default:
            .askLow(inst.dst)
        }
    }

    mtd isConstant(value: u32)->bool
    {
        let inst = .definitionOf(value)
        return inst and inst.op == .Const
    }

    mtd askPlace(value: u32) { .ask(value, .definitions!.isVariable[value] ? .Low : .Place) }

    // Asks for an argument of a function of the device that is an address, or a number of 32 bits.
    mtd askArgument(value: u32, form: ValueForm)
    {
        if .function!.values[value] == .I64
        {
            .askPlace(value)
        }
        else
        {
            .ask(value, form)
        }
    }

    mtd visitEach(inst: *IrInst, form: ValueForm)
    {
        let op = eachOpOf(inst.detail)
        if op == .Select
        {
            .ask(inst.a, .Whole)
            .ask(inst.b, .Whole)
            .ask(cast(u32, inst.imm), .Mask)
            return
        }

        if op == .MulF
        {
            .askFactors(inst)
            return
        }

        // Truth values are combined as they are, when every operand has some.
        let isMask = not (form & .Whole) and .isMask(inst.dst) and not (traitsOf(op) & .Compares)
        visitReads(unwrap .function, inst)
        {
            .ask(deref operand, isMask ? .Mask : .Whole)
        }
    }

    // Asks for what a product multiplies.
    mtd askFactors(product: *const IrInst)
    {
        let sides = product.op == .Each ? .factorOf(product) : {product.a, NoValue}
        .ask(sides.vector, .Whole)
        .ask(sides.lane != NoValue ? sides.lane : product.b, .Whole)
    }
}
