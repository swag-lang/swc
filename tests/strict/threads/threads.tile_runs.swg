#global #[Swag.StrictSafety]
#global private

// 'Swag.Tiles.runs' cuts the tiles in ranges. A turn writes the tiles of the range with its index, and `take` gives each task its own.

func fills(tile: Swag.Tile!{u32})
{
    let row = tile[0]
    row[0] = 1
}

func fillsRun(run: Swag.TileRun!{u32})
{
    for index in run.count()
    {
        fills(run[index])
    }
}

func writesTheSameRun(pixels: [..] u32)
{
    let runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    parallel for |runs| runs.count()
    {
        let run = runs[0]
        fills(run[0])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheSameRun(pixels: [..] u32)
{
    let runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    parallel for |runs| runs.count()
    {
        fillsRun(runs[0])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func cutsTheSameTilesTwice(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    let two   = tiles.runs(2)
    let four  = tiles.runs(4)
    parallel for |const two, const four| index in two.count()
    {
        fillsRun(two[index])      // swc-expected-error {{strict_err_shared_write}}
        fillsRun(four[index])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesItTwice(pixels: [..] u32)
{
    var runs = Swag.tilesOf(pixels, 16, 4, 4).runs(2)
    let run  = runs.take()
    var group: Swag.TaskGroup
    group.spawn(func|const run|() { fillsRun(run); })
    group.spawn(func|const run|() { fillsRun(run); })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func takesFromACopy(pixels: [..] u32)
{
    var runs  = Swag.tilesOf(pixels, 16, 4, 4).runs(2)
    var other = runs
    let a     = runs.take()
    let b     = other.take()
    var group: Swag.TaskGroup
    group.spawn(func|const a|() { fillsRun(a); })
    group.spawn(func|const b|() { fillsRun(b); })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func writesATileMeanwhile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    var runs  = tiles.runs(2)
    let run   = runs.take()
    var group: Swag.TaskGroup
    group.spawn(func|const run|() { fillsRun(run); })
    let tile = tiles[0]     // swc-expected-error {{strict_err_lent_storage}}
    fills(tile)             // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func fillsBelow(run: Swag.TileRun!{*u32})
{
    let tile = run[0]
    let row  = tile[0]
    deref row[0] = 1
}

func sharesWhatTheElementsShow(pixels: [..] *u32)
{
    var runs = Swag.tilesOf(pixels, 16, 4, 4).runs(2)
    let a    = runs.take()
    let b    = runs.take()
    var group: Swag.TaskGroup
    group.spawn(func|const a|() { fillsBelow(a); })
    group.spawn(func|const b|() { fillsBelow(b); })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func sharesOneElement()
{
    var x:      u32
    var pixels: [4] *u32 = [ref x, ref x, ref x, ref x]
    var runs = Swag.tilesOf(pixels, 2, 1, 1).runs(2)
    let a    = runs.take()
    let b    = runs.take()
    var group:  Swag.TaskGroup
    group.spawn(func|const a|() { fillsBelow(a); })
    group.spawn(func|const b|() { fillsBelow(b); })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func choosesTheRun(pixels: [..] u32, isFirst: bool)
{
    let runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    parallel for |runs, isFirst| index in runs.count()
    {
        let run = isFirst ? runs[0] : runs[index]
        fills(run[0])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesATileOfOneRun(pixels: [..] u32)
{
    var runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    let run  = runs.take()
    parallel for |run| 4
    {
        fills(run[0])     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. Each turn has a run.
func fillsEach(pixels: [..] u32)
{
    let runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    parallel for |runs| index in runs.count()
    {
        let run = runs[index]
        for i in run.count()
        {
            let tile = run[i]
            for y in tile.count()
            {
                tile[y][0] = cast(u32, run.first() + i)
            }
        }
    }
}

// Right.
func givesEach(pixels: [..] u32)
{
    let runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    parallel for |runs| index in runs.count()
    {
        fillsRun(runs[index])
    }
}

// Right. Each task has a run, and the function keeps the last one.
func takesEach(pixels: [..] u32) fail
{
    var runs = Swag.tilesOf(pixels, 16, 4, 4).runs(4)
    var group: Swag.TaskGroup
    for 1 until runs.count()
    {
        let run = runs.take()
        group.spawn(func|run|() { fillsRun(run); })
    }

    fillsRun(runs.take())
    try group.join()
}
