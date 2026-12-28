#global private

using Core

#test
{
    parallel for #cpu || cell in Swag.grid2(6, 5)
    {
        if cell.index == 25
        {
            Swag.require(cell.wrappedIndex(-14, 16) == 5)
            Swag.require(cell.mirroredIndex(-14, 16) == 27)
        }
    }

    parallel for #cpu || singleton in Swag.grid2(1, 1)
    {
        Swag.require(singleton.wrappedIndex(Swag.S32.Min, Swag.S32.Max) == 0)
        Swag.require(singleton.mirroredIndex(Swag.S32.Max, Swag.S32.Min) == 0)
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    verifyGridBorderDevice(device)
}
