#global #[Swag.StrictSafety]
#global internal

using Core

// Rejects missing integer features before creating a Vulkan shader module.
func checkShaderIntegerCapabilities(words: [..] const u32, features: DeviceFeatures) fail
{
    const Capability       = 17_u32
    const Int64            = 11_u32
    const Int64Atomics     = 12_u32
    var at = 5_u64

    // OpCapability instructions form the first section of the SPIR-V module.
    while at < words.count and (words[at] & 0xFFFF) == Capability
    {
        if words[at] >> 16 != 2 or at + 2 > words.count
        {
            fail Errors.InvalidFormatError{"A SPIR-V capability exceeds its module or has an invalid size"}
        }

        switch words[at + 1]
        {
        case Int64 where not features.shaderInt64:
            fail Errors.BadParameterError{"The shader requires 64-bit integers"}
        case Int64Atomics where not features.bufferInt64Atomics and not features.sharedInt64Atomics:
            fail Errors.BadParameterError{"The shader requires 64-bit integer atomics"}
        default:
            break
        }

        at += 2
    }
}
