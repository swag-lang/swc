#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: each element of a list has a view of bytes and bytes of its own. The view of one can show the bytes of another, which
// the list ends when it grows, and no clause says that it does not. Without the field `bytes`, the program is accepted.

struct Job
{
    #[Swag.View]
    stream: [..] const u8 = []
    bytes:  Array!{u8}
}

struct Queue
{
    private jobs: Array!{Job}
}

impl Queue
{
    internal mtd add(stream: [..] const u8)
        where .jobs keeps stream
        where ends .jobs
        where .jobs apart from stream
    {
        let index = .jobs.count
        .jobs.resize(index + 1)
        let job = ref .jobs[index]
        job.stream = stream
    }
}
