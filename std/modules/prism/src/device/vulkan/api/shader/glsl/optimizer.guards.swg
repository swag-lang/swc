#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// What may run although the shader does not ask for it.
//
// A shader tests a divisor, an index or a shift before it uses it. [[Optimizer.joinSelection]] runs both
// sides of a short selection, so it must leave alone those that compute something undefined when the
// test fails. Nothing else moves an instruction above a condition: calls are replaced where they are,
// and an equal value is only taken from a block that dominates.
impl Optimizer
{
    // Returns whether a `Guarded` instruction is defined whatever its operands that are not constant.
    mtd const isDefined(work: [*] const u32)->bool
    {
        const Largest = Swag.U32.Max
        const Sign    = 0x8000_0000_u32
        switch cast(SpvOp, work[0] & 0xFFFF)
        {
        case .AccessChain, .InBoundsAccessChain:
            for at in 4_u32 until work[0] >> 16
            {
                if not isConstant(work[at])
                {
                    return false
                }
            }

            return true

        case .UDiv, .SDiv, .UMod, .SRem, .SMod:

            // The least integer divided by minus one does not fit either.
            return .isWithin(work[4], 1, Largest - 1)

        case .FDiv, .FRem, .FMod:

            // Zero has two signs.
            return .isWithin(work[4], 1, Sign - 1) or .isWithin(work[4], Sign + 1, Largest)

        case .ShiftLeftLogical, .ShiftRightLogical, .ShiftRightArithmetic:
            return .isWithin(work[4], 0, .smallestWidth(work[1]) - 1)

        case .BitFieldInsert:
            return .isField(work[1], work[5], work[6])

        case .BitFieldSExtract, .BitFieldUExtract:
            return .isField(work[1], work[4], work[5])

        case .ExtInst:
            switch cast(GlslOp, work[4])
            {
            case .UClamp:          return .isOrdered(.ULessThanEqual, work[6], work[7])
            case .SClamp:          return .isOrdered(.SLessThanEqual, work[6], work[7])
            case .FClamp, .NClamp: return .isOrdered(.FOrdLessThanEqual, work[6], work[7])
            case .SmoothStep:      return .isOrdered(.FOrdLessThan, work[5], work[6])
            default:               return false
            }

        default:
            return false
        }
    }

    // Returns whether every component of a constant is between two others.
    private mtd const isWithin(id: Ref, least, most: u32)->bool
    {
        var parts: [4] u32
        let rows = .readConstant(id, ref parts[0])
        for index in rows where parts[index] < least or parts[index] > most
        {
            return false
        }

        return rows != 0
    }

    // Returns whether a comparison holds for every component of two constants.
    private mtd const isOrdered(comparison: SpvOp, left, right: Ref)->bool
    {
        var a, b: [4] u32
        let rows = .readConstant(left, ref a[0])
        if not rows or .readConstant(right, ref b[0]) != rows
        {
            return false
        }

        for index in rows
        {
            if not foldBinary(comparison, ref a[index], b[index]) or not a[index]
            {
                return false
            }
        }

        return true
    }

    // Returns whether a field of bits is inside of an integer.
    private mtd const isField(type: TypeId, offset, count: Ref)->bool
    {
        let first = .constantIndex(offset)
        let size  = .constantIndex(count)
        let width = .smallestWidth(type)
        return first <= width and size <= width - first
    }

    // Returns the bits of the integers of a type, or 32 for the larger ones.
    private mtd const smallestWidth(type: TypeId)->u32
    {
        switch .types.get(type).scalar
        {
        case .Int8, .UInt8:   return 8
        case .Int16, .UInt16: return 16
        default: return 32
        }
    }
}
