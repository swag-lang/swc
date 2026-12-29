#global #[Swag.StrictSafety]
#global private
using Core

// No task owes its arrival to a 'Swag.Barrier', so that nothing tells that a phase ends.

func alone()
    where waits
{
    var barrier: Swag.Barrier
    barrier.setParticipants(2)
    discard barrier.arrive()     // swc-expected-error {{strict_err_unbounded_wait}}
}

func inAPart(barrier: *Swag.Barrier)
    where waits
{
    discard barrier.arrive()     // swc-expected-error {{strict_err_unbounded_wait}}
}

// Right: the join of a group ends each step.
func inSteps(values: [..] u32) fail
    where lends values
{
    for _ in 2
    {
        parallel for |values| i in values.count { values[i] += 1 }
    }
}
