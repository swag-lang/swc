#global internal

using Core, Core.Math

// Commands a command buffer of a parallel submission holds at least before the next list takes a
// buffer of its own: the driver takes longer to submit one more buffer than to translate them.
const MinRunCommands = 128_u64

// Consecutive command lists of a submission that translate into one command buffer.
struct VulkanListRun
{
    first:    u64     // Index of the first list.
    count:    u64     // Number of lists.
    commands: u64     // Commands of all of them.
}

// Cuts `lists` into runs of at most `limit` commands, in order. A list longer than `limit` is a
// run of its own.
//
// The parts of a split pass stay in separate runs: a validation layer follows a suspended pass from
// one command buffer to the next.
func planListRuns(lists: [..] const (*const CommandList), limit: u64, runs: *Array!{VulkanListRun})
{
    runs.clear()
    for list, index in lists
    {
        let commands = list.commands.count
        if index and not list.isResumed()
        {
            let run = ref runs[runs.count - 1]
            if commands <= limit and run.commands <= limit - commands
            {
                run.count    += 1
                run.commands += commands
                continue
            }
        }

        runs.add({index, 1, commands})
    }
}
