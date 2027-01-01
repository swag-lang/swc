#global private
using Core, Gpu.Vulkan

// A copied error survives replacement and destruction of the source; a move transfers ownership.
#test
{
    var original: VulkanCookError = {}
    Swag.require(original.isEmpty())
    catch { fail Errors.BadParameterError{"The deferred pipeline failed"} } as error
    {
        original.capture(error)
    }
    Swag.require(not original.isEmpty())
    var copy = original
    original.capture(null)
    Swag.require(original.isEmpty() and not copy.isEmpty())
    Swag.require(Errors.message(unwrap copy.value()) == "The deferred pipeline failed")
    var moved = #move copy
    var raised = false
    catch { try moved.raise() } as error
    {
        raised = error is Errors.BadParameterError and Errors.message(error) == "The deferred pipeline failed"
    }
    Swag.require(raised and not moved.isEmpty())
    moved.capture(null)
    Swag.require(moved.isEmpty())
}

// A pipeline copy owns the same retained error independently of the source pipeline.
#test
{
    var first: VulkanPipeline = {}
    catch { fail Errors.BadParameterError{"The copied pipeline failed"} } as error
    {
        first.cookError.capture(error)
    }
    var second = first
    first.cookError.capture(null)
    Swag.require(first.cookError.isEmpty() and not second.cookError.isEmpty())
    Swag.require(Errors.message(unwrap second.cookError.value()) == "The copied pipeline failed")
    second.cookError.capture(null)
}
