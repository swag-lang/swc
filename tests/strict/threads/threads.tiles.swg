#global #[Swag.StrictSafety]
#global private
using Core

// A turn writes the tile that 'Swag.tilesOf' gives to its index, and nothing else of the storage.

func fills(tile: Swag.Tile!{u32}, value: u32)
{
    for y in tile.count()
    {
        for ref pixel in tile[y]
        {
            deref pixel = value
        }
    }
}

func fillsByAddress(tile: *const Swag.Tile!{u32})
{
    tile[0][0] = 1
}

func writesTheSameTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| 4
    {
        let row = tiles[0][1]
        row[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheSameTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| 4
    {
        let tile = tiles[0]
        fills(tile, 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheAddressOfTheSameTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| 4
    {
        let tile = tiles[0]
        fillsByAddress(ref tile)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesOneOfTwo(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count()
    {
        var tile = tiles[index]
        if index == 2 { tile = tiles[0]; }
        fills(tile, 1)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func readsTheNextTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count() - 1
    {
        let row = tiles[index][0]
        row[0] = tiles[index + 1][0][0]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func readsTheStorage(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, pixels| index in tiles.count()
    {
        let row = tiles[index][0]
        row[0] = pixels[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesItToTwoTasks(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    let tile  = tiles[0]
    var group: Swag.TaskGroup
    group.spawn(func|tile|() { fills(tile, 1); })
    group.spawn(func|tile|() { fills(tile, 2); })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func keepsAnotherOne(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| 4
    {
        let all  = tiles
        let tile = all[0]     // swc-expected-error {{strict_err_shared_write}}
        fills(tile, 1)
    }
}

func choosesTheTile(pixels: [..] u32, isFirst: bool)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, isFirst| index in tiles.count()
    {
        let tile = isFirst ? tiles[0] : tiles[index]
        fillsTheTile(tile)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func givesTheTileItChooses(pixels: [..] u32, isFirst: bool)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, isFirst| index in tiles.count()
    {
        fillsTheTile(isFirst ? tiles[0] : tiles[index])     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesARowOfTheTileItChooses(pixels: [..] u32, isFirst: bool)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, isFirst| index in tiles.count()
    {
        let row = (isFirst ? tiles[0] : tiles[index])[0]
        row[0] = 1     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writesATileThroughAPointer(pixels: [..] u32, isFirst: bool)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, isFirst| index in tiles.count()
    {
        var one = tiles[index]
        var two = tiles[index]
        let way = isFirst ? ref one : ref two
        deref way = tiles[0]
        fillsTheTile(one)     // swc-expected-error {{strict_err_shared_write}}
    }
}

struct RowOfATile
{
    row: [..] u32
}

func fillsTheTile(tile: Swag.Tile!{u32})
{
    let row = tile[0]
    row[0] = 1
}

func fillsTheRow(part: RowOfATile)
{
    let row = part.row
    row[0] = 1
}

func givesARowInAStruct(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| tiles.count()
    {
        let tile = tiles[0]
        let part = RowOfATile{tile[1]}
        fillsTheRow(part)     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right. Both are the tile of the turn.
func choosesItsOwnTile(pixels: [..] u32, isFirst: bool)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles, isFirst| index in tiles.count()
    {
        let tile = tiles[index]
        fillsTheTile(isFirst ? tile : tiles[index])
    }
}

// Right.
func givesItsRowInAStruct(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count()
    {
        let tile = tiles[index]
        fillsTheRow(RowOfATile{tile[1]})
    }
}

// Right.
func writesItsTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count()
    {
        let tile = tiles[index]
        for y in tile.count()
        {
            let row = tile[y]
            row[0] = cast(u32, index)
        }
    }
}

// Right.
func givesItsTile(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count()
    {
        let tile = tiles[index]
        fills(tile, cast(u32, index))
        fillsByAddress(ref tile)
    }
}

// Right.
func givesItsTileAtOnce(pixels: [..] u32)
{
    let tiles = Swag.tilesOf(pixels, 16, 4, 4)
    parallel for |tiles| index in tiles.count()
    {
        fills(tiles[index], cast(u32, index))
    }
}
