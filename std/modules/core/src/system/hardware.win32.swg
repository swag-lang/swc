#global if WINDOWS
#global public
#global namespace Hardware
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Returns the number of logical processors available to the process.
func processorCount()->u32 => cast(u32, Env.g_SysInfo.dwNumberOfProcessors)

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
