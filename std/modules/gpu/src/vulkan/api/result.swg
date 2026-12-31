#global #[Swag.StrictSafety]
#global export
#global namespace Vulkan

using Core

// Reports a Vulkan command that returned an error code.
struct ResultError
{
    public
    {
        using base:  Swag.BaseError     // Error state.
        result:      VkResult           // The negative result code the command returned.
        memoryHeaps: u32                // Bits of the heaps that refused this allocation, indexed as [[Gpu.DeviceMemory.heaps]]. Zero denotes an unavailable heap mask.
    }
}

// Reports a command that a dispatch table requires but the implementation does not expose.
struct EntryPointError
{
    public
    {
        using base: Swag.BaseError     // Error state.
        name:       string             // Name of the missing command, such as `vkCmdBeginRendering`.
    }
}

// Returns `address`, or fails with an [[Gpu.Vulkan.EntryPointError]] naming `name` when it is null.
func requireEntryPoint(address: maybe *const void, name: string)->*const void fail
    where result from address
{
    if not address
    {
        fail EntryPointError{"a Vulkan command required by the dispatch table is missing", name: name}
    }

    return address
}

// Fails with a [[Gpu.Vulkan.ResultError]] when `result` is an error code. Its message names
// `operation` and the code, such as `vkQueueSubmit2 returned VkResult.VK_ERROR_DEVICE_LOST`.
//
// Success codes, including `VK_INCOMPLETE`, `VK_NOT_READY`, `VK_TIMEOUT` and
// `VK_SUBOPTIMAL_KHR`, pass. Inspect the result directly where they matter.
func check(result: VkResult, operation: string = "Vulkan command") fail
{
    if cast(s32, result) < 0
    {
        fail ResultError{Errors.mkString(Format.toString("% returned %", operation, result)), result: result}
    }
}
