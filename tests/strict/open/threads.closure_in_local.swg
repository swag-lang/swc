#global #[Swag.StrictSafety]
#global public

// Right code that is refused: a closure parameter goes to a field of a local struct, whose address goes to a function that only calls
// the closure. The closure cannot run after the call: nothing keeps the struct, nor the field. The program must be accepted, while a
// function that lets the field leave the struct stays refused. 'Inflate.decompressStream' of 'core' has this shape.

alias Sink = func||(value: s32)

struct Pump
{
    #[Swag.View]
    write: Sink
    total: s32
}

func emit(pump: *Pump)
{
    let write = pump.write
    write(pump.total)
}

func run(write: Sink)
{
    var pump = Pump{write: write}
    emit(ref pump)
}

// Right, and accepted: the struct does not leave the function.
func direct(write: Sink)
{
    var pump = Pump{write: write}
    pump.write(1)
}
