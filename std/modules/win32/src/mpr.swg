#global #[Swag.StrictSafety]
#global export

#foreignlib("mpr")

namespace Win32Priv
{
    #[Swag.Foreign("mpr", callconv: Swag.CallConv.C)]
    {
        func WNetGetConnectionW(lpLocalName: LPCWSTR, lpRemoteName: LPWSTR, lpnLength: *DWORD)->DWORD
    }
}

const ERROR_CONNECTION_UNAVAIL = 1201_u32

// Writes into `lpRemoteName` the name of the share that the drive `lpLocalName` is connected to, and
// returns the status. `lpLocalName` ends with a zero.
#[Swag.Trusted("The system reads a text that ends with a zero, writes no more than the length says, and keeps no address"),
  Swag.NeedsTrust("The drive must end with a zero, and 'lpRemoteName' must hold 'lpnLength' characters")]
func WNetGetConnectionW(lpLocalName: LPCWSTR, lpRemoteName: LPWSTR, lpnLength: *DWORD)->DWORD
{
    return Win32Priv.WNetGetConnectionW(lpLocalName, lpRemoteName, lpnLength)
}
