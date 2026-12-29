#global private
#global namespace Vulkan
#global #[Swag.StrictSafety]

// Packed version numbers follow the layout of `VK_MAKE_API_VERSION`.
#test
{
    Swag.require(Gpu.Vulkan.makeApiVersion(0, 1, 3, 0) == VK_API_VERSION_1_3)
    let version = Gpu.Vulkan.makeApiVersion(0, 1, 2, 309)
    Swag.require(Gpu.Vulkan.apiVersionMajor(version) == 1 and Gpu.Vulkan.apiVersionMinor(version) == 2)
    Swag.require(Gpu.Vulkan.apiVersionPatch(version) == 309 and Gpu.Vulkan.apiVersionVariant(version) == 0)
    let name: [8] u8 = [0x6C, 0x76, 0x70, 0, 0x78, 0, 0, 0]
    Swag.require(Gpu.Vulkan.toString(name) == "lvp")
}
