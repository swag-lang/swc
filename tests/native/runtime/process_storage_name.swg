#global #[Swag.StrictSafety]
#global private

func requireStorageName(processId, key: u32, expected: string)
{
    let name = Swag.testWindowsProcessStorageName(processId, key)
    for byte, index in expected
    {
        Swag.require(name[index] == cast(u16, byte))
    }

    Swag.require(name[expected.count] == 0)
    Swag.require(name[expected.count + 1] == 0)
}

#test
{
    requireStorageName(0, 0, "Local\\Swag.Rt.0.0")
    requireStorageName(0x0000_0A02, 0x000F_F000, "Local\\Swag.Rt.a02.ff000")
    requireStorageName(Swag.U32.Max, Swag.U32.Max, "Local\\Swag.Rt.ffffffff.ffffffff")
}
