#global if #os == Swag.TargetOs.Windows

#[Swag.Foreign("kernel32", "Sleep", callconv: Swag.CallConv.C)]
private func sleep(milliseconds: u32)

public func schedulerAddress()->u64 => cast(u64, Swag.schedulerInstance())

// The entry and completion publisher belong to this DLL; the observer belongs to its importer.
public func submitObserved(task: *Swag.Task, started: *Swag.AtomicFlag, parked: *bool,
                           priority = Swag.TaskPriority.Normal)
{
    // A DLL growth request obeys the same launch ceiling as its executable.
    Swag.setWorkerCount(4)
    task.submit(func|started, parked|()
    {
        started.raise()
        let scheduler = Swag.schedulerInstance()
        // The observer parks while this task runs. The launcher stops a test that hangs.
        while scheduler.joining.load() == 0
        {
            sleep(1)
        }

        deref parked = true
    }, priority: priority)
}
