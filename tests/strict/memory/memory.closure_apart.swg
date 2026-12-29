#global #[Swag.StrictSafety]
#global public
using Core

// A closure has no clause `apart from`. When its body needs two captured values apart, the function that makes it proves this, with all that it
// does with them, before or after it makes the closure. A closure that stays after its function cannot rely on it.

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

// Right: the clause keeps the packets apart from the raster.
func isSaid(packets: [..] Array!{u8}, raster: *const Raster)
    where ends packets
    where packets apart from raster
{
    let run = func|packets, raster|()
    {
        lane(packets, raster)
    }

    run()
}

// Right: the raster shows a variable of the function, which holds nothing of the packets.
func isOwn(packets: [..] Array!{u8})
    where ends packets
{
    var bytes: Array!{u8}
    bytes.add(1)
    var raster = Raster{bytes.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()
    {
        lane(packets, source)
    }

    run()
}

// Wrong: nothing says that the raster does not show a part of the packets.
func isNotSaid(packets: [..] Array!{u8}, raster: *const Raster)
    where ends packets
{
    let run = func|packets, raster|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, raster)
    }

    run()
}

// Wrong: the raster shows the first of the packets.
func isTheSame(packets: [..] Array!{u8})
    where ends packets
{
    var raster = Raster{packets[0].toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, source)
    }

    run()     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the raster takes a view of a packet after the closure is made, and before it runs.
func isLater(packets: [..] Array!{u8})
    where ends packets
{
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, source)
    }

    raster.bytes = packets[0].toSlice()
    run()     // swc-expected-error {{strict_err_shared_argument}}
}

func keep(raster: *Raster, bytes: [..] const u8)
    where raster keeps bytes
{
    raster.bytes = bytes
}

// Wrong: a call gives the raster this view, as its clause says.
func isKeptByCall(packets: [..] Array!{u8})
    where ends packets
{
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, source)
    }

    keep(source, packets[0].toSlice())
    run()     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the body of the closure makes the view itself.
func isMadeInside(packets: [..] Array!{u8}, raster: *Raster)
    where ends packets
    where packets apart from raster
    where raster keeps packets
{
    let run = func|packets, raster|()
    {
        raster.bytes = packets[0].toSlice()
        lane(packets, raster)     // swc-expected-error {{strict_err_shared_argument}}
    }

    run()     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: another closure of the function gives the raster a view of a packet.
func isMadeByAnother(packets: [..] Array!{u8})
    where ends packets
{
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, source)
    }

    let change = func|packets, source|()
    {
        source.bytes = packets[0].toSlice()
    }

    change()
    run()     // swc-expected-error {{strict_err_shared_argument}}
}

func callsIt(run: func||(), raster: *Raster, bytes: [..] const u8)
    where raster keeps bytes
{
    raster.bytes = bytes
    run()
}

// Wrong: the function that gets the closure gives the raster a view of a packet before it runs it.
func isChangedByCallee(packets: [..] Array!{u8})
    where ends packets
{
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|packets, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(packets, source)
    }

    callsIt(run, source, packets[0].toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the closure stays with the group of the caller, which lends both until the join.
func start(packets: [..] Array!{u8}, raster: *const Raster, tasks: *Swag.TaskGroup)
    where ends packets
    where packets apart from raster
    where lends packets to tasks
    where lends raster to tasks
{
    tasks.spawn(func|packets, raster|() fail
    {
        lane(packets, raster)
    })
}

// Wrong: the caller gives the raster a view of a packet while the task has both.
func writesAfterTheStart(packets: [..] Array!{u8}, raster: *Raster) fail
    where ends packets
    where packets apart from raster
    where lends packets
    where lends raster
    where raster keeps packets
{
    var tasks: Swag.TaskGroup
    start(packets, raster, ref tasks)     // swc-expected-error {{strict_err_shared_argument}}
    let view = packets[0].toSlice()     // swc-expected-error {{strict_err_lent_storage}}
    raster.bytes = view     // swc-expected-error {{strict_err_lent_storage}}
    try tasks.join()
}
