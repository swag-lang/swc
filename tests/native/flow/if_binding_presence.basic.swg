#global private
#global #[Swag.StrictSafety]

struct BindingJob
{
    ready: bool
}

#test
{
    var branches = 0
    if let count = 0 where count == 0
    {
        branches += 1
    }
    if var enabled = false where not enabled
    {
        branches += 2
    }
    if const paused = false where not paused
    {
        branches += 4
    }

    let job = BindingJob{ready: true}
    if not job.ready
    {
        branches += 100
    }
    else if let candidate = job where candidate.ready
    {
        branches += 8
    }

    Swag.require(branches == 15)
}
