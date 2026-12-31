#global #[Swag.StrictSafety]
#global internal

using Core

// Finds which variable a load or a store is in, for the passes that keep in values what the memory has.
struct PlaceFinder
{
    homes: Array!{u32}     // Only instruction that writes each value, or `NoValue`
}

enum PlaceObject: u8
{
    Unknown
    Slot         // The variable of the stack `number`
    Variable     // The one of the module `number`
}

struct MemoryPlace
{
    object:  PlaceObject
    isFixed: bool     // At `offset`, or somewhere in the object
    isAbove: bool     // Never before `offset`, for a place that is not fixed
    number:  u32
    base:    u32     // Value of the address of the object
    offset:  u64
}

impl MemoryPlace
{
    // Tells whether two places that are fixed start at the same byte.
    mtd const isAt(other: *const MemoryPlace)->bool => .object == other.object and .number == other.number and .offset == other.offset
}

// `value * scale`, a part of an address.
private struct AddressTerm
{
    value: u32
    scale: u64
}

private struct AddressSum
{
    terms:  [6] AddressTerm
    count:  u32
    offset: u64
}

impl PlaceFinder
{
    mtd prepare(function: *IrFunction)
        where ends .homes
    {
        reset(ref .homes, function.values.count, NoValue)
        for ref inst, at in function.code where writesValue(inst)
        {
            .homes[inst.dst] = .homes[inst.dst] == NoValue ? cast(u32, at) : NoValue - 1
        }

        for i in function.values.count where .homes[i] == NoValue - 1 or i < function.paramCount
        {
            .homes[i] = NoValue
        }
    }

    // Finds the object of a load or a store, and its place when the address does not change.
    //
    // What a program adds to the address of a variable stays in this variable, as [[Compiler.placeData]] can put any
    // other one next to it. Only the address tells which one it is, and never the offset: [[Compiler.KeptCode]] can
    // give the result to a program where the variable has another size. The start of the data can stand for all of
    // them, once [[Compiler.LoadForwarder]] has worked.
    mtd placeOf(function: *IrFunction, places: [..] const KeptPlace, inst: *const IrInst)->MemoryPlace
    {
        const MaxSteps = 6
        var result: MemoryPlace
        var value   = inst.a
        var offset  = inst.imm
        var isFixed = true
        var isAbove = true
        for _ in MaxSteps
        {
            let home = .homes[value]
            if home == NoValue
            {
                return result
            }

            let def = ref function.code[home]
            if def.op == .SlotAddress
            {
                result.object = .Slot
                result.number = def.a
            }
            else if def.op == .GlobalAddress
            {
                result.number = KeptCode.findPlace(places, def.imm)
                if result.number == NoValue or def.a == WholeData or def.imm == 0
                {
                    return result
                }

                result.object = .Variable
            }

            if result.object != .Unknown
            {
                result.isFixed = isFixed
                result.isAbove = isAbove
                result.base    = value
                result.offset  = offset + #wrap def.imm
                return result
            }

            if def.op != .Add
            {
                return result
            }

            // The address is the first operand, or the only one that comes from an object.
            let other = .homes[def.b]
            if other != NoValue and function.code[other].op == .Const
            {
                offset = offset + #wrap function.code[other].imm
                value  = def.a
                continue
            }

            isFixed = false
            value   = .isObject(function, def.b) ? def.b : def.a
            isAbove = isAbove and .isPositive(function, value == def.a ? def.b : def.a, ref offset)
        }

        return result
    }

