#global #[Swag.StrictSafety]
#global public
using Core

// A local nested closure can pass a requirement on two forwarded captures to the enclosing closure.

struct NestedRaster
{
    #[Swag.View]
    bytes: [..] const u8
}

func fillNestedPackets(output: [..] Array!{u8}, raster: *const NestedRaster)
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

// Right: the outer closure stays and its creator can prove the forwarded captures apart.
func nested(packets: [..] Array!{u8}, raster: *const NestedRaster)
    where ends packets
    where packets apart from raster
{
    let outer = func|packets, raster|()
    {
        let run = func|packets, raster|()
        {
            fillNestedPackets(packets, raster)
        }

        run()
    }

    outer()
}

#test
{
    let bytes = [3_u8, 5_u8]
    let raster = NestedRaster{bytes: bytes[0 until 2]}
    var packets: [2] Array!{u8}
    packets[0].add(99)
    packets[1].add(100)
    nested(packets[0 until 2], ref raster)
    Swag.require(packets[0].count == 2 and packets[0][0] == 3 and packets[0][1] == 5)
    Swag.require(packets[1].count == 2 and packets[1][0] == 3 and packets[1][1] == 5)
}
