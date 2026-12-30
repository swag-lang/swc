#global internal
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core

// Settings the device needs after the host has opened its optional services.
struct VulkanDeviceSettings
{
    validation:             bool
    rayQueries:             bool = true
    shaderFallbacks:        bool = true
    memoryBudget:           u64
    renderMemoryReserve:    u64
    requireHardwareCompute: bool
    adapterId:              Guid128
    requiredQueues:         VulkanQueueRequirements
    requiredCoreFeatures:   VulkanCoreRequirements
    preferredCoreFeatures:  VulkanCoreRequirements
}

impl VulkanDeviceSettings
{
    func from(options: VulkanDeviceOptions)->VulkanDeviceSettings
    {
        return {
            validation: options.validation,
            rayQueries: options.rayQueries,
            shaderFallbacks: options.shaderFallbacks,
            memoryBudget: options.memoryBudget,
            renderMemoryReserve: options.renderMemoryReserve,
            requireHardwareCompute: options.requireHardwareCompute,
            adapterId: options.adapterId,
            requiredQueues: options.requiredQueues,
            requiredCoreFeatures: options.requiredCoreFeatures,
            preferredCoreFeatures: options.preferredCoreFeatures}
    }
}
