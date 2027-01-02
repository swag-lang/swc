#global private

using Core

// A measure of the driver follows what the device commits and releases after it, on each heap, and leaves what
// other processes and the rest of this one use.
#test
{
    const MiB = 1024 * 1024_u64

    var sample = DeviceMemory{heapCount: 2, measured: true}
    sample.heaps[0] = {size: 6000 * MiB, budget: 5000 * MiB, usage: 2700 * MiB, deviceLocal: true}
    sample.heaps[1] = {size: 8000 * MiB, budget: 7000 * MiB, usage: 400 * MiB}
    var before, now: [MaxDeviceMemoryHeaps] u64
    before[0] = 2000 * MiB
    before[1] = 300 * MiB

    now = before
    Swag.require(sample.since(before, now).localUsage() == 2700 * MiB)

    now[0] += 300 * MiB
    now[1] -= 100 * MiB
    let later = sample.since(before, now)
    Swag.require(later.heaps[0].usage == 3000 * MiB and later.heaps[1].usage == 300 * MiB)
    Swag.require(later.localBudget() == 5000 * MiB and later.measured and later.heapCount == 2)

    // A driver that counts less than the device released leaves nothing, not a huge number.
    sample.heaps[0].usage = 100 * MiB
    now[0] = 0
    Swag.require(sample.since(before, now).localUsage() == 0)
}
