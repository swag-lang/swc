#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#foreignlib("wtsapi32")

const WTS_SESSION_LOCK        = 0x7_u32
const NOTIFY_FOR_THIS_SESSION = 0_u32

#[Swag.Foreign("wtsapi32", callconv: Swag.CallConv.C)]
{
    func WTSRegisterSessionNotification(hWnd: HWND, dwFlags: DWORD)->BOOL
    func WTSUnRegisterSessionNotification(hWnd: HWND)->BOOL
}
