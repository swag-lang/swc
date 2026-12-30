#global #[Swag.StrictSafety]
#global public
using Core

// A local nested closure can pass a requirement on two forwarded captures to the enclosing closure.

struct SharedRaster
{
    #[Swag.View]
    bytes: [..] const u8
}

func fillPackets(output: [..] Array!{u8}, raster: *const SharedRaster)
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

// Without a clause, the creator of the outer closure cannot prove the captures apart.
func missingApart(packets: [..] Array!{u8}, raster: *const SharedRaster)
    where ends packets
{
    let outer = func|packets, raster|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        let run = func|packets, raster|()
        {
            fillPackets(packets, raster)
        }

        run()
    }

    outer()
}

// An overlap made in the outer closure cannot become its caller's obligation.
func madeAlias(packets: [..] Array!{u8})
    where ends packets
{
    let outer = func|packets|()
    {
        let raster = SharedRaster{bytes: packets[0].toSlice()}
        let input = ref raster
        let run = func|packets, input|()     // swc-expected-error {{strict_err_shared_capture}}
        {
            fillPackets(packets, input)
        }

        run()     // swc-expected-error {{strict_err_shared_argument}}
    }

    outer()
}

// An outer closure that leaves cannot rely on its creator to keep the captures apart.
func escapes(packets: [..] Array!{u8}, raster: *const SharedRaster)->(func||())
    where ends packets
    where packets apart from raster
    where result from packets or raster
{
    return func|packets, raster|()     // swc-expected-error {{strict_err_shared_capture}} swc-expected-error {{strict_err_stored_capture}}
    {
        let run = func|packets, raster|()
        {
            fillPackets(packets, raster)
        }

        run()
    }
}
