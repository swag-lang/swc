#global #[Swag.StrictSafety]
#global public
using Core

// Right code that is refused (design.safety.020): a closure that a closure makes needs two captured values apart. The outer closure does not
// say in its turn that its own captured values are, so it cannot prove this, although the clause of the function does.

struct Raster
{
    #[Swag.View]
    bytes: [..] const u8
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

func nested(packets: [..] Array!{u8}, raster: *const Raster)
    where ends packets
    where packets apart from raster
{
    let outer = func|packets, raster|()
    {
        let run = func|packets, raster|()
        {
            lane(packets, raster)
        }

        run()
    }

    outer()
}
