#global namespace Core
#global public
using Swag

// Runs a closure in several tasks at the same time, as `Threading.Wavefront.run` of the module `core` does.
//
// This source is not strict: a strict function cannot do it.
func runInTasks(count: u32, work: func||(u32))
    where lends work
{
    let shown = ref work
    parallel for |shown| index in count
    {
        (deref shown)(cast(u32, index))
    }
}
