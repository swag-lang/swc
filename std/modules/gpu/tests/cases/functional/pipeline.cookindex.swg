#global private
using Core, Gpu.Vulkan

// A reload and a cancelled cook can name the same handle. Follow the first job in the
// current array, even when removing another job swaps that array's last entry forward.
#test
{
    var first, other, last: VulkanCookJob
    first.pipeline = 17
    other.pipeline = 18
    last.pipeline  = 17
    last.cancelled = true
    var jobs: Array!{*VulkanCookJob}
    var index: VulkanCookIndex
    for job in [ref other, ref first, ref last]
    {
        jobs.add(job)
        index.add(job)
    }

    Swag.require(index.find(17, jobs.toSlice()) == ref first)
    Swag.require(index.find(18, jobs.toSlice()) == ref other)
    Swag.require(not index.find(19, jobs.toSlice()))
    jobs.removeAt(0)
    index.remove(ref other, jobs.toSlice())
    Swag.require(index.find(17, jobs.toSlice()) == ref last)
    Swag.require(not index.find(18, jobs.toSlice()))

    jobs.removeAt(0)
    index.remove(ref last, jobs.toSlice())
    Swag.require(index.find(17, jobs.toSlice()) == ref first)
    jobs.removeAt(0)
    index.remove(ref first, jobs.toSlice())
    Swag.require(not index.find(17, jobs.toSlice()) and index.entries.isEmpty())

    // A reused resource slot has a new generation and does not inherit the old cook.
    first.pipeline = 17
    last.pipeline = 0x1_0000_0011
    jobs.add(ref first)
    index.add(ref first)
    jobs.add(ref last)
    index.add(ref last)
    Swag.require(index.find(first.pipeline, jobs.toSlice()) == ref first)
    Swag.require(index.find(last.pipeline, jobs.toSlice()) == ref last)
    jobs.removeAt(0)
    index.remove(ref first, jobs.toSlice())
    Swag.require(not index.find(first.pipeline, jobs.toSlice()))
    Swag.require(index.find(last.pipeline, jobs.toSlice()) == ref last)
    jobs.removeAt(0)
    index.remove(ref last, jobs.toSlice())
    Swag.require(index.entries.isEmpty())
}
