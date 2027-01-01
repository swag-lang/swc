#global if #os == Swag.TargetOs.Windows
#global namespace Hardware
#global #[Swag.StrictSafety]

using Win32

internal struct ProcessorClockState
{
    query:   PDH_HQUERY
    clock:   PDH_HCOUNTER
    busy:    PDH_HCOUNTER
    opened:  bool
    started: bool     // A first collection gives the next ones their start.
}

internal impl ProcessorClockState
{
    mtd opDrop()
    {
        if .query
        {
            #[Swag.Trusted("The query is open, and nothing uses it after this")]
            discard PdhCloseQuery(.query)
            .query = null
        }
    }

    mtd sample()->ClockSpeed
    {
        if not .opened
        {
            .opened = true
            .open()
        }

        if not .query
        {
            return {}
        }

        var status: LONG
        #[Swag.Trusted("The query is open")]
        {
            status = PdhCollectQueryData(.query)
        }

        if status != 0 or not .started
        {
            .started = status == 0
            return {}
        }

        return {ratio: cast(f32, counterValue(.clock) / 100), load: cast(f32, Math.clamp(counterValue(.busy) / 100, 0, 1))}
    }

    private mtd open()
    {
        #[Swag.Trusted("The system writes one handle for each call, and the paths end with a zero")]
        {
            if PdhOpenQueryW(null, 0, ref .query) != 0
            {
                .query = null
                return
            }

            let clock = Utf16.toZeroTerminated("\\Processor Information(_Total)\\% Processor Performance")
            let busy  = Utf16.toZeroTerminated("\\Processor Information(_Total)\\% Processor Time")
            if PdhAddEnglishCounterW(.query, unwrap clock.buffer, 0, ref .clock) != 0 or PdhAddEnglishCounterW(.query, unwrap busy.buffer, 0, ref .busy) != 0
            {
                discard PdhCloseQuery(.query)
                .query = null
            }
        }
    }
}

private func counterValue(counter: PDH_HCOUNTER)->f64
{
    var value:  PDH_FMT_COUNTERVALUE
    var status: LONG
    #[Swag.Trusted("The counter belongs to an open query, and the system writes one value")]
    {
        status = PdhGetFormattedCounterValue(counter, PDH_FMT_DOUBLE | PDH_FMT_NOCAP100, null, ref value)
    }

    return status == 0 and value.CStatus <= 1 ? value.doubleValue : 0
}

// Returns the clock of the graphics processor whose adapter has the locally unique identifier `luid`, over its highest one.
//
// Returns zeros when the driver does not tell, or when no adapter has this identifier.
public func graphicsClock(luid: u64)->ClockSpeed
{
    var adapter = D3DKMT_OPENADAPTERFROMLUID{AdapterLuid: {cast #wrap (u32, luid), cast #bit (s32, cast #wrap (u32, luid >> 32))}}
    #[Swag.Trusted("The system reads and writes each record within its size, and the adapter closes once")]
    {
        if not luid or D3DKMTOpenAdapterFromLuid(ref adapter) != 0
        {
            return {}
        }

        let closing = D3DKMT_CLOSEADAPTER{adapter.hAdapter}
        defer discard D3DKMTCloseAdapter(ref closing)

        // The first node of an adapter is its graphics engine.
        var node: D3DKMT_NODE_PERFDATA
        let query = D3DKMT_QUERYADAPTERINFO{adapter.hAdapter, KMTQAITYPE_NODEPERFDATA, ref node, #sizeof(D3DKMT_NODE_PERFDATA)}
        if D3DKMTQueryAdapterInfo(ref query) != 0 or not node.MaxFrequency
        {
            return {}
        }

        return {ratio: cast(f32, cast(f64, node.Frequency) / cast(f64, node.MaxFrequency))}
    }
}
