#global private
#global #[Swag.StrictSafety]

using Core

#test
{
    parallel for #cpu || cell in Swag.grid2(6, 5)
    {
        if cell.index == 25
        {
            Swag.require(cell.wrappedIndex(-14, 16) == 5)
            Swag.require(cell.mirroredIndex(-14, 16) == 27)
            var data: [30] u32
            data[22] = 123
            Swag.require(cell.sampleOr(data, -14, 16, 77) == 77)
            Swag.require(cell.sampleOr(data, 3, -1, 77) == 123)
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
