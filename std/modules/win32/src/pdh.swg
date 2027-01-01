#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

#foreignlib("pdh")
using Swag

#[Swag.Strict]
{
    alias PDH_HQUERY   = maybe *const void
    alias PDH_HCOUNTER = maybe *const void
}

const PDH_FMT_DOUBLE   = 0x00000200_u32
const PDH_FMT_NOCAP100 = 0x00008000_u32

// The value is a union of several formats; only the one of [[PDH_FMT_DOUBLE]] is declared.
struct PDH_FMT_COUNTERVALUE
{
    public
    {
        CStatus:     DWORD
        doubleValue: f64
    }
}

#assert(#sizeof(PDH_FMT_COUNTERVALUE) == 16)

#[Foreign("pdh", callconv: Swag.CallConv.C)]
{
    func PdhOpenQueryW(szDataSource: maybe *const u16, dwUserData: u64, phQuery: *PDH_HQUERY)->LONG
    func PdhAddEnglishCounterW(hQuery: PDH_HQUERY, szFullCounterPath: *const u16, dwUserData: u64, phCounter: *PDH_HCOUNTER)->LONG
    func PdhCollectQueryData(hQuery: PDH_HQUERY)->LONG
    func PdhGetFormattedCounterValue(hCounter: PDH_HCOUNTER, dwFormat: DWORD, lpdwType: maybe *DWORD, pValue: *PDH_FMT_COUNTERVALUE)->LONG
    func PdhCloseQuery(hQuery: PDH_HQUERY)->LONG
}
