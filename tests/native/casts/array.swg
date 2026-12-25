#global private

#test
{
    var x: [2, 2] s32 = [[1, 2], [3, 4]]
    Swag.require(x[0, 0] == 1)
    Swag.require(x[0, 1] == 2)
    Swag.require(x[1, 0] == 3)
    Swag.require(x[1, 1] == 4)
}

#test
{
    const x: [2, 2] s32 = [[5, 6], [7, 8]]
    Swag.require(x[0, 0] == 5)
    Swag.require(x[0, 1] == 6)
    Swag.require(x[1, 0] == 7)
    Swag.require(x[1, 1] == 8)
}

union Cell
{
    integer: s32
    real:    f32
}

// One value fills every leaf of an array of arrays, whatever its elements hold.
#test
{
    const value: Cell         = Cell{integer: 7}
    const cells: [2] [3] Cell = value
    const plain: [2] [3] s32  = 9
    let cellsCopy = cells
    let plainCopy = plain
    for i in 2
    {
        for j in 3
        {
            Swag.require(cellsCopy[i][j].integer == 7)
            Swag.require(plainCopy[i][j] == 9)
        }
    }
}

#test
{
    const cells: [2, 2] Cell = [[Cell{integer: 1}, Cell{integer: 2}], [Cell{integer: 3}, Cell{integer: 4}]]
    let copy = cells
    Swag.require(copy[0, 0].integer == 1)
    Swag.require(copy[0, 1].integer == 2)
    Swag.require(copy[1, 0].integer == 3)
    Swag.require(copy[1, 1].integer == 4)
}