    // Finds how many bytes separate the place of `from` from the one of `into`, two loads or stores of the block that starts with
    // instruction `first`. Tells whether it is known.
    //
    // ```text
    // [x + i * 4]        [x + ((i * 2 + 1) << 1)]        2 bytes
    // ```
    //
    // A value that changes in the block, before instruction `last`, is not the same for both.
    mtd findDistance(function: *IrFunction, from, into: *const IrInst, first, last: u32, bytes: *u64)->bool
    {
        var sum: AddressSum
        if not .addTerms(function, ref sum, into.a, 1, first, 0) or
           not .addTerms(function, ref sum, from.a, 0 - #wrap 1_u64, first, 0)
        {
            return false
        }

        for term in sum.terms[until sum.count]
        {
            if term.scale != 0
            {
                return false
            }

            if .homes[term.value] != NoValue
            {
                continue
            }

            for at in first until last where function.code[at].dst == term.value
            {
                return false
            }
        }

        deref bytes = (sum.offset + #wrap into.imm) - #wrap from.imm
        return true
    }

    // A read moved before a check must fit even when that check fails.
    // Express its address in bytes as global + offset + stride * counter.
    mtd staysInside(function: *IrFunction, places: [..] const KeptPlace, load: *const IrInst, first, counter: u32, count: u64)->bool
    {
        var sum: AddressSum
        if not .addTerms(function, ref sum, load.a, 1, first, 0)
        {
            return false
        }

        var stride = 0_u64
        var size   = 0_u64
        for term in sum.terms[until sum.count]
        {
            if term.value == counter
            {
                stride = term.scale
                continue
            }

            let at = .homes[term.value]
            if size or term.scale != 1 or at == NoValue
            {
                return false
            }

            let base  = function.code[at]
            let index = KeptCode.objectAt(places, ref base, 1)
            if index == NoValue
            {
                return false
            }

            size = places[index].size
        }

        let start = sum.offset + #wrap load.imm
        let width = sizeOf(load.type)
        return start < size and
               width <= size - start and
               (stride == 0 or count - 1 <= (size - start - width) / stride)
    }

    // Adds `value * scale` to `sum`, and tells whether there is a place for its terms.
    mtd addTerms(function: *IrFunction, sum: *AddressSum, value: u32, scale: u64, first, depth: u32)->bool
    {
        const MaxDepth = 8_u32

        let home = .homes[value]
        let def  = home != NoValue ? ref function.code[home] : null
        if def and def.op == .Const
        {
            sum.offset = sum.offset + #wrap def.imm * #wrap scale
            return true
        }

        // What another block computes can come from older values.
        if def and home >= first and def.type == .I64 and depth < MaxDepth
        {
            if def.op == .Add
            {
                return .addTerms(function, sum, def.a, scale, first, depth + 1) and
                       .addTerms(function, sum, def.b, scale, first, depth + 1)
            }

            let count = def.op == .Shl or def.op == .Mul ? .homes[def.b] : NoValue
            if count != NoValue and function.code[count].op == .Const
            {
                let number = function.code[count].imm
                let factor = def.op == .Mul ? number : 1_u64 << cast(u32, number & 63)
                return .addTerms(function, sum, def.a, scale * #wrap factor, first, depth + 1)
            }
        }

        for ref term in sum.terms[until sum.count] where term.value == value
        {
            term.scale = term.scale + #wrap scale
            return true
        }

        if sum.count == sum.terms.count
        {
            return false
        }

        sum.terms[sum.count] = AddressTerm{value, scale}
        sum.count += 1
        return true
    }

    // Tells whether `value` is a constant, which it adds to `offset`, and a number of 32 bits without a sign, or a
    // multiple of it.
    mtd isPositive(function: *IrFunction, value: u32, offset: *u64)->bool
    {
        const MaxScale = 24_u64
        let home = .homes[value]
        if home == NoValue
        {
            return false
        }

        var def = ref function.code[home]
        if def.op == .Add and
           .homes[def.b] != NoValue and
           function.code[.homes[def.b]].op == .Const and
           .homes[def.a] != NoValue
        {
            deref offset = deref offset + #wrap function.code[.homes[def.b]].imm
            def = ref function.code[.homes[def.a]]
        }

        if def.op == .Shl
        {
            let count = .homes[def.b]
            let base  = .homes[def.a]
            if count == NoValue or
               base == NoValue or
               function.code[count].op != .Const or
               function.code[count].imm > MaxScale
            {
                return false
            }

            def = ref function.code[base]
        }

        return def.op == .ExtendU
    }

    // Tells whether `value` is the address of a variable.
    mtd isObject(function: *IrFunction, value: u32)->bool
    {
        let home = .homes[value]
        return home != NoValue and (function.code[home].op == .SlotAddress or function.code[home].op == .GlobalAddress)
    }
}

// Tells whether two accesses are known to have no byte in common.
//
// ```text
// cards[2] = a             cards + 2
// cards[3 + i] = b         cards + 3 + i, and `i` has no sign
// ```
func areApart(a: *const MemoryPlace, sizeA: u64, b: *const MemoryPlace, sizeB: u64)->bool
{
    if a.object == .Unknown or b.object == .Unknown
    {
        return false
    }

    if a.object != b.object or a.number != b.number
    {
        return true
    }

    if a.isFixed and b.isFixed
    {
        return areFar(a.offset, sizeA, b.offset, sizeB)
    }

    return a.isFixed and b.isAbove and isPast(b.offset, a.offset, sizeA) or b.isFixed and a.isAbove and isPast(a.offset, b.offset, sizeB)
}

// Tells whether `place` comes after the `size` bytes at `offset`, in the same variable.
private func isPast(place, offset, size: u64)->bool => cast #bit(s64, place - #wrap offset) >= cast(s64, size)

// Tells whether two ranges of bytes have none in common.
func areFar(a: u64, sizeA: u64, b: u64, sizeB: u64)->bool => b - #wrap a >= sizeA and a - #wrap b >= sizeB
