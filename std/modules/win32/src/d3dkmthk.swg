#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

#foreignlib("gdi32")
using Swag

alias D3DKMT_HANDLE = u32

const KMTQAITYPE_NODEPERFDATA = 61_u32

struct D3DKMT_OPENADAPTERFROMLUID
{
    public
    {
        AdapterLuid: LUID
        hAdapter:    D3DKMT_HANDLE
    }
}

struct D3DKMT_CLOSEADAPTER
{
    public hAdapter: D3DKMT_HANDLE
}

struct D3DKMT_QUERYADAPTERINFO
{
    public
    {
        hAdapter:              D3DKMT_HANDLE
        Type:                  u32
        pPrivateDriverData:    maybe *void
        PrivateDriverDataSize: u32
    }
}

struct D3DKMT_NODE_PERFDATA
{
    public
    {
        NodeOrdinal:          u32
        PhysicalAdapterIndex: u32
        Frequency:            u64
        MaxFrequency:         u64
        MaxFrequencyOC:       u64
        Voltage:              u32
        VoltageMax:           u32
        VoltageMaxOC:         u32
        MaxTransitionLatency: u64
    }
}

#assert(#sizeof(D3DKMT_NODE_PERFDATA) == 56)

#[Foreign("gdi32", callconv: Swag.CallConv.C)]
{
    func D3DKMTOpenAdapterFromLuid(unnamed1: *D3DKMT_OPENADAPTERFROMLUID)->s32
    func D3DKMTQueryAdapterInfo(unnamed1: *const D3DKMT_QUERYADAPTERINFO)->s32
    func D3DKMTCloseAdapter(unnamed1: *const D3DKMT_CLOSEADAPTER)->s32
}
