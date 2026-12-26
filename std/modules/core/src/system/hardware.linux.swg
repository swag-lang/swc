#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Hardware
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Returns the logical processor count permitted by the calling thread's Linux affinity mask.
//
// Returns one if the operating system cannot resolve the mask. CPU bandwidth quotas do not
// change affinity and are not reflected in this count.
func processorCount()->u32
{
    var mask: [1024] u8
    #[Swag.Trusted("The system writes no more than the bytes of the mask")]
    {
        if Linux.sched_getaffinity(0, mask.count, mask) != 0
        {
            return 1
        }
    }

    var count = 0_u32
    for byte in mask
    {
        count += Math.countOnes(byte)
    }

    return count == 0 ? 1 : count
}

// Returns the first non-loopback six-byte adapter address packed into the low bytes, or zero if unavailable.
//
// The first address byte occupies the least significant byte. Enumeration order is chosen by
// the operating system; this is not a stable machine identity and virtual adapters can be returned.
func macAddress()->u64
{
    var first: maybe *Linux.ifaddrs
    #[Swag.Trusted("The system writes one address, and its list stays whole until this function gives it back")]
    {
        if Linux.getifaddrs(ref first) != 0 or not first
        {
            return 0
        }

        defer Linux.freeifaddrs(unwrap first)
        var current = first
        while current
        {
            let adapter = current
            current = adapter.ifa_next
            if (adapter.ifa_flags & Linux.IFF_LOOPBACK) != 0 or not adapter.ifa_addr
            {
                continue
            }

            let address = adapter.ifa_addr
            if address.sa_family != Linux.AF_PACKET
            {
                continue
            }

            // The family says which record starts with this one.
            let packed = packAddress(deref cast(*const Linux.sockaddr_ll, cast(*const void, address)))
            if packed != 0
            {
                return packed
            }
        }
    }

    return 0
}

// Packs an address of six bytes, or gives zero for another one.
private func packAddress(link: Linux.sockaddr_ll)->u64
{
    if link.sll_halen != 6
    {
        return 0
    }

    var result = 0_u64
    for i in 6
    {
        result |= cast(u64, link.sll_addr[i]) << (i * 8)
    }

    return result
}
