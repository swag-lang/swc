#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

// Right code that is refused (design.safety.009): the body of a closure does not know that two values that it captured are apart, as the clause
// of its function says of the parameters. The same call outside of the closure is accepted.

struct Raster
{
    bytes: Array!{u8}
}

func lane(output: [..] Array!{u8}, raster: *const Raster)
    where ends output
    where output apart from raster
{
    for index in output.count
    {
        output[index].clear()
        for value in raster.bytes
        {
            output[index].add(value)
        }
    }
}

func inClosure(packets: [..] Array!{u8}, raster: *const Raster)
    where ends packets
    where packets apart from raster
{
    let run = func|packets, raster|()
    {
        lane(packets, raster)
    }

    run()
}
