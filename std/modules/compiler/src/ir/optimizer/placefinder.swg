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
        for MaxSteps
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
