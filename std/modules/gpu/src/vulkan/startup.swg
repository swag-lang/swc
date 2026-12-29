#global #[Swag.StrictSafety]
#global public

using Core

// Explains why Vulkan cannot start through [[Gpu.VulkanDevice.open]] or `openForWindow`.
enum VulkanStartupFailure
{
    NoLoader            // The native Vulkan loader could not be loaded.
    NoDriver            // The loader has no driver that can create a Vulkan instance.
    NoDevice            // The Vulkan instance enumerated no physical devices.
    OldLoader           // The loader is below the Vulkan 1.3 requirement.
    OldDevice           // All detected devices are below the Vulkan 1.3 requirement.
    RequiredFeature     // A required Vulkan or presentation capability is absent.
    NoHardwareDevice    // Detected adapters do not include an integrated or discrete GPU.
    NoNamedAdapter      // No detected adapter matches the requested adapter name.
    NoAdapterId         // No detected adapter has the requested Vulkan UUID.
}

// Reports a Vulkan startup prerequisite that the system does not meet.
struct VulkanStartupError
{
    public
    {
        using base:       Swag.BaseError
        reason:           VulkanStartupFailure
        availableVersion: u32    = 0      // Packed Vulkan API version for OldLoader or OldDevice.
        requirement:      string = ""     // The missing requirement for RequiredFeature.
    }
}

internal func missingVulkanRequirement(requirement: string)->VulkanStartupError
{
    let message = Errors.mkString(Format.toString("Vulkan requires %", requirement))
    return {message, reason: .RequiredFeature, requirement: requirement}
}
