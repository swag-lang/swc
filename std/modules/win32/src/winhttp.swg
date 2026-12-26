#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#foreignlib("winhttp")
using Swag

alias HINTERNET     = maybe *const void
alias INTERNET_PORT = u16

const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY           = 0
const WINHTTP_FLAG_SECURE                         = 0x00800000_u32
const WINHTTP_OPTION_REDIRECT_POLICY              = 88_u32
const WINHTTP_OPTION_DISABLE_FEATURE              = 63_u32
const WINHTTP_DISABLE_COOKIES                     = 0x00000001_u32
const WINHTTP_OPTION_MAX_HTTP_AUTOMATIC_REDIRECTS = 89_u32
const WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT     = 7_u32
const WINHTTP_OPTION_REDIRECT_POLICY_NEVER        = 0_u32
const WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP = 1_u32
const WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS       = 2_u32
const WINHTTP_QUERY_STATUS_CODE                   = 19_u32
const WINHTTP_QUERY_RAW_HEADERS_CRLF              = 22_u32
const WINHTTP_QUERY_FLAG_NUMBER                   = 0x20000000_u32

#[Foreign("winhttp", callconv: Swag.CallConv.C)]
{
    func WinHttpOpen(agent: LPCWSTR, accessType: DWORD, proxy, bypass: LPCWSTR, flags: DWORD)->HINTERNET
        where result from nothing
    func WinHttpConnect(session: HINTERNET, server: LPCWSTR, port: INTERNET_PORT, reserved: DWORD)->HINTERNET
        where result from nothing
    func WinHttpOpenRequest(connection: HINTERNET, verb, objectName, version, referrer: LPCWSTR, acceptTypes: maybe [*] const LPCWSTR, flags: DWORD)->HINTERNET
        where result from nothing
    func WinHttpSetTimeouts(handle: HINTERNET, resolveTimeout, connectTimeout, sendTimeout, receiveTimeout: s32)->BOOL
    func WinHttpSetOption(handle: HINTERNET, option: DWORD, buffer: LPVOID, length: DWORD)->BOOL
    func WinHttpSendRequest(request: HINTERNET, headers: LPCWSTR, headersLength: DWORD, optional: LPVOID, optionalLength, totalLength: DWORD, context: DWORD_PTR)->BOOL
    func WinHttpWriteData(request: HINTERNET, buffer: LPVOID, bytesToWrite: DWORD, bytesWritten: LPDWORD)->BOOL
    func WinHttpReceiveResponse(request: HINTERNET, reserved: LPVOID)->BOOL
    func WinHttpQueryHeaders(request: HINTERNET, infoLevel: DWORD, name: LPCWSTR, buffer: LPVOID, bufferLength, index: LPDWORD)->BOOL
    func WinHttpReadData(request: HINTERNET, buffer: LPVOID, bytesToRead: DWORD, bytesRead: LPDWORD)->BOOL
    func WinHttpCloseHandle(handle: HINTERNET)->BOOL
}
