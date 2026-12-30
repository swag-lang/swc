#global if #os == Swag.TargetOs.Windows or #command == Swag.CompilerCommand.Test
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Swag

// Writes the zero-terminated name of the Windows section shared by artifacts of one process.
// Forming it uses a local buffer, including when a value-borrow guard is opening its own section.
internal func __windowsProcessStorageName(processId, key: u32)->[64] u16
{
    const Prefix = "Local\\Swag.Rt."
    const Digits = "0123456789abcdef"
    #assert(Prefix.count + 8 + 1 + 8 + 1 <= 64)

    var name: [64] u16
    for c, index in Prefix
    {
        name[index] = cast(u16, c)
    }

    var length = Prefix.count
    for value, index in [processId, key]
    {
        if index != 0
        {
            name[length] = cast(u16, '.')
            length += 1
        }

        var shift = 28_s32
        var seen = false
        while shift >= 0
        {
            let digit = (value >> cast(u32, shift)) & 0xF
            if digit != 0 or seen or shift == 0
            {
                seen = true
                name[length] = cast(u16, Digits[digit])
                length += 1
            }

            shift -= 4
        }
    }

    name[length] = 0
    return name
}

#static if #command == Swag.CompilerCommand.Test
{
    #[Swag.NoDoc]
    func testWindowsProcessStorageName(processId, key: u32)->[64] u16 => __windowsProcessStorageName(processId, key)
}
