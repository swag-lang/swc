#global #[Swag.StrictSafety]
#global private

using Core

// Runs of tiles of an array of the function go to tasks. The calls that change the array put no other run there, but one that receives a
// variable with runs can.

func fills(run: Swag.TileRun!{u16}, value: u16)
{
    for i in run.count()
    {
        let tile = run[i]
        for ref item in tile[0] { deref item = value; }
    }
}

func ofArray(value: u16) fail
{
    var pixels: Array!{u16}
    pixels.resize(256)
    var runs = Swag.tilesOf(pixels.toSlice(), 16, 4, 4).runs(4)
    var group: Swag.TaskGroup
    for 1 until runs.count()
    {
        let run = runs.take()
        group.spawn(func|run, value|() { fills(run, value); })
    }

    fills(runs.take(), value)
    try group.join()
}

func swapRuns(first, second: *Swag.TileRun!{u16})
    where first keeps second
    where second keeps first
{
    let other = deref first
    deref first  = deref second
    deref second = other
}

func ofSwapped(value: u16) fail
{
    var pixels: Array!{u16}
    pixels.resize(256)
    var runs = Swag.tilesOf(pixels.toSlice(), 16, 4, 4).runs(4)
    var first  = runs.take()
    var second = runs.take()
    let kept   = first
    swapRuns(ref first, ref second)
    var group: Swag.TaskGroup
    group.spawn(func|kept, value|() { fills(kept, value); })
    group.spawn(func|second, value|() { fills(second, value); })     // swc-expected-error {{strict_err_shared_write}} {{strict_err_lent_storage}}
    try group.join()
}

func ofList(value: u16) fail
{
    var pixels: Array!{u16}
    pixels.resize(256)
    var runs = Swag.tilesOf(pixels.toSlice(), 16, 4, 4).runs(4)
    var list: Array!{Swag.TileRun!{u16}}
    list.add(runs.take())
    let same = list[0]
    list.add(same)
    let first  = list[0]
    let second = list[1]
    var group: Swag.TaskGroup
    group.spawn(func|first, value|() { fills(first, value); })
    group.spawn(func|second, value|() { fills(second, value); })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func ofTheArray(value: u16) fail
{
    var pixels: Array!{u16}
    pixels.resize(256)
    var runs = Swag.tilesOf(pixels.toSlice(), 16, 4, 4).runs(4)
    var group: Swag.TaskGroup
    let run = runs.take()
    group.spawn(func|run, value|() { fills(run, value); })
    pixels[0] = value     // swc-expected-error {{strict_err_lent_storage}} {{strict_err_lent_storage}}
    try group.join()
}
