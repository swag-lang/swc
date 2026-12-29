#global #[Swag.StrictSafety]
#global public
using Core

// What a call of a closure ends can be in a variable that it captured by reference. What it only reads is a value that it captured: the
// function that makes the closure proves that this view cannot lead into the variable.

func lane(output: *Array!{u8}, input: [..] const u8)
    where ends output
    where output apart from input
{
    output.clear()
    for value in input
    {
        output.add(value)
    }
}

// Right: the input of the caller cannot show a packet of this function.
func isOwn(input: [..] const u8)->u64
{
    var packed: [2] Array!{u8}
    let run = func|ref packed, input|(index: u64)
    {
        lane(ref packed[index], input)
    }

    run(0)
    run(1)
    return packed[0].count + packed[1].count
}

// Right: the same in the turns of a loop on the pool.
func isOwnTurns(input: [..] const u8)->u64 fail
{
    var packed: [4] Array!{u8}
    try parallel for |ref packed, input| index in 4
    {
        lane(ref packed[index], input)
    }

    return packed[0].count
}

// Wrong: the input shows one of the packets, which a call of the closure ends.
func isTheSame()->u64
{
    var packed: [2] Array!{u8}
    packed[1].add(1)
    let input = packed[1].toSlice()
    let run = func|ref packed, input|(index: u64)     // swc-expected-error {{strict_err_shared_capture}}
    {
        lane(ref packed[index], input)
    }

    run(1)     // swc-expected-error {{strict_err_shared_argument}}
    return packed[0].count
}

struct Raster
{
    #[Swag.View]
    bytes: [..] const u8
}

func draw(output: *Array!{u8}, raster: *const Raster)
    where ends output
    where output apart from raster
{
    lane(output, raster.bytes)
}

// Wrong: the raster takes a view of a packet after the closure is made, and before it runs.
func isLater()->u64
{
    var packed: [2] Array!{u8}
    packed[0].add(1)
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|ref packed, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        draw(ref packed[0], source)
    }

    raster.bytes = packed[0].toSlice()
    run()     // swc-expected-error {{strict_err_shared_argument}}
    return packed[0].count
}

// Wrong: the body of the closure gives the raster this view itself, which its function does not see.
func isMadeInside()->u64
{
    var packed: [2] Array!{u8}
    packed[0].add(1)
    var none: Array!{u8}
    var raster = Raster{none.toSlice()}
    let source = cast(*Raster, ref raster)
    let run = func|ref packed, source|()
    {
        source.bytes = packed[0].toSlice()
        draw(ref packed[0], source)     // swc-expected-error {{strict_err_shared_argument}}
    }

    run()     // swc-expected-error {{strict_err_ended_view}} {{strict_err_shared_argument}}
    return packed[0].count
}

// Wrong: two references can reach the same variable, and nothing says that they do not.
func isTwice()->u64
{
    var packed: Array!{u8}
    packed.add(1)
    let run = func|ref packed|()
    {
        lane(ref packed, packed.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
    }

    run()
    return packed.count
}
