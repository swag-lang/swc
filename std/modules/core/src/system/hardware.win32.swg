#global if WINDOWS
#global public
#global namespace Hardware
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Returns the number of logical processors of the machine, in all its processor groups.
func processorCount()->u32
{
    const AllProcessorGroups = 0xFFFF
    var count: u32
    #[Swag.Trusted("The system counts its processors and touches no memory of the program")]
    {
        count = cast(u32, GetActiveProcessorCount(AllProcessorGroups))
    }

    return count ? count : cast(u32, Env.g_SysInfo.dwNumberOfProcessors)
}

// Returns the first adapter MAC address packed into the low bytes, or zero when unavailable.
func macAddress()->u64
{
    var info:   [16] IP_ADAPTER_INFO
    var length: DWORD = #sizeof(info)
    #[Swag.Trusted("The system writes no more than this count of bytes")]
    {
        if GetAdaptersInfo(ref info, ref length) != 0
        {
            return 0
        }
    }

    return Math.readLittleEndian!{u64}(info[0].address, 0)
}
