#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    let grid = ViewportTileGrid.create({900, 600}, {400, 480, 600, 240})
    Swag.require(grid.firstColumn == 0 and grid.endColumn == 2)
    Swag.require(grid.firstRow == 0 and grid.endRow == 2)
    Swag.require(grid.bounds(1, 1) == Math.Rectangle{512, 512, 388, 88})

    let outside = ViewportTileGrid.create({900, 600}, {920, 400, 80, 120})
    Swag.require(outside.firstColumn == outside.endColumn)
    Swag.require(ViewportTileGrid.capacity({0, 100}) == 0)

    var cache: ViewportTileCache!{s32}
    let first  = grid.bounds(0, 0)
    let second = grid.bounds(1, 0)
    var a      = 1_s32
    var b      = 2_s32
    discard cache.add(first, #move a)
    discard cache.add(second, #move b)
    cache.begin()
    Swag.require(deref (unwrap cache.find(first)) == 1)
    cache.trim(1)
    Swag.require(cache.count() == 1 and cache.find(second) == null)
    cache.clear()
    Swag.require(cache.count() == 0)
}
