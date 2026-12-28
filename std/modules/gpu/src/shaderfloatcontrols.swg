#global internal

using Core

// Rejects an explicitly requested 32-bit execution mode that this device cannot honor.
func checkShaderFloat32Controls(words: [..] const u32, features: DeviceFeatures) fail
{
    if features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve and features.float32Rte
    {
        return
    }

    // Execution modes precede functions in a logical SPIR-V module.
    const ExecutionMode                   = 16_u32
    const Function                        = 54_u32
    const ModeDenormPreserve              = 4459_u32
    const ModeSignedZeroInfNanPreserve    = 4461_u32
    const ModeRoundingModeRTE             = 4462_u32
    var at = 5_u64
    while at < words.count
    {
        let header = words[at]
        let size   = header >> 16
        let opcode = header & 0xFFFF
        if not size or at + size > words.count
        {
            fail Errors.InvalidFormatError{"A SPIR-V instruction exceeds its module"}
        }

        if opcode == Function
        {
            return
        }

        if opcode == ExecutionMode and size == 4 and words[at + 3] == 32
        {
            let mode = words[at + 2]
            switch mode
            {
            case ModeDenormPreserve where not features.float32DenormPreserve:
                fail Errors.BadParameterError{"The shader requires float32 denormal preservation"}
            case ModeSignedZeroInfNanPreserve where not features.float32SignedZeroInfNanPreserve:
                fail Errors.BadParameterError{"The shader requires float32 signed zero, infinity and NaN preservation"}
            case ModeRoundingModeRTE where not features.float32Rte:
                fail Errors.BadParameterError{"The shader requires float32 round-to-nearest-even"}
            default:
                break
            }
        }

        at += size
    }
}
