#global #[Swag.StrictSafety]
#global export
#global namespace Vulkan

const VK_KHR_GET_SURFACE_CAPABILITIES_2_EXTENSION_NAME = "VK_KHR_get_surface_capabilities2"
const VK_EXT_SURFACE_MAINTENANCE_1_EXTENSION_NAME      = "VK_EXT_surface_maintenance1"
const VK_EXT_SWAPCHAIN_MAINTENANCE_1_EXTENSION_NAME    = "VK_EXT_swapchain_maintenance1"

struct VkPhysicalDeviceSwapchainMaintenance1FeaturesEXT
{
    public
    {
        sType: VkStructureType = .VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SWAPCHAIN_MAINTENANCE_1_FEATURES_EXT
        pNext: maybe *void
        swapchainMaintenance1: VkBool32
    }
}

struct VkSwapchainPresentFenceInfoEXT
{
    public
    {
        sType:          VkStructureType = .VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_EXT
        pNext:          maybe *const void
        swapchainCount: u32
        #[Swag.View]
        pFences:        maybe [*] const VkFence
    }
}
