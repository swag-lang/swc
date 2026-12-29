#global #[Swag.StrictSafety]
#global if Core.WINDOWS

using Core, Win32

namespace WinFsp
{
    // The drive letters the current user keeps for network mappings, even disconnected ones;
    // `U32.Max` when the registry cannot be read.
    private func rememberedNetworkDriveMask()->u32
    {
        var currentUser: HKEY = null
        #[Swag.Trusted("The system writes the handle of the key in the variable, and reads nothing else")]
        {
            if RegOpenCurrentUser(KEY_READ, ref currentUser) != 0
            {
                return Swag.U32.Max
            }
        }

        #[Swag.Trusted("This closes the key that was just opened, once")]
        defer discard RegCloseKey(currentUser)

        var result = 0_u32
        for index in 26
        {
            let subkey        = Utf16.toZeroTerminated(Format.toString("Network\\%", cast(rune, ('A' + index))))
            var mapping: HKEY = null
            var status: s32
            #[Swag.Trusted("The name ends with a zero, and the key that is opened is closed at once")]
            {
                status = RegOpenKeyExW(currentUser, subkey.storage(), 0, KEY_READ, ref mapping)
                if status == 0
                {
                    discard RegCloseKey(mapping)
                }
            }

            if status == 0
            {
                result |= 1_u32 << index
            }
            else if status != ERROR_FILE_NOT_FOUND
            {
                return Swag.U32.Max
            }
        }

        return result
    }

    // Returns the uppercase drive letters available for a new WinFsp mount point.
    //
    // Letters used by a logical drive or a remembered network mapping are omitted. An empty
    // array means Windows could not enumerate one of those sources reliably.
    func availableDriveLetters()->Array!{rune}
    {
        var result: #returntype
        var logical: u32
        #[Swag.Trusted("'GetLogicalDrives' takes nothing and returns a number")]
        {
            logical = GetLogicalDrives()
        }

        if not logical
        {
            return result
        }

        let unavailable = logical | rememberedNetworkDriveMask()
        result.reserve(26)
        for index in 26 where (unavailable & (1_u32 << index)) == 0
        {
            result.add(cast(rune, ('A' + index)))
        }

        return result
    }
}

// Maps the available Windows drive letters to the host-neutral destination contract.
func availableMountDestinationsNative()->Array!{MountDestination}
{
    var result: #returntype
    let available = WinFsp.availableDriveLetters()
    result.reserve(available.count)

    // Windows keeps A and B for floppies and C for the system disk, so the letters a user
    // normally expects come first and the unusual ones remain available at the end.
    for letter in available where letter >= 'D'
    {
        let name = Format.toString("%:", letter)
        result.add(MountDestination{name, name})
    }

    for letter in available where letter < 'D'
    {
        let name = Format.toString("%:", letter)
        result.add(MountDestination{name, name})
    }

    return result
}
