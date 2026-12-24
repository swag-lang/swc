#global public

using Core

// Most memory heaps a [[Prism.DeviceMemory]] describes, as many as Vulkan names.
const MaxDeviceMemoryHeaps = 16

// One memory heap of an [[Prism.IDevice]], as [[Prism.IDevice.memoryStatus]] reads it.
struct DeviceMemoryHeap
{
    public
    {
        size:        u64      // Bytes of the heap.
        budget:      u64      // Bytes the process can allocate from the heap now without the driver evicting or failing; its size when [[Prism.DeviceMemory.measured]] is false.
        usage:       u64      // Bytes the process allocates from the heap now.
        deviceLocal: bool     // Whether the heap is local to the device, as the video memory of a discrete GPU.
    }
}

// The memory heaps of an [[Prism.IDevice]], with the share of each the process may use and uses.
//
// The budget of a heap follows the other processes of the system and changes from frame to frame
// where the driver reports it ([[Prism.DeviceMemory.measured]]). Without such a report, each budget
// is the size of its heap and the usage counts what this device allocated, against its first
// device-local heap.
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
}
