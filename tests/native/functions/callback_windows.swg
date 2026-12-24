#global private
#global if #os == Swag.TargetOs.Windows

alias HANDLE     = maybe [*] const void
alias DWORD      = u32
alias BOOL       = s32
#[Swag.CallingConvention(.C)]
alias ThreadProc = func(maybe *void)->DWORD

const WAIT_OBJECT_0 = 0_u32
const INFINITE      = 0xFFFFFFFF_u32

#[Swag.Foreign("kernel32", callconv: Swag.CallConv.C)]
{
    func CreateThread(lpThreadAttributes: maybe *void, dwStackSize: u64, lpStartAddress: ThreadProc, lpParameter: maybe *void, dwCreationFlags: DWORD, lpThreadId: maybe *DWORD)->HANDLE
    func WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD)->DWORD
    func CloseHandle(handle: HANDLE)->BOOL
}

struct CallbackData
{
    value:    u64
    observed: u64
}

#[Swag.CallingConvention(.C)]
func threadCallback(param: maybe *void)->DWORD
{
    let data = cast(*CallbackData, unwrap param)
    data.observed = data.value
    return 0
}

#test
{
    var data: CallbackData
    data.value = 0x12345678AABBCCDD_u64

    let callback: ThreadProc = ref threadCallback

    var id     = 0_u32
    let thread = CreateThread(null, 0, callback, ref data, 0, ref id)
    Swag.require(thread != null)

    let waitRes  = WaitForSingleObject(thread, INFINITE)
    let closeRes = CloseHandle(thread)

    Swag.require(waitRes == WAIT_OBJECT_0)
    Swag.require(closeRes != 0)
    Swag.require(data.observed == data.value)
}
