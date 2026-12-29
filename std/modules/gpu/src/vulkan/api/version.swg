#global #[Swag.StrictSafety]
#global export
#global namespace Vulkan

// The version of the registry the bindings were generated from (`VK_HEADER_VERSION`).
const VK_HEADER_VERSION = 309_u32

// Packed version numbers of the core API versions, as `VK_API_VERSION_1_x`.
const VK_API_VERSION_1_0 = 0x00400000_u32
const VK_API_VERSION_1_1 = 0x00401000_u32
const VK_API_VERSION_1_2 = 0x00402000_u32
const VK_API_VERSION_1_3 = 0x00403000_u32

// Packs a version number the way `VK_MAKE_API_VERSION` does.
//
// `variant` uses 3 bits, `major` 7, `minor` 10 and `patch` 12; larger values are truncated.
func makeApiVersion(variant, major, minor, patch: u32)->u32
{
    return ((variant & 0x7) << 29) | ((major & 0x7F) << 22) | ((minor & 0x3FF) << 12) | (patch & 0xFFF)
}

// Returns the variant of a packed version number, as `VK_API_VERSION_VARIANT`.
func apiVersionVariant(version: u32)->u32 => version >> 29

// Returns the major number of a packed version number, as `VK_API_VERSION_MAJOR`.
func apiVersionMajor(version: u32)->u32 => (version >> 22) & 0x7F

// Returns the minor number of a packed version number, as `VK_API_VERSION_MINOR`.
func apiVersionMinor(version: u32)->u32 => (version >> 12) & 0x3FF

// Returns the patch number of a packed version number, as `VK_API_VERSION_PATCH`.
func apiVersionPatch(version: u32)->u32 => version & 0xFFF
