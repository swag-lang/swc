#global #[Swag.StrictSafety]
#global private
using Core

struct State
{
    #[Swag.View]
    published: maybe *Task
}

struct Task
{
    #[Swag.Owns]
    state: maybe *State
    #[Swag.Owns]
    published: maybe *Task
    count: u32
}

impl Task
{
    mtd opDrop()
        where ends .state
        where ends .published
        where drops State
        where drops Task
    {
        if let state = .state
        {
            #[Swag.Trusted("The fixture owns the state and releases it once")]
            {
                Memory.delete(state)
            }
        }
        if let published = .published { Memory.delete(published) }
    }
}

func finishAll(tasks: *Task...)
    where ends any Task.state
    where ends any Task.published
{
    discard tasks
}

// A fresh local is not owned by either of its own children. The checker still refuses
// this view of the same task's published object; retain the expected diagnostic until fixed.
func finishLocal()
{
    var task: Task
    task.state = Memory.new!{State}()
    task.published = Memory.new!{Task}()
    task.state.published = task.published
    finishAll(ref task)     // swc-expected-error {{strict_err_shared_argument}}
    discard task.count
}

// A state of one task can show the published object that another task owns.
func finishCross()
{
    var first, second: Task
    first.state = Memory.new!{State}()
    second.published = Memory.new!{Task}()
    first.state.published = second.published
    finishAll(ref first, ref second)     // swc-expected-error {{strict_err_shared_argument}}
}

// A task outside the arguments may own what the passed task shows.
func finishExternal()
{
    var first, second: Task
    first.state = Memory.new!{State}()
    second.published = Memory.new!{Task}()
    first.state.published = second.published
    finishAll(ref first)     // swc-expected-error {{strict_err_shared_argument}}
}

// A local owner is not the only possible origin when the view can be replaced.
func finishChoice(external: bool)
{
    var first, second: Task
    first.state = Memory.new!{State}()
    first.published = Memory.new!{Task}()
    second.published = Memory.new!{Task}()
    first.state.published = first.published
    if external
    {
        first.state.published = second.published
    }

    finishAll(ref first)     // swc-expected-error {{strict_err_shared_argument}}
}
