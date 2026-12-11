#global if #command == Swag.CompilerCommand.Test
#global private

// Packed version numbers follow the layout of `VK_MAKE_API_VERSION`.
#test
{
    Swag.require(Vulkan.makeApiVersion(0, 1, 3, 0) == VK_API_VERSION_1_3)
    let version = Vulkan.makeApiVersion(0, 1, 2, 309)
    Swag.require(Vulkan.apiVersionMajor(version) == 1 and Vulkan.apiVersionMinor(version) == 2)
    Swag.require(Vulkan.apiVersionPatch(version) == 309 and Vulkan.apiVersionVariant(version) == 0)
    let name: [8] u8 = [0x6C, 0x76, 0x70, 0, 0x78, 0, 0, 0]
    Swag.require(Vulkan.toString(name) == "lvp")
}
