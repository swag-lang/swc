#global private

using Core

struct ListShape
{
    commands:           u64
    resumed, suspended: bool
}

// Returns the number of lists of each run planned for lists of `shape`.
func measureRuns(shape: [..] const ListShape, limit: u64)->Array!{u64}
{
    var storage: Array!{CommandList}
    storage.resize(shape.count)
    var lists: Array!{*const CommandList}
    for part, index in shape
    {
        let list = ref storage[index]
        for _ in part.commands
        {
            list.draw(3)
        }

        if part.resumed
        {
            list.declareResumed()
        }

        if part.suspended
        {
            list.declareSuspended()
        }

        lists.add(list)
    }

    var runs: Array!{VulkanListRun}
    planListRuns(lists.toSlice(), limit, ref runs)
    var counts: Array!{u64}
    var next = 0_u64
    for run in runs
    {
        Swag.require(run.first == next and run.count != 0, "the runs cover the lists in order")
        next += run.count
        counts.add(run.count)
    }

    Swag.require(next == shape.count)
    return counts
}

// Short lists share a command buffer up to the limit, and a longer one keeps its own.
#test
{
    Swag.require(measureRuns([], 4).isEmpty())
    Swag.require(measureRuns([{2}, {2}, {1}, {9}, {1}, {3}], 4).toSlice() == [2, 1, 1, 2])
    Swag.require(measureRuns([{2}, {2}, {9}], Swag.U64.Max).toSlice() == [3])
    Swag.require(measureRuns([{1}, {1}], 0).toSlice() == [1, 1])
}

// Each part of a split pass after the first begins a run, whatever the limit.
#test
{
    let split = measureRuns([{1}, {1, suspended: true}, {1, resumed: true, suspended: true}, {1, resumed: true}, {1}], Swag.U64.Max)
    Swag.require(split.toSlice() == [2, 1, 2])
}
