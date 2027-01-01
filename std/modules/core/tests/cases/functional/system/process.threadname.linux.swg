#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Swag

// Reads the current Linux thread name and treats a missing TID as unavailable.
#test
{
    let threadId = Env.Process.currentThreadId()
    let name     = Env.Process.threadName(threadId)

    Swag.require(name.count != 0)
    Swag.require(name[name.count - 1] != '\n')
    Swag.require(Env.Process.threadName(Swag.U64.Max).count == 0)
}
