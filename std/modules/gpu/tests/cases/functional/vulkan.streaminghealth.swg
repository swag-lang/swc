#global private

using Core, Gpu.Vulkan

// Polling healthy streaming must not wait behind a queue submission held by the driver.
#test
{
    var loader: Loader
    var dispatch: DeviceTable
    var device = VulkanDevice{loader: ref loader, memory: VulkanMemory{vkd: ref dispatch, device: cast(VkDevice, 0), atomSize: 64}}
    var started, finished: Sync.Event
    started.init()
    defer started.release()
    finished.init()
    defer finished.release()
    var worker: Threading.Thread
    expect worker.init(func|ref device, ref started, ref finished|(_: *const Threading.Thread)
    {
        started.signal()
        expect device.checkStreamTransfers()
        finished.signal()
    })

    var entered, advanced = false
    scope
    {
        device.submitLock.lock()
        defer device.submitLock.unlock()
        expect worker.start()
        entered = expect started.waitFor(Time.Duration.fromSeconds(5))
        advanced = entered and (expect finished.waitFor(Time.Duration.fromSeconds(5)))
    }
    worker.wait()
    Swag.require(entered and advanced, "healthy streaming waited for the submission lock")
}

// An asynchronous failure remains visible until streaming is drained.
#test
{
    var loader: Loader
    var dispatch: DeviceTable
    var device = VulkanDevice{loader: ref loader, memory: VulkanMemory{vkd: ref dispatch, device: cast(VkDevice, 0), atomSize: 64}}
    expect device.checkStreamTransfers()
    catch { fail Errors.BadParameterError{"stream transfer failure"} } as error
    {
        device.failStream(error)
    }
    catch { fail Errors.BadParameterError{"later transfer failure"} } as error
    {
        device.failStream(error)
    }
    var beforeAdmission: Swag.Error
    catch device.beginStreamingUploads() into beforeAdmission
    Swag.require(Errors.message(unwrap beforeAdmission.value()) == "stream transfer failure")
    Swag.require(not device.memory.streaming)
    for _ in 2
    {
        var saved: Swag.Error
        catch device.checkStreamTransfers() into saved
        Swag.require(saved.value() is Errors.BadParameterError)
        Swag.require(Errors.message(unwrap saved.value()) == "stream transfer failure")
    }
    device.drainStreamTransfers()
    expect device.checkStreamTransfers()
    catch { fail Errors.BadParameterError{"failure after draining"} } as error
    {
        device.failStream(error)
    }
    var saved: Swag.Error
    catch device.checkStreamTransfers() into saved
    Swag.require(Errors.message(unwrap saved.value()) == "failure after draining")
}

