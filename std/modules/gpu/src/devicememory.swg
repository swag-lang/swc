#global #[Swag.StrictSafety]
#global public

using Core

// Most memory heaps a [[Gpu.DeviceMemory]] describes, as many as Vulkan names.
const MaxDeviceMemoryHeaps = 16

// One memory heap of an [[Gpu.IDevice]], as [[Gpu.IDevice.memoryStatus]] reads it.
struct DeviceMemoryHeap
{
    public
    {
        size:        u64      // Bytes of the heap.
        budget:      u64      // Bytes the process can allocate from the heap now without the driver evicting or failing; its size when [[Gpu.DeviceMemory.measured]] is false.
        usage:       u64      // Bytes the process allocates from the heap now.
        deviceLocal: bool     // Whether the heap is local to the device, as the video memory of a discrete GPU.
    }
}

// The memory heaps of an [[Gpu.IDevice]], with the share of each the process may use and uses.
//
// The budget of a heap follows the other processes of the system and changes from frame to frame
// where the driver reports it ([[Gpu.DeviceMemory.measured]]). Without such a report, each budget
// is the size of its heap and usage counts the memory this device committed on that heap.
struct DeviceMemory
{
    public
    {
        heaps:     [MaxDeviceMemoryHeaps] DeviceMemoryHeap     // The first `heapCount` entries are the heaps of the device.
        heapCount: u32
        measured:  bool     // Whether the driver reports the budget and usage of the process, as `VK_EXT_memory_budget` does.
    }
}

impl DeviceMemory
{
    // Returns the bytes of the device-local heaps.
    mtd const localSize()->u64
    {
        var result: u64
        for heap in .heaps[0 until .heapCount] where heap.deviceLocal
        {
            result += heap.size
        }

        return result
    }

    // Returns one `parts`th of the device-local heaps, in bytes, and `least` at least. A device that
    // does not describe its heaps gives `least`.
    //
    // It is the same in every frame, unlike a part of [[localBudget]]. See [[Core.Hardware.memoryShare]]
    // for the memory of the machine.
    mtd const share(least, parts: u64)->u64 => Math.max(.localSize() / parts, least)

    // Returns the bytes the process can allocate from the device-local heaps now.
    mtd const localBudget()->u64
    {
        var result: u64
        for heap in .heaps[0 until .heapCount] where heap.deviceLocal
        {
            result += heap.budget
        }

        return result
    }

    // Returns the bytes the process allocates from the device-local heaps now.
    mtd const localUsage()->u64
    {
        var result: u64
        for heap in .heaps[0 until .heapCount] where heap.deviceLocal
        {
            result += heap.usage
        }

        return result
    }

    // Returns whether the process uses more device-local memory than its budget: the driver then
    // moves memory out of the device, or fails allocations.
    mtd const isOverBudget()->bool => .localUsage() > .localBudget()

    // Returns these heaps with the usage of a later moment of the same device.
    //
    // `before` holds the bytes the device had committed on each heap when the driver measured them, and
    // `now` those it has committed since. A measure made off the frame thread is some frames old: without
    // this, a large allocation or release looks like a change of what the rest of the process uses.
    mtd const since(before, now: [MaxDeviceMemoryHeaps] u64)->DeviceMemory
    {
        var result = deref me
        for ref heap, index in result.heaps[0 until result.heapCount]
        {
            heap.usage = heap.usage + now[index] - Math.min(heap.usage + now[index], before[index])
        }

        return result
    }
}
