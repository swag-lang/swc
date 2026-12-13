#global public
#global namespace StrConv

// Words [[Core.StrConv.toDisplaySize]] spells a size with, English by default.
//
// An application speaking another language passes its own, such as `Ko`, `Mo` and `Go` in French.
struct DisplaySizeUnits
{
    public
    {
        byte:  string = "byte"      // A size of exactly one byte.
        bytes: string = "bytes"     // Any other count of bytes.
        kilo:  string = "KB"        // 1024 bytes.
        mega:  string = "MB"        // 1024 kilobytes.
        giga:  string = "GB"        // 1024 megabytes.
        tera:  string = "TB"        // 1024 gigabytes.
    }
}

// Returns the size `value`, in bytes, as a whole number of the largest 1024-based unit it reaches.
//
// The units are spelled by `units`: `bytes` (`byte` for one), `KB`, `MB`, `GB` and `TB` by
// default, and the division truncates: 1536 bytes give `"1 KB"`. See [[Core.Format.byteSize]] for
// a size with fractional digits.
func toDisplaySize(value: u64, units: DisplaySizeUnits = {})->String
{
    var size = value
    if size == 1
    {
        return Format.toString("1 %", units.byte)
    }

    if size < 1024
    {
        return Format.toString("% %", size, units.bytes)
    }

    for unit in [units.kilo, units.mega, units.giga]
    {
        size /= 1024
        if size < 1024
        {
            return Format.toString("% %", size, unit)
        }
    }

    size /= 1024
    return Format.toString("% %", size, units.tera)
}

// Returns the bit rate `value`, in bits per second, as a whole number of the largest 1000-based unit it reaches.
//
// The units are spelled `bps`, `Kbps`, `Mbps` and `Gbps`, and the division truncates.
func toDisplayBitrate(value: u64)->String
{
    var rate = value
    if rate < 1000
    {
        return Format.toString("% bps", rate)
    }

    rate /= 1000
    if rate < 1000
    {
        return Format.toString("% Kbps", rate)
    }

    rate /= 1000
    if rate < 1000
    {
        return Format.toString("% Mbps", rate)
    }

    rate /= 1000
    return Format.toString("% Gbps", rate)
}

// Returns the duration `ms`, in milliseconds, as days, hours, minutes and seconds, such as `"1d 2h 3m 4s"`.
//
// Leading units that are zero are left out, and the milliseconds are truncated.
func toDisplayDuration(ms: u64)->String
{
    let seconds = ms / 1000
    let days    = seconds / 86400
    let hours   = (seconds % 86400) / 3600
    let minutes = (seconds % 3600) / 60
    let secs    = seconds % 60

    if days > 0
    {
        return Format.toString("%d %h %m %s", days, hours, minutes, secs)
    }

    if hours > 0
    {
        return Format.toString("%h %m %s", hours, minutes, secs)
    }

    if minutes > 0
    {
        return Format.toString("%m %s", minutes, secs)
    }

    return Format.toString("%s", secs)
}
