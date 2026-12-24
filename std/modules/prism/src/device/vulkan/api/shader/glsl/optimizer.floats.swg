#global internal
#global namespace Vulkan.Shader.Glsl

using Core

private const FloatOne = 0x3F80_0000_u32

impl Optimizer
{
    // Simplifies an operation of floats. Every rule is exact: optimized code computes the bits of
    // the source.
    mtd simplifyFloat(work: [*] u32, op: SpvOp)->Ref
    {
        let x     = work[3]
        let y     = work[4]
        let left  = .uniformConstant(x)
        let right = .uniformConstant(y)
        switch op
        {
        case .FMul:
            if left == FloatOne
            {
                return y
            }

            if right == FloatOne
            {
                return x
            }

        case .VectorTimesScalar, .MatrixTimesScalar:
            return right == FloatOne ? x : NoRef

        case .FDiv:
            if right == FloatOne
            {
                return x
            }

        case .FSub:
            if right == 0 and isConstant(y)
            {
                return x
            }

        case .FAdd:
            const NegativeZero = 0x8000_0000_u32
            if left == NegativeZero
            {
                return y
            }

            if right == NegativeZero
            {
                return x
            }

        default:
            break
        }

        return NoRef
    }
}
