#global private
using Swag

interface INullCoalescingProbe
{
    mtd write(value: *u64)
}

struct NullCoalescingProbe
{
    tag: u64
}

impl INullCoalescingProbe for NullCoalescingProbe
{
    mtd impl write(value: *u64)
    {
        deref value = .tag
    }
}

func probeObject(itf: INullCoalescingProbe)->maybe *void
{
    let runtimeItf = cast(*const Swag.Interface, ref itf)
    return runtimeItf.obj
}

func probeITable(itf: INullCoalescingProbe)->maybe *const void
{
    let runtimeItf = cast(*const Swag.Interface, ref itf)
    return cast(maybe *const void, runtimeItf.itable)
}

func nullInterfaceFallbackWritesThroughSelectedReceiver()->bool
{
    var value: maybe INullCoalescingProbe = null
    var fallbackProbe = NullCoalescingProbe{tag: 77}
    let fallback      = Swag.makeInterface(ref fallbackProbe, #typeof(fallbackProbe), INullCoalescingProbe)
    let selected      = value orelse fallback

    var written: u64 = 0
    selected.write(ref written)
    return written == 77 and
           probeObject(selected) == probeObject(fallback) and
           probeITable(selected) == probeITable(fallback)
}

func nonNullInterfaceWinsAndKeepsRuntimeShape()->bool
{
    var primaryProbe  = NullCoalescingProbe{tag: 11}
    var fallbackProbe = NullCoalescingProbe{tag: 22}
    let primary       = Swag.makeInterface(ref primaryProbe, #typeof(primaryProbe), INullCoalescingProbe)
    let fallback      = Swag.makeInterface(ref fallbackProbe, #typeof(fallbackProbe), INullCoalescingProbe)
    let selected      = primary orelse fallback

    var written: u64 = 0
    selected.write(ref written)
    return written == 11 and
           probeObject(selected) == probeObject(primary) and
           probeITable(selected) == probeITable(primary) and
           probeObject(selected) != probeObject(fallback)
}

#test
{
    Swag.require(nullInterfaceFallbackWritesThroughSelectedReceiver())
    Swag.require(nonNullInterfaceWinsAndKeepsRuntimeShape())
}
