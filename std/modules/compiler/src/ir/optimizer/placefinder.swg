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
        }

        return result
    }

    // Tells whether `value` is the address of a variable.
    mtd isObject(function: *IrFunction, value: u32)->bool
    {
        let home = .homes[value]
        return home != NoValue and (function.code[home].op == .SlotAddress or function.code[home].op == .GlobalAddress)
    }
}

// Tells whether two ranges of bytes have none in common.
func areFar(a: u64, sizeA: u64, b: u64, sizeB: u64)->bool => b - #wrap a >= sizeA and a - #wrap b >= sizeB
