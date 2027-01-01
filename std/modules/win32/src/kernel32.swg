#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#foreignlib("kernel32")
using Swag

alias ATOM           = u16
alias HANDLE         = maybe *const void
alias HGLOBAL        = HANDLE
alias HLOCAL         = HANDLE
alias HINSTANCE      = HANDLE
alias HMODULE        = HANDLE
alias LRESULT        = s64
alias WORD           = u16
alias DWORD          = u32
alias BOOL           = s32
alias BOOLEAN        = u8
alias BYTE           = u8
alias LPBYTE         = maybe *BYTE
alias LONG           = s32
alias ULONG          = u32
alias LPVOID         = maybe [*] void
alias LPCVOID        = maybe [*] const void
alias LPCSTR         = maybe [*] const u8
alias PCSTR          = maybe [*] const u8
alias LPCWSTR        = maybe [*] const u16
alias PCWSTR         = maybe [*] const u16
alias LPCTSTR        = maybe [*] const u16
alias LPDWORD        = maybe *DWORD
alias DWORD_PTR      = u64
alias ULONG_PTR      = u64
alias UINT           = u32
alias INT            = s32
alias SHORT          = s16
alias USHORT         = u16
alias LARGE_INTEGER  = s64
alias ULARGE_INTEGER = u64
alias DWORD64        = u64
alias ULONG64        = u64

const LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR = 0x00000100_u32
const LOAD_LIBRARY_SEARCH_DEFAULT_DIRS = 0x00001000_u32
alias PLONG                  = maybe *LONG
alias LONG_PTR               = s64
alias CHAR                   = u8
alias WCHAR                  = u16
alias LPSTR                  = maybe [*] CHAR
alias LPWSTR                 = maybe [*] WCHAR
alias LPCH                   = maybe [*] CHAR
alias LPWCH                  = maybe [*] WCHAR
alias SIZE_T                 = u64
alias va_list                = maybe [*] u8

#[Swag.CallingConvention(.C)]
alias LPTHREAD_START_ROUTINE = func(maybe *void)->DWORD
#[Swag.CallingConvention(.C)]
alias WAITORTIMERCALLBACK    = func(maybe *void, BOOL)

const STD_INPUT_HANDLE      = cast #bit (DWORD, -10)
const STD_OUTPUT_HANDLE     = cast #bit (DWORD, -11)
const STD_ERROR_HANDLE      = cast #bit (DWORD, -12)
const ATTACH_PARENT_PROCESS = cast #bit (DWORD, -1)

const FALSE = 0
const TRUE  = 1

const CREATE_WAITABLE_TIMER_HIGH_RESOLUTION = 0x00000002_u32
const TIMER_MODIFY_STATE = 0x0002_u32
const SYNCHRONIZE        = 0x00100000_u32

const MEM_COMMIT                        = 0x1000_u32
const MEM_RESERVE                       = 0x2000_u32
const MEM_RELEASE                       = 0x8000_u32
const PROCESS_QUERY_LIMITED_INFORMATION = 0x1000_u32
const THREAD_QUERY_LIMITED_INFORMATION  = 0x0800_u32

const CSTR_EQUAL = 2

const FOREGROUND_BLUE      = 0x0001
const FOREGROUND_GREEN     = 0x0002
const FOREGROUND_RED       = 0x0004
const FOREGROUND_INTENSITY = 0x0008
const FOREGROUND_MASK      = 0x000F
const BACKGROUND_BLUE      = 0x0010
const BACKGROUND_GREEN     = 0x0020
const BACKGROUND_RED       = 0x0040
const BACKGROUND_INTENSITY = 0x0080
const BACKGROUND_MASK      = 0x00F0

const FILE_SHARE_READ                    = 0x00000001
const FILE_SHARE_WRITE                   = 0x00000002
const FILE_SHARE_DELETE                  = 0x00000004
const DELETE = 0x00010000_u32
const FILE_RENAME_FLAG_REPLACE_IF_EXISTS = 0x00000001_u32
const FILE_RENAME_FLAG_POSIX_SEMANTICS   = 0x00000002_u32

const FILE_ATTRIBUTE_READONLY              = 0x00000001
const FILE_ATTRIBUTE_HIDDEN                = 0x00000002
const FILE_ATTRIBUTE_SYSTEM                = 0x00000004
const FILE_ATTRIBUTE_DIRECTORY             = 0x00000010
const FILE_ATTRIBUTE_ARCHIVE               = 0x00000020
const FILE_ATTRIBUTE_DEVICE                = 0x00000040
const FILE_ATTRIBUTE_NORMAL                = 0x00000080
const FILE_ATTRIBUTE_TEMPORARY             = 0x00000100
const FILE_ATTRIBUTE_SPARSE_FILE           = 0x00000200
const FILE_ATTRIBUTE_REPARSE_POINT         = 0x00000400
const FILE_ATTRIBUTE_COMPRESSED            = 0x00000800
const FILE_ATTRIBUTE_OFFLINE               = 0x00001000
const FILE_ATTRIBUTE_NOT_CONTENT_INDEXED   = 0x00002000
const FILE_ATTRIBUTE_ENCRYPTED             = 0x00004000
const FILE_ATTRIBUTE_INTEGRITY_STREAM      = 0x00008000
const FILE_ATTRIBUTE_VIRTUAL               = 0x00010000
const FILE_ATTRIBUTE_NO_SCRUB_DATA         = 0x00020000
const FILE_ATTRIBUTE_EA                    = 0x00040000
const FILE_ATTRIBUTE_PINNED                = 0x00080000
const FILE_ATTRIBUTE_UNPINNED              = 0x00100000
const FILE_ATTRIBUTE_RECALL_ON_OPEN        = 0x00040000
const FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS = 0x00400000

const FSCTL_SET_SPARSE        = 0x000900C4_u32
const FSCTL_QUERY_USN_JOURNAL = 0x000900F4_u32
const FSCTL_ENUM_USN_DATA     = 0x000900B3_u32
const FSCTL_READ_USN_JOURNAL  = 0x000900BB_u32
const FSCTL_READ_UNPRIVILEGED_USN_JOURNAL = 0x000903AB_u32

// Input to FSCTL_ENUM_USN_DATA on NTFS.
struct MFT_ENUM_DATA_V0
{
    public
    {
        StartFileReferenceNumber: u64
        LowUsn:  s64
        HighUsn: s64
    }
}

// Input to FSCTL_READ_USN_JOURNAL for NTFS 64-bit file references.
struct READ_USN_JOURNAL_DATA_V0
{
    public
    {
        StartUsn:          s64     // First journal position to read.
        ReasonMask:        u32     // Selects matching USN reason flags.
        ReturnOnlyOnClose: u32     // Restricts records to handle closure when nonzero.
        Timeout:           u64     // Wait interval in seconds when waiting for more records.
        BytesToWaitFor:    u64     // Bytes to wait for at the end of the journal, zero for polling.
        UsnJournalID:      u64     // Identity of the journal returned by FSCTL_QUERY_USN_JOURNAL.
    }
}

// Output of FSCTL_QUERY_USN_JOURNAL.
struct USN_JOURNAL_DATA_V0
{
    public
    {
        UsnJournalID:    u64
        FirstUsn:        s64
        NextUsn:         s64
        LowestValidUsn:  s64
        MaxUsn:          s64
        MaximumSize:     u64
        AllocationDelta: u64
    }
}

const GENERIC_READ          = 0x80000000
const GENERIC_WRITE         = 0x40000000
const GENERIC_EXECUTE       = 0x20000000
const GENERIC_ALL           = 0x10000000
const FILE_READ_ATTRIBUTES  = 0x0080
const FILE_WRITE_ATTRIBUTES = 0x0100
const FILE_LIST_DIRECTORY   = 0x0001
const FILE_TRAVERSE         = 0x0020

const FILE_FLAG_BACKUP_SEMANTICS   = 0x02000000
const FILE_FLAG_OVERLAPPED         = 0x40000000
const FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000
const VOLUME_NAME_NONE             = 4_u32

const PAGE_READONLY  = 0x02
const PAGE_READWRITE = 0x04
const PAGE_WRITECOPY = 0x08

const FILE_MAP_COPY  = 0x0001
const FILE_MAP_WRITE = 0x0002
const FILE_MAP_READ  = 0x0004

const FILE_NOTIFY_CHANGE_FILE_NAME   = 0x00000001
const FILE_NOTIFY_CHANGE_DIR_NAME    = 0x00000002
const FILE_NOTIFY_CHANGE_ATTRIBUTES  = 0x00000004
const FILE_NOTIFY_CHANGE_SIZE        = 0x00000008
const FILE_NOTIFY_CHANGE_LAST_WRITE  = 0x00000010
const FILE_NOTIFY_CHANGE_LAST_ACCESS = 0x00000020
const FILE_NOTIFY_CHANGE_CREATION    = 0x00000040
const FILE_NOTIFY_CHANGE_SECURITY    = 0x00000100

const FILE_ACTION_ADDED            = 0x00000001
const FILE_ACTION_REMOVED          = 0x00000002
const FILE_ACTION_MODIFIED         = 0x00000003
const FILE_ACTION_RENAMED_OLD_NAME = 0x00000004
const FILE_ACTION_RENAMED_NEW_NAME = 0x00000005

const FILE_BEGIN               = 0_u32
const FILE_CURRENT             = 1_u32
const FILE_END                 = 2_u32
const INVALID_FILE_SIZE        = cast #bit (DWORD, -1)
const INVALID_SET_FILE_POINTER = cast #bit (DWORD, -1)
const INVALID_FILE_ATTRIBUTES  = cast #bit (DWORD, -1)

const CREATE_NEW        = 1_u32
const CREATE_ALWAYS     = 2_u32
const OPEN_EXISTING     = 3_u32
const OPEN_ALWAYS       = 4_u32
const TRUNCATE_EXISTING = 5_u32

const INVALID_HANDLE_VALUE    = cast(HANDLE, cast #bit (u64, -1_s64))
const CONSOLE_TEXTMODE_BUFFER = 1_u32
const MAX_PATH                = 260
const DRIVE_NO_ROOT_DIR       = 1
const DRIVE_REMOTE            = 4
const SEM_FAILCRITICALERRORS  = 1_u32
const LOCALE_NAME_MAX_LENGTH  = 85
const INFINITE                = 0xFFFFFFFF
const CREATE_SUSPENDED        = 0x00000004
const MAXIMUM_WAIT_OBJECTS    = 64_u32

// Returned by [[Win32.TlsAlloc]] when no TLS index can be allocated.
const TLS_OUT_OF_INDEXES = 0xFFFFFFFF_u32

const CREATE_UNICODE_ENVIRONMENT = 0x00000400
const CREATE_NO_WINDOW = 0x08000000

const STARTF_USESHOWWINDOW = 0x00000001
const STARTF_USESTDHANDLES = 0x00000100

const MOVEFILE_REPLACE_EXISTING = 0x00000001
const MOVEFILE_COPY_ALLOWED     = 0x00000002

const HANDLE_FLAG_INHERIT   = 0x00000001
const HANDLE_FLAG_PROTECT_FROM_CLOSE = 0x00000002
const DUPLICATE_SAME_ACCESS = 0x00000002

const FORMAT_MESSAGE_ALLOCATE_BUFFER = 0x00000100
const FORMAT_MESSAGE_IGNORE_INSERTS  = 0x00000200
const FORMAT_MESSAGE_FROM_STRING     = 0x00000400
const FORMAT_MESSAGE_FROM_HMODULE    = 0x00000800
const FORMAT_MESSAGE_FROM_SYSTEM     = 0x00001000
const FORMAT_MESSAGE_ARGUMENT_ARRAY  = 0x00002000
const FORMAT_MESSAGE_MAX_WIDTH_MASK  = 0x000000FF

const LANG_ENGLISH    = 0x09
const SUBLANG_DEFAULT = 0x01
func MAKELANGID(p, s: WORD)->u16 => (s << 10) | p

const WAIT_OBJECT_0      = 0x00000000
const WAIT_ABANDONED     = 0x00000080
const EVENT_MODIFY_STATE = 0x0002_u32

const WAIT_TIMEOUT = 0x00000102
const WAIT_FAILED  = 0xFFFFFFFF

const THREAD_PRIORITY_LOWEST       = -2
const THREAD_PRIORITY_BELOW_NORMAL = -1
const THREAD_PRIORITY_NORMAL       = 0
const THREAD_PRIORITY_ABOVE_NORMAL = 1
const THREAD_PRIORITY_HIGHEST      = 2
const THREAD_PRIORITY_ERROR_RETURN = 0x7FFFFFFF

func LOWORD(l: u64)->u32 => cast(u32, (l & 0xFFFF))
func HIWORD(l: u64)->u32 => cast(u32, ((l >> 16) & 0xFFFF))

alias SRWLOCK = maybe *void
const SRWLOCK_INIT = cast(SRWLOCK, null)

const GMEM_FIXED          = 0x0000
const GMEM_MOVEABLE       = 0x0002
const GMEM_NOCOMPACT      = 0x0010
const GMEM_NODISCARD      = 0x0020
const GMEM_ZEROINIT       = 0x0040
const GMEM_MODIFY         = 0x0080
const GMEM_DISCARDABLE    = 0x0100
const GMEM_NOT_BANKED     = 0x1000
const GMEM_SHARE          = 0x2000
const GMEM_DDESHARE       = 0x2000
const GMEM_NOTIFY         = 0x4000
const GMEM_LOWER          = GMEM_NOT_BANKED
const GMEM_VALID_FLAGS    = 0x7F72
const GMEM_INVALID_HANDLE = 0x8000

struct COORD
{
    public
    {
        x: WORD
        y: WORD
    }
}

struct POINT
{
    public
    {
        x: LONG
        y: LONG
    }
}

struct SMALL_RECT
{
    public
    {
        left:   WORD
        top:    WORD
        right:  WORD
        bottom: WORD
    }
}

struct CONSOLE_SCREEN_BUFFER_INFO
{
    public
    {
        dwSize:              COORD
        dwCursorPosition:    COORD
        wAttributes:         WORD
        srWindow:            SMALL_RECT
        dwMaximumWindowSize: COORD
    }
}

struct PROCESS_MEMORY_COUNTERS
{
    public
    {
        cb: DWORD
        PageFaultCount:             DWORD
        PeakWorkingSetSize:         SIZE_T
        WorkingSetSize:             SIZE_T
        QuotaPeakPagedPoolUsage:    SIZE_T
        QuotaPagedPoolUsage:        SIZE_T
        QuotaPeakNonPagedPoolUsage: SIZE_T
        QuotaNonPagedPoolUsage:     SIZE_T
        PagefileUsage:              SIZE_T
        PeakPagefileUsage:          SIZE_T
    }
}

struct SYSTEM_INFO
{
    public
    {
        dwOemId:                     DWORD     // Must be updated to an union
        dwPageSize:                  DWORD
        lpMinimumApplicationAddress: LPVOID
        lpMaximumApplicationAddress: LPVOID
        dwActiveProcessorMask:       DWORD_PTR
        dwNumberOfProcessors:        DWORD
        dwProcessorType:             DWORD
        dwAllocationGranularity:     DWORD
        wProcessorLevel:             WORD
        wProcessorRevision:          WORD
    }
}

struct SYSTEMTIME
{
    public
    {
        wYear:         WORD
        wMonth:        WORD
        wDayOfWeek:    WORD
        wDay:          WORD
        wHour:         WORD
        wMinute:       WORD
        wSecond:       WORD
        wMilliseconds: WORD
    }
}

struct SECURITY_ATTRIBUTES
{
    public
    {
        nLength:              DWORD
        lpSecurityDescriptor: LPVOID
        bInheritHandle:       BOOL
    }
}

struct OVERLAPPED_OFFSET
{
    public
    {
        Offset:     DWORD
        OffsetHigh: DWORD
    }
}

struct OVERLAPPED
{
    public
    {
        Internal:     ULONG_PTR
        InternalHigh: ULONG_PTR
        using data:   union
        {
            fileOffset: OVERLAPPED_OFFSET
            Pointer:    maybe *void
        }
        hEvent: HANDLE
    }
}

struct FILE_NOTIFY_INFORMATION
{
    public
    {
        NextEntryOffset: DWORD
        Action:          DWORD
        FileNameLength:  DWORD
        FileName:        [1] WCHAR
    }
}

alias LPOVERLAPPED = maybe *OVERLAPPED
#[Swag.CallingConvention(.C)]
alias LPOVERLAPPED_COMPLETION_ROUTINE = func(DWORD, DWORD, LPOVERLAPPED)

#assert(#sizeof(ATOM) == 2)
#assert(#sizeof(LONG_PTR) == 8)
#assert(#sizeof(OVERLAPPED) == 32)

struct FILETIME
{
    public
    {
        dwLowDateTime:  DWORD
        dwHighDateTime: DWORD
    }
}

enum FILE_INFO_BY_HANDLE_CLASS
{
    FileBasicInfo    = 0
    FileStandardInfo = 1
    FileIdInfo       = 18
    FileRenameInfoEx = 22
}

struct FILE_RENAME_INFO
{
    public
    {
        Flags:          DWORD
        RootDirectory:  HANDLE
        FileNameLength: DWORD
        FileName:       [1] WCHAR
    }
}

struct FILE_BASIC_INFO
{
    public
    {
        CreationTime:   LARGE_INTEGER
        LastAccessTime: LARGE_INTEGER
        LastWriteTime:  LARGE_INTEGER
        ChangeTime:     LARGE_INTEGER
        FileAttributes: DWORD
    }
}

struct FILE_STANDARD_INFO
{
    public
    {
        AllocationSize: LARGE_INTEGER
        EndOfFile:      LARGE_INTEGER
        NumberOfLinks:  DWORD
        DeletePending:  BOOLEAN
        Directory:      BOOLEAN
    }
}

struct FILE_ID_128
{
    public Identifier: [16] BYTE
}

struct FILE_ID_INFO
{
    public
    {
        VolumeSerialNumber: u64
        FileId: FILE_ID_128
    }
}

enum FILE_ID_TYPE: s32
{
    FileIdType
    ObjectIdType
    ExtendedFileIdType
    MaximumFileIdType
}

struct FILE_ID_DESCRIPTOR
{
    public
    {
        dwSize:   DWORD
        Type:     FILE_ID_TYPE
        using id: union
        {
            FileId:         LARGE_INTEGER
            ObjectId:       GUID
            ExtendedFileId: FILE_ID_128
        }
    }
}

#assert(#sizeof(FILE_BASIC_INFO) == 40)
#assert(#sizeof(FILE_STANDARD_INFO) == 24)
#assert(#sizeof(FILE_ID_INFO) == 24)
#assert(#sizeof(FILE_ID_DESCRIPTOR) == 24)

struct WIN32_FILE_ATTRIBUTE_DATA
{
    public
    {
        dwFileAttributes: DWORD
        ftCreationTime:   FILETIME
        ftLastAccessTime: FILETIME
        ftLastWriteTime:  FILETIME
        nFileSizeHigh:    DWORD
        nFileSizeLow:     DWORD
    }
}

struct WIN32_FIND_DATAA
{
    public
    {
        dwFileAttributes:   DWORD
        ftCreationTime:     FILETIME
        ftLastAccessTime:   FILETIME
        ftLastWriteTime:    FILETIME
        nFileSizeHigh:      DWORD
        nFileSizeLow:       DWORD
        dwReserved0:        DWORD
        dwReserved1:        DWORD
        cFileName:          [MAX_PATH] CHAR
        cAlternateFileName: [14] CHAR
        dwFileType:         DWORD
        dwCreatorType:      DWORD
        wFinderFlags:       WORD
    }
}

struct WIN32_FIND_DATAW
{
    public
    {
        dwFileAttributes:   DWORD
        ftCreationTime:     FILETIME
        ftLastAccessTime:   FILETIME
        ftLastWriteTime:    FILETIME
        nFileSizeHigh:      DWORD
        nFileSizeLow:       DWORD
        dwReserved0:        DWORD
        dwReserved1:        DWORD
        cFileName:          [MAX_PATH] WCHAR
        cAlternateFileName: [14] WCHAR
        dwFileType:         DWORD
        dwCreatorType:      DWORD
        wFinderFlags:       WORD
    }
}

enum GET_FILEEX_INFO_LEVELS
{
    GetFileExInfoStandard
    GetFileExMaxInfoLevel
}

struct STARTUPINFOA
{
    public
    {
        cb: DWORD
        #[Swag.View]
        lpReserved: LPSTR
        #[Swag.View]
        lpDesktop: LPSTR
        #[Swag.View]
        lpTitle:         LPSTR
        dwX:             DWORD
        dwY:             DWORD
        dwXSize:         DWORD
        dwYSize:         DWORD
        dwXCountChars:   DWORD
        dwYCountChars:   DWORD
        dwFillAttribute: DWORD
        dwFlags:         DWORD
        wShowWindow:     WORD
        cbReserved2:     WORD
        #[Swag.View]
        lpReserved2: LPBYTE
        hStdInput:   HANDLE
        hStdOutput:  HANDLE
        hStdError:   HANDLE
    }
}

struct STARTUPINFOW
{
    public
    {
        cb: DWORD
        #[Swag.View]
        lpReserved: LPWSTR
        #[Swag.View]
        lpDesktop: LPWSTR
        #[Swag.View]
        lpTitle:         LPWSTR
        dwX:             DWORD
        dwY:             DWORD
        dwXSize:         DWORD
        dwYSize:         DWORD
        dwXCountChars:   DWORD
        dwYCountChars:   DWORD
        dwFillAttribute: DWORD
        dwFlags:         DWORD
        wShowWindow:     WORD
        cbReserved2:     WORD
        #[Swag.View]
        lpReserved2: LPBYTE
        hStdInput:   HANDLE
        hStdOutput:  HANDLE
        hStdError:   HANDLE
    }
}

struct PROCESS_INFORMATION
{
    public
    {
        hProcess:    HANDLE
        hThread:     HANDLE
        dwProcessId: DWORD
        dwThreadId:  DWORD
    }
}

const JobObjectBasicAccountingInformation = 1_u32
const JobObjectExtendedLimitInformation   = 9_u32

struct IO_COUNTERS
{
    public
    {
        ReadOperationCount:  u64
        WriteOperationCount: u64
        OtherOperationCount: u64
        ReadTransferCount:   u64
        WriteTransferCount:  u64
        OtherTransferCount:  u64
    }
}

struct JOBOBJECT_BASIC_ACCOUNTING_INFORMATION
{
    public
    {
        TotalUserTime:             LARGE_INTEGER
        TotalKernelTime:           LARGE_INTEGER
        ThisPeriodTotalUserTime:   LARGE_INTEGER
        ThisPeriodTotalKernelTime: LARGE_INTEGER
        TotalPageFaultCount:       DWORD
        TotalProcesses:            DWORD
        ActiveProcesses:           DWORD
        TotalTerminatedProcesses:  DWORD
    }
}

struct JOBOBJECT_BASIC_LIMIT_INFORMATION
{
    public
    {
        PerProcessUserTimeLimit: LARGE_INTEGER
        PerJobUserTimeLimit:     LARGE_INTEGER
        LimitFlags:              DWORD
        MinimumWorkingSetSize:   SIZE_T
        MaximumWorkingSetSize:   SIZE_T
        ActiveProcessLimit:      DWORD
        Affinity:                ULONG_PTR
        PriorityClass:           DWORD
        SchedulingClass:         DWORD
    }
}

struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
{
    public
    {
        BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION
        IoInfo:                IO_COUNTERS
        ProcessMemoryLimit:    SIZE_T
        JobMemoryLimit:        SIZE_T
        PeakProcessMemoryUsed: SIZE_T
        PeakJobMemoryUsed:     SIZE_T
    }
}

enum FINDEX_INFO_LEVELS
{
    FindExInfoStandard
    FindExInfoBasic
    FindExInfoMaxInfoLevel
}

enum FINDEX_SEARCH_OPS
{
    FindExSearchNameMatch
    FindExSearchLimitToDirectories
    FindExSearchLimitToDevices
    FindExSearchMaxSearchOp
}

const FIND_FIRST_EX_CASE_SENSITIVE       = 1
const FIND_FIRST_EX_LARGE_FETCH          = 2
const FIND_FIRST_EX_ON_DISK_ENTRIES_ONLY = 4

#[Foreign("kernel32", callconv: Swag.CallConv.C), Discardable]
{
    func SwitchToThread()->BOOL
}

#[Foreign("kernel32", callconv: Swag.CallConv.C)]
{
    func LoadLibraryW(lpLibFileName: LPCWSTR)->HMODULE
        where result from nothing
    func LoadLibraryExW(lpLibFileName: LPCWSTR, hFile: HANDLE, dwFlags: DWORD)->HMODULE
        where result from nothing
    func FreeLibrary(hLibModule: HMODULE)->BOOL
    func OpenProcess(dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwProcessId: DWORD)->HANDLE
    func QueryFullProcessImageNameW(hProcess: HANDLE, dwFlags: DWORD, lpExeName: LPWSTR, lpdwSize: LPDWORD)->BOOL
    func GetEnvironmentVariableA(lpName: LPCSTR, lpBuffer: LPSTR, nSize: DWORD)->DWORD
    func SetFileAttributesW(lpFileName: LPCWSTR, dwFileAttributes: DWORD)->BOOL
    func GetFinalPathNameByHandleW(hFile: HANDLE, lpszFilePath: LPWSTR, cchFilePath: DWORD, dwFlags: DWORD)->DWORD
    func GetTickCount()->DWORD
    func VirtualAlloc(lpAddress: LPVOID, dwSize: SIZE_T, flAllocationType, flProtect: DWORD)->LPVOID
    func VirtualFree(lpAddress: LPVOID, dwSize: SIZE_T, dwFreeType: DWORD)->BOOL
    func GetTempFileNameA(lpPathName, lpPrefixString: LPCSTR, uUnique: UINT, lpTempFileName: LPSTR)->UINT
    func DeviceIoControl(hDevice: HANDLE, dwIoControlCode: DWORD, lpInBuffer: LPVOID, nInBufferSize: DWORD, lpOutBuffer: LPVOID, nOutBufferSize: DWORD, lpBytesReturned: LPDWORD, lpOverlapped: LPOVERLAPPED)->BOOL
    func VirtualUnlock(lpAddress: LPVOID, dwSize: SIZE_T)->BOOL
    #[BorrowSummary(0, observesExternal: false)]
    func GetLastError()->DWORD
    func SetLastError(dwErrCode: DWORD)
    func SetThreadErrorMode(dwNewMode: DWORD, lpOldMode: maybe *DWORD)->BOOL

    func CompareStringOrdinal(lpString1: LPCWSTR, cchCount1: INT, lpString2: LPCWSTR, cchCount2: INT, bIgnoreCase: BOOL)->INT

    // Converts a bounded code-page byte sequence to UTF-16; a zero output size queries capacity.
    func MultiByteToWideChar(CodePage: UINT, dwFlags: DWORD, lpMultiByteStr: LPCSTR, cbMultiByte: INT, lpWideCharStr: LPWSTR, cchWideChar: INT)->INT

    // Converts bounded UTF-16 to code-page bytes; default-character pointers may be null.
    func WideCharToMultiByte(CodePage: UINT, dwFlags: DWORD, lpWideCharStr: LPCWSTR, cchWideChar: INT, lpMultiByteStr: LPSTR, cbMultiByte: INT, lpDefaultChar: LPCSTR, lpUsedDefaultChar: maybe *BOOL)->INT
    func FormatMessageA(dwFlags: DWORD, lpSource: LPCVOID, dwMessageId: DWORD, dwLanguageId: DWORD, lpBuffer: LPCSTR, nSize: DWORD, Arguments: maybe *va_list)->DWORD
    func IsDebuggerPresent()->BOOL
    func DebugBreak()
    func OutputDebugStringA(lpOutputString: LPCSTR)
    func OutputDebugStringW(lpOutputString: LPCWSTR)
    func DebugActiveProcess(procId: DWORD)
    func GetCommandLineA()->maybe [*] const u8
    func GetCommandLineW()->maybe [*] const u16
    func GetEnvironmentStringsW()->maybe [*] WCHAR
    func FreeEnvironmentStringsW(penv: maybe [*] WCHAR)->BOOL
    func GetEnvironmentVariableW(lpName: LPCWSTR, lpBuffer: maybe LPWSTR, nSize: DWORD)->DWORD
    func SetEnvironmentVariableW(lpName: LPCWSTR, lpValue: maybe LPCWSTR)->BOOL

    func GetProcAddress(hModule: HMODULE, lpProcName: LPCSTR)->maybe *const void
        where result from hModule
    func GetCurrentProcess()->HANDLE
    func GetProcessIoCounters(hProcess: HANDLE, lpIoCounters: *IO_COUNTERS)->BOOL
    func GetCurrentProcessId()->DWORD
    func GetModuleFileNameW(hModule: HMODULE, lpFilename: LPWSTR, nSize: DWORD)->DWORD
    func GetModuleHandleA(lpModuleName: LPCSTR)->HMODULE
    func GetModuleHandleW(lpModuleName: LPCWSTR)->HMODULE
    func GetStdHandle(nStdHandle: DWORD)->HANDLE
    func CreateConsoleScreenBuffer(dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *const SECURITY_ATTRIBUTES, dwFlags: DWORD, lpScreenBufferData: LPVOID)->HANDLE
    func SetConsoleActiveScreenBuffer(hConsoleOutput: HANDLE)
    func WriteConsoleOutputCharacterA(hConsoleOutput: HANDLE, lpCharacter: LPCSTR, nLength: DWORD, dwWriteCoord: DWORD, lpNumberOfCharsWritten: LPDWORD)->BOOL
    func WriteConsoleOutputCharacterW(hConsoleOutput: HANDLE, lpCharacter: LPCTSTR, nLength: DWORD, dwWriteCoord: DWORD, lpNumberOfCharsWritten: LPDWORD)->BOOL
    func SetConsoleOutputCP(codePage: UINT)
    func GetLogicalDrives()->DWORD
    func GetLogicalDriveStringsA(nBufferLength: DWORD, lpBuffer: LPCSTR)->DWORD
    func GetLogicalDriveStringsW(nBufferLength: DWORD, lpBuffer: LPWSTR)->DWORD
    func GetDriveTypeW(lpRootPathName: LPCWSTR)->UINT
    func GetVolumeInformationW(lpRootPathName: LPCWSTR, lpVolumeNameBuffer: LPWSTR, nVolumeNameSize: DWORD, lpVolumeSerialNumber: LPDWORD, lpMaximumComponentLength: LPDWORD, lpFileSystemFlags: LPDWORD, lpFileSystemNameBuffer: LPWSTR, nFileSystemNameSize: DWORD)->BOOL
    func OpenEventW(dwDesiredAccess: DWORD, bInheritHandle: BOOL, lpName: LPCWSTR)->HANDLE
    func GetVolumePathNameW(lpszFileName: LPCWSTR, lpszVolumePathName: LPWSTR, cchBufferLength: DWORD)->BOOL
    func GetVolumeNameForVolumeMountPointW(lpszVolumeMountPoint: LPCWSTR, lpszVolumeName: LPWSTR, cchBufferLength: DWORD)->BOOL

    func GetSystemInfo(lpSystemInfo: *SYSTEM_INFO)
    func GetActiveProcessorCount(GroupNumber: WORD)->DWORD
    func K32GetProcessMemoryInfo(hProcess: HANDLE, ppsmemCounters: *PROCESS_MEMORY_COUNTERS, cb: DWORD)->BOOL
    func GlobalAlloc(uFlags: UINT, dwBytes: SIZE_T)->HGLOBAL
    func GlobalFree(hMem: HGLOBAL)->HGLOBAL
    func LocalFree(hLocal: HLOCAL)->HLOCAL
    func GlobalLock(hMem: HGLOBAL)->LPVOID
    func GlobalUnlock(hMem: HGLOBAL)->BOOL
    func GlobalSize(hMem: HGLOBAL)->SIZE_T

    func QueryPerformanceCounter(lpPerformanceCount: *LARGE_INTEGER)
    func QueryPerformanceFrequency(lpFrequency: *LARGE_INTEGER)
    func GetLocalTime(lpSystemTime: *SYSTEMTIME)
    func GetSystemTime(lpSystemTime: *SYSTEMTIME)

    func Sleep(dwMilliseconds: DWORD)
    func SleepEx(dwMilliseconds: DWORD, bAltertable: BOOL)
    func ExitProcess(uExitCode: UINT)
    func GetCurrentThreadId()->DWORD
    func GetCurrentThread()->HANDLE
    func OpenThread(dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwThreadId: DWORD)->HANDLE
    func GetProcessIdOfThread(thread: HANDLE)->DWORD
    func GetThreadTimes(hThread: HANDLE, lpCreationTime, lpExitTime, lpKernelTime, lpUserTime: *FILETIME)->BOOL

    // Allocates a process TLS index with a null value on every thread, or returns `TLS_OUT_OF_INDEXES` on failure.
    func TlsAlloc()->DWORD

    // Releases a TLS index without freeing its stored values; returns nonzero on success.
    func TlsFree(dwTlsIndex: DWORD)->BOOL

    // Reads this thread's value; null is valid, and success clears `GetLastError` to zero.
    func TlsGetValue(dwTlsIndex: DWORD)->LPVOID

    // Sets this thread's value, which may be null; returns nonzero on success.
    func TlsSetValue(dwTlsIndex: DWORD, lpTlsValue: LPVOID)->BOOL

    func AcquireSRWLockExclusive(SRWLock: *SRWLOCK)
    func AcquireSRWLockShared(SRWLock: *SRWLOCK)
    func InitializeSRWLock(SRWLock: *SRWLOCK)
    func ReleaseSRWLockExclusive(SRWLock: *SRWLOCK)
    func ReleaseSRWLockShared(SRWLock: *SRWLOCK)
    func TryAcquireSRWLockExclusive(SRWLock: *SRWLOCK)->BOOLEAN
    func TryAcquireSRWLockShared(SRWLock: *SRWLOCK)->BOOLEAN

    func CreateWaitableTimerA(lpTimerAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, lpTimerName: LPCSTR)->HANDLE
    func CreateWaitableTimerW(lpTimerAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, lpTimerName: LPCWSTR)->HANDLE
    func CreateWaitableTimerExW(lpTimerAttributes: maybe *SECURITY_ATTRIBUTES, lpTimerName: LPCWSTR, dwFlags, dwDesiredAccess: DWORD)->HANDLE
    func CancelWaitableTimer(hTimer: HANDLE)->BOOL
    func SetWaitableTimer(hTimer: HANDLE, lpDueTime: *const LARGE_INTEGER, lPeriod: LONG, pfnCompletionRoutine: maybe *void, lpArgToCompletionRoutine: LPVOID, fResume: BOOL)->BOOL

    func ReadFile(hFile: HANDLE, lpBuffer: LPVOID, nNumberOfBytesToRead: DWORD, lpNumberOfBytesRead: LPDWORD, lpOverlapped: LPOVERLAPPED)->BOOL
    func PeekNamedPipe(hNamedPipe: HANDLE, lpBuffer: maybe LPVOID, nBufferSize: DWORD, lpBytesRead: maybe LPDWORD, lpTotalBytesAvail: maybe LPDWORD, lpBytesLeftThisMessage: maybe LPDWORD)->BOOL

    // Closes an object handle and returns nonzero on success. Do not close pseudo-handles.
    #[Discardable]
    func CloseHandle(handle: HANDLE)->BOOL
    func RtlZeroMemory(destination: LPVOID, length: SIZE_T)
    func FileTimeToLocalFileTime(lpFileTime: *const FILETIME, lpLocalFileTime: *FILETIME)->BOOL
    func SystemTimeToTzSpecificLocalTime(lpTimeZoneInformation: maybe *const void, lpUniversalTime: *const SYSTEMTIME, lpLocalTime: *SYSTEMTIME)->BOOL
}

internal namespace Win32Priv
{
    #[Foreign("kernel32", callconv: Swag.CallConv.C)]
    {
        func AllocConsole()->BOOL
        func FreeConsole()->BOOL
        func AttachConsole(dwProcessId: DWORD)->BOOL
        func SetConsoleTextAttribute(hConsoleOutput: HANDLE, wAttributes: WORD)->BOOL
        func GetConsoleScreenBufferInfo(hConsoleOutput: HANDLE, lpConsoleScreenBufferInfo: *CONSOLE_SCREEN_BUFFER_INFO)->BOOL

        func CreateThread(lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, dwStackSize: SIZE_T, lpStartAddress: LPTHREAD_START_ROUTINE, lpParameter: *void, dwCreationFlags: DWORD, lpThreadId: *DWORD)->HANDLE
            where result from nothing
        func GetThreadPriority(hThread: HANDLE)->s32
        func ResumeThread(hThread: HANDLE)->DWORD
        func SetThreadPriority(hThread: HANDLE, nPriority: s32)->BOOL
        #[BorrowSummary(0, observesExternal: false)]
        func WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD)->DWORD
        func WaitForMultipleObjects(nCount: DWORD, lpHandles: *const HANDLE, bWaitAll: BOOL, dwMilliseconds: DWORD)->DWORD
        func ReleaseMutex(hMutex: HANDLE)->BOOL
        #[BorrowSummary(0, observesExternal: false)]
        func ResetEvent(hEvent: HANDLE)->BOOL
        #[BorrowSummary(0, observesExternal: false)]
        func SetEvent(hEvent: HANDLE)->BOOL

        func CreateJobObjectW(lpJobAttributes: maybe *SECURITY_ATTRIBUTES, lpName: maybe LPCWSTR)->HANDLE
            where result from nothing
        func AssignProcessToJobObject(hJob: HANDLE, hProcess: HANDLE)->BOOL
        func QueryInformationJobObject(hJob: HANDLE, JobObjectInformationClass: DWORD, lpJobObjectInformation: LPVOID, cbJobObjectInformationLength: DWORD, lpReturnLength: maybe *DWORD)->BOOL
        func SetProcessAffinityMask(hProcess: HANDLE, dwProcessAffinityMask: ULONG_PTR)->BOOL

        func CreateProcessA(lpApplicationName: LPCSTR, lpCommandLine: LPCSTR, lpProcessAttributes: maybe *SECURITY_ATTRIBUTES, lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: LPVOID, lpCurrentDirectory: LPCSTR, lpStartupInfo: *STARTUPINFOA, lpProcessInformation: *PROCESS_INFORMATION)->BOOL
        func CreateProcessW(lpApplicationName: LPCWSTR, lpCommandLine: LPCWSTR, lpProcessAttributes: maybe *SECURITY_ATTRIBUTES, lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: LPVOID, lpCurrentDirectory: LPCWSTR, lpStartupInfo: *STARTUPINFOW, lpProcessInformation: *PROCESS_INFORMATION)->BOOL
        func GetExitCodeProcess(hProcess: HANDLE, lpExitCode: LPDWORD)->BOOL
        func TerminateProcess(hProcess: HANDLE, uExitCode: UINT)->BOOL
        func CreatePipe(hReadPipe: *HANDLE, hWritePipe: *HANDLE, lpPipeAttributes: maybe *const SECURITY_ATTRIBUTES, nSize: DWORD)->BOOL
        func SetHandleInformation(hObject: HANDLE, dwMask: DWORD, dwFlags: DWORD)->BOOL
        func CreateEventA(lpEventAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, bInitialState: BOOL, lpName: LPCSTR)->HANDLE
            where result from nothing
        func CreateEventW(lpEventAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, bInitialState: BOOL, lpName: LPCWSTR)->HANDLE
            where result from nothing
        func CreateMutexA(lpMutexAttributes: maybe *SECURITY_ATTRIBUTES, bInitialOwner: BOOL, lpName: LPCSTR)->HANDLE
            where result from nothing
        func CreateMutexW(lpMutexAttributes: maybe *SECURITY_ATTRIBUTES, bInitialOwner: BOOL, lpName: LPCWSTR)->HANDLE
            where result from nothing
        func CreateTimerQueueTimer(phNewTimer: *HANDLE, timerQueue: HANDLE, callback: WAITORTIMERCALLBACK, parameter: maybe *void, dueTime: DWORD, period: DWORD, flags: ULONG)->BOOL
        func DeleteTimerQueueTimer(timerQueue: HANDLE, timer: HANDLE, completionEvent: HANDLE)->BOOL

        func WriteFile(hFile: HANDLE, lpBuffer: LPCVOID, nNumberOfBytesToWrite: DWORD, lpNumberOfBytesWritten: LPDWORD, lpOverlapped: LPOVERLAPPED)->BOOL
        func DeleteFileA(lpFileName: LPCSTR)->BOOL
        func MoveFileExW(lpExistingFileName: LPCWSTR, lpNewFileName: maybe LPCWSTR, dwFlags: DWORD)->BOOL
        func DeleteFileW(lpFileName: LPCWSTR)->BOOL
        func GetFileAttributesA(lpFileName: LPCSTR)->DWORD
        func GetFileAttributesW(lpFileName: LPCWSTR)->DWORD
        func GetFileAttributesExA(lpFileName: LPCSTR, fInfoLevelId: GET_FILEEX_INFO_LEVELS, lpFileInformation: LPVOID)->BOOL
        func GetFileAttributesExW(lpFileName: LPCWSTR, fInfoLevelId: GET_FILEEX_INFO_LEVELS, lpFileInformation: LPVOID)->BOOL
        func CreateFileA(lpFileName: LPCSTR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwCreationDisposition: DWORD, dwFlagsAndAttributes: DWORD, hTemplateFile: HANDLE)->HANDLE
            where result from nothing
        func CreateFileW(lpFileName: LPCWSTR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwCreationDisposition: DWORD, dwFlagsAndAttributes: DWORD, hTemplateFile: HANDLE)->HANDLE
            where result from nothing
        func OpenFileById(hVolumeHint: HANDLE, lpFileId: *FILE_ID_DESCRIPTOR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwFlagsAndAttributes: DWORD)->HANDLE
            where result from nothing
        func SetFilePointer(hFile: HANDLE, lDistanceToMove: LONG, lpDistanceToMoveHigh: PLONG, dwMoveMethod: DWORD)->DWORD
        func SetFilePointerEx(hFile: HANDLE, liDistanceToMove: LARGE_INTEGER, lpNewFilePointer: maybe *LARGE_INTEGER, dwMoveMethod: DWORD)->BOOL
        func GetFileInformationByHandleEx(hFile: HANDLE, fileInformationClass: FILE_INFO_BY_HANDLE_CLASS, lpFileInformation: LPVOID, dwBufferSize: DWORD)->BOOL
        func SetFileInformationByHandle(hFile: HANDLE, fileInformationClass: FILE_INFO_BY_HANDLE_CLASS, lpFileInformation: LPVOID, dwBufferSize: DWORD)->BOOL
        func GetFileSize(hFile: HANDLE, lpFileSizeHigh: LPDWORD)->DWORD
        func GetFileSizeEx(hFile: HANDLE, lpFileSize: *LARGE_INTEGER)->BOOL
        func SetEndOfFile(hFile: HANDLE)->BOOL
        func FlushFileBuffers(hFile: HANDLE)->BOOL
        func CreateFileMappingW(hFile: HANDLE, lpFileMappingAttributes: maybe *SECURITY_ATTRIBUTES, flProtect: DWORD, dwMaximumSizeHigh: DWORD, dwMaximumSizeLow: DWORD, lpName: LPCWSTR)->HANDLE
            where result from nothing
        func OpenFileMappingW(dwDesiredAccess: DWORD, bInheritHandle: BOOL, lpName: LPCWSTR)->HANDLE
            where result from nothing
        func MapViewOfFile(hFileMappingObject: HANDLE, dwDesiredAccess: DWORD, dwFileOffsetHigh: DWORD, dwFileOffsetLow: DWORD, dwNumberOfBytesToMap: SIZE_T)->LPVOID
            where result from nothing
        func UnmapViewOfFile(lpBaseAddress: LPCVOID)->BOOL
        func FlushViewOfFile(lpBaseAddress: LPCVOID, dwNumberOfBytesToFlush: SIZE_T)->BOOL
        func DuplicateHandle(hSourceProcessHandle: HANDLE, hSourceHandle: HANDLE, hTargetProcessHandle: HANDLE, lpTargetHandle: *HANDLE, dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwOptions: DWORD)->BOOL
        func ReadDirectoryChangesW(hDirectory: HANDLE, lpBuffer: LPVOID, nBufferLength: DWORD, bWatchSubtree: BOOL, dwNotifyFilter: DWORD, lpBytesReturned: LPDWORD, lpOverlapped: LPOVERLAPPED, lpCompletionRoutine: maybe LPOVERLAPPED_COMPLETION_ROUTINE)->BOOL
        func GetOverlappedResult(hFile: HANDLE, lpOverlapped: *OVERLAPPED, lpNumberOfBytesTransferred: *DWORD, bWait: BOOL)->BOOL
        func CancelIoEx(hFile: HANDLE, lpOverlapped: LPOVERLAPPED)->BOOL

        func FileTimeToSystemTime(lpFileTime: *const FILETIME, lpSystemTime: *SYSTEMTIME)->BOOL
        func SystemTimeToFileTime(lpSystemTime: *const SYSTEMTIME, lpFileTime: *FILETIME)->BOOL
        func SetFileTime(hFile: HANDLE, lpCreationTime: maybe *const FILETIME, lpLastAccessTime: maybe *const FILETIME, lpLastWriteTime: maybe *const FILETIME)->BOOL

        func CreateHardLinkW(lpFileName: LPCWSTR, lpExistingFileName: LPCWSTR, securityAttributes: LPVOID)->BOOL
        func FindFirstFileNameW(lpFileName: LPCWSTR, dwFlags: DWORD, stringLength: *DWORD, linkName: LPWSTR)->HANDLE
            where result from nothing
        func FindNextFileNameW(hFindStream: HANDLE, stringLength: *DWORD, linkName: LPWSTR)->BOOL
        func FindFirstFileA(lpFileName: LPCSTR, lpFindFileData: *WIN32_FIND_DATAA)->HANDLE
            where result from nothing
        func FindFirstFileW(lpFileName: LPCWSTR, lpFindFileData: *WIN32_FIND_DATAW)->HANDLE
            where result from nothing
        func FindFirstFileExA(lpFileName: LPCSTR, fInfoLevelId: FINDEX_INFO_LEVELS, lpFindFileData: LPVOID, fSearchOp: FINDEX_SEARCH_OPS, lpSearchFilter: LPVOID, dwAdditionalFlags: DWORD)->HANDLE
            where result from nothing
        func FindFirstFileExW(lpFileName: LPCWSTR, fInfoLevelId: FINDEX_INFO_LEVELS, lpFindFileData: LPVOID, fSearchOp: FINDEX_SEARCH_OPS, lpSearchFilter: LPVOID, dwAdditionalFlags: DWORD)->HANDLE
            where result from nothing
        func FindNextFileA(hFindFile: HANDLE, lpFindFileData: *WIN32_FIND_DATAA)->BOOL
        func FindNextFileW(hFindFile: HANDLE, lpFindFileData: *WIN32_FIND_DATAW)->BOOL
        func FindClose(hFindFile: HANDLE)->BOOL
        func FindFirstVolumeA(lpszVolumeName: LPSTR, cchBufferLength: DWORD)->HANDLE
        func FindFirstVolumeW(lpszVolumeName: LPWSTR, cchBufferLength: DWORD)->HANDLE
        func FindNextVolumeA(hFindVolume: HANDLE, lpszVolumeName: LPSTR, cchBufferLength: DWORD)->BOOL
        func FindNextVolumeW(hFindVolume: HANDLE, lpszVolumeName: LPWSTR, cchBufferLength: DWORD)->BOOL
        func FindVolumeClose(hFindVolume: HANDLE)->BOOL
        func GetVolumePathNamesForVolumeNameA(lpszVolumeName: LPCSTR, lpszVolumePathNames: LPCH, cchBufferLength: DWORD, lpcchReturnLength: *DWORD)->BOOL
        func GetVolumePathNamesForVolumeNameW(lpszVolumeName: LPCWSTR, lpszVolumePathNames: LPWCH, cchBufferLength: DWORD, lpcchReturnLength: *DWORD)->BOOL
        func GetDiskFreeSpaceExW(lpDirectoryName: LPCWSTR, lpFreeBytesAvailableToCaller: maybe *ULARGE_INTEGER, lpTotalNumberOfBytes: maybe *ULARGE_INTEGER, lpTotalNumberOfFreeBytes: maybe *ULARGE_INTEGER)->BOOL

        func CreateDirectoryA(lpPathName: LPCSTR, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES)->BOOL
        func CreateDirectoryW(lpPathName: LPCWSTR, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES)->BOOL
        func RemoveDirectoryA(lpPathName: LPCSTR)->BOOL
        func RemoveDirectoryW(lpPathName: LPCWSTR)->BOOL
        func GetCurrentDirectoryA(nBufferLength: DWORD, lpBuffer: LPSTR)->DWORD
        func GetCurrentDirectoryW(nBufferLength: DWORD, lpBuffer: LPWSTR)->DWORD
        func GetTempPathA(nBufferLength: DWORD, lpBuffer: LPSTR)->DWORD
        func GetTempPathW(nBufferLength: DWORD, lpBuffer: LPWSTR)->DWORD
        func SetCurrentDirectoryA(lpPathName: LPCSTR)->BOOL
        func SetCurrentDirectoryW(lpPathName: LPCWSTR)->BOOL
        func GetFullPathNameA(lpFileName: LPCSTR, nBufferLength: DWORD, lpBuffer: LPSTR, lpFilePart: maybe *LPSTR)->DWORD
        func GetFullPathNameW(lpFileName: LPCTSTR, nBufferLength: DWORD, lpBuffer: LPWSTR, lpFilePart: maybe *LPWSTR)->DWORD
        func GetUserDefaultLocaleName(lpLocaleName: LPWSTR, cchLocaleName: s32)->s32
    }
}

// Who calls these functions answers for what the arguments show and for how much of it there is, as with the
// functions of the system that receive them: 'Swag.NeedsTrust' tells which ones ask this of a strict caller.
#[Inline]
{
    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func AllocConsole() fail
    {
        if not Win32Priv.AllocConsole()
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func FreeConsole() fail
    {
        if not Win32Priv.FreeConsole()
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func AttachConsole(dwProcessId: DWORD) fail
    {
        if not Win32Priv.AttachConsole(dwProcessId)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetConsoleTextAttribute(hConsoleOutput: HANDLE, wAttributes: WORD) fail
    {
        if not Win32Priv.SetConsoleTextAttribute(hConsoleOutput, wAttributes)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func GetConsoleScreenBufferInfo(hConsoleOutput: HANDLE, lpConsoleScreenBufferInfo: *CONSOLE_SCREEN_BUFFER_INFO) fail
    {
        if not Win32Priv.GetConsoleScreenBufferInfo(hConsoleOutput, lpConsoleScreenBufferInfo)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the thread gets lpParameter, and runs while the caller goes on: what it reads stays until it ends, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateThread(lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, dwStackSize: SIZE_T, lpStartAddress: LPTHREAD_START_ROUTINE, lpParameter: *void, dwCreationFlags: DWORD, lpThreadId: *DWORD)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateThread(lpThreadAttributes, dwStackSize, lpStartAddress, lpParameter, dwCreationFlags, lpThreadId)
        if h == null
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func GetThreadPriority(hThread: HANDLE)->s32 fail
    {
        let result = Win32Priv.GetThreadPriority(hThread)
        if result == THREAD_PRIORITY_ERROR_RETURN
        {
            try failWinError(GetLastError())
        }

        return result
    }

    #[Discardable,
      Swag.Trusted("Handles and numbers only, which the system checks")]
    func ResumeThread(hThread: HANDLE)->DWORD fail
    {
        let res = Win32Priv.ResumeThread(hThread)
        if res == cast #bit (DWORD, -1)
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetThreadPriority(hThread: HANDLE, nPriority: s32) fail
    {
        if not Win32Priv.SetThreadPriority(hThread, nPriority)
        {
            try failWinError(GetLastError())
        }
    }

    #[Discardable,
      Swag.Trusted("Handles and numbers only, which the system checks")]
    func WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD)->DWORD fail
    {
        let status = waitForSingleObjectStatus(hHandle, dwMilliseconds)
        if status.result == WAIT_FAILED
        {
            try failWinError(status.errorCode)
        }

        return status.result
    }

    // Waits without entering an alertable state and returns the native outcome for later handling.
    //
    // No Swag error is raised or allocated here. `errorCode` is captured immediately when
    // `result` is WAIT_FAILED, including zero; other native outcomes keep their original value.
    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func waitForSingleObjectStatus(hHandle: HANDLE, dwMilliseconds: DWORD)->struct {result: DWORD, errorCode: DWORD}
    {
        let result = Win32Priv.WaitForSingleObject(hHandle, dwMilliseconds)
        return {result: result, errorCode: result == WAIT_FAILED ? GetLastError() : 0}
    }

    #[Discardable,
      Swag.NeedsTrust("lpHandles holds nCount handles"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func WaitForMultipleObjects(nCount: DWORD, lpHandles: *const HANDLE, bWaitAll: BOOL, dwMilliseconds: DWORD)->DWORD fail
    {
        let res = Win32Priv.WaitForMultipleObjects(nCount, lpHandles, bWaitAll, dwMilliseconds)
        if res == WAIT_FAILED
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func ReleaseMutex(hMutex: HANDLE) fail
    {
        if not Win32Priv.ReleaseMutex(hMutex)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func ResetEvent(hEvent: HANDLE) fail
    {
        let status = resetEventStatus(hEvent)
        if not status.succeeded
        {
            try failWinError(status.errorCode)
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetEvent(hEvent: HANDLE) fail
    {
        let status = setEventStatus(hEvent)
        if not status.succeeded
        {
            try failWinError(status.errorCode)
        }
    }

    // Resets an event and captures a native failure code for later handling.
    //
    // This operation raises no Swag error and allocates no error storage. `succeeded`
    // distinguishes a failure even when Windows supplies error code zero.
    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func resetEventStatus(hEvent: HANDLE)->struct {succeeded: bool, errorCode: DWORD}
    {
        let succeeded = Win32Priv.ResetEvent(hEvent) != 0
        return {succeeded: succeeded, errorCode: succeeded ? 0 : GetLastError()}
    }

    // Signals an event and captures a native failure code for later handling.
    //
    // This operation raises no Swag error and allocates no error storage. `succeeded`
    // distinguishes a failure even when Windows supplies error code zero.
    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func setEventStatus(hEvent: HANDLE)->struct {succeeded: bool, errorCode: DWORD}
    {
        let succeeded = Win32Priv.SetEvent(hEvent) != 0
        return {succeeded: succeeded, errorCode: succeeded ? 0 : GetLastError()}
    }

    #[Swag.NeedsTrust("each string ends with a zero, lpEnvironment is a block that ends with two zeros, the pointers in the structures are right, and with EXTENDED_STARTUPINFO_PRESENT, lpStartupInfo starts a STARTUPINFOEX"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateProcessA(lpApplicationName: LPCSTR, lpCommandLine: LPCSTR, lpProcessAttributes: maybe *SECURITY_ATTRIBUTES, lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: LPVOID, lpCurrentDirectory: LPCSTR, lpStartupInfo: *STARTUPINFOA, lpProcessInformation: *PROCESS_INFORMATION) fail
    {
        if not Win32Priv.CreateProcessA(lpApplicationName, lpCommandLine, lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags, lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero, the system writes in lpCommandLine, lpEnvironment ends with two zeros, the pointers in the structures are right, and with EXTENDED_STARTUPINFO_PRESENT, lpStartupInfo starts a STARTUPINFOEX"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateProcessW(lpApplicationName: LPCWSTR, lpCommandLine: LPCWSTR, lpProcessAttributes: maybe *SECURITY_ATTRIBUTES, lpThreadAttributes: maybe *SECURITY_ATTRIBUTES, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: LPVOID, lpCurrentDirectory: LPCWSTR, lpStartupInfo: *STARTUPINFOW, lpProcessInformation: *PROCESS_INFORMATION) fail
    {
        if not Win32Priv.CreateProcessW(lpApplicationName, lpCommandLine, lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags, lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateJobObjectW(lpJobAttributes: maybe *SECURITY_ATTRIBUTES, lpName: maybe LPCWSTR)->HANDLE
        where result from nothing => Win32Priv.CreateJobObjectW(lpJobAttributes, lpName)

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func AssignProcessToJobObject(hJob: HANDLE, hProcess: HANDLE) fail
    {
        if not Win32Priv.AssignProcessToJobObject(hJob, hProcess)
        {
            try failWinError(GetLastError())
        }
    }

    #[Discardable,
      Swag.NeedsTrust("lpJobObjectInformation holds cbJobObjectInformationLength bytes"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func QueryInformationJobObject(hJob: HANDLE, JobObjectInformationClass: DWORD, lpJobObjectInformation: LPVOID, cbJobObjectInformationLength: DWORD, lpReturnLength: maybe *DWORD)->bool => Win32Priv.QueryInformationJobObject(hJob, JobObjectInformationClass, lpJobObjectInformation, cbJobObjectInformationLength, lpReturnLength) != FALSE

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetProcessAffinityMask(hProcess: HANDLE, dwProcessAffinityMask: ULONG_PTR) fail
    {
        if not Win32Priv.SetProcessAffinityMask(hProcess, dwProcessAffinityMask)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func GetExitCodeProcess(hProcess: HANDLE, lpExitCode: LPDWORD) fail
    {
        if not Win32Priv.GetExitCodeProcess(hProcess, lpExitCode)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func TerminateProcess(hProcess: HANDLE, uExitCode: UINT) fail
    {
        if not Win32Priv.TerminateProcess(hProcess, uExitCode)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func MoveFileExW(lpExistingFileName: LPCWSTR, lpNewFileName: maybe LPCWSTR, dwFlags: DWORD) fail
    {
        if not Win32Priv.MoveFileExW(lpExistingFileName, lpNewFileName, dwFlags)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreatePipe(hReadPipe: *HANDLE, hWritePipe: *HANDLE, lpPipeAttributes: maybe *const SECURITY_ATTRIBUTES, nSize: DWORD) fail
    {
        if not Win32Priv.CreatePipe(hReadPipe, hWritePipe, lpPipeAttributes, nSize)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetHandleInformation(hObject: HANDLE, dwMask: DWORD, dwFlags: DWORD) fail
    {
        if not Win32Priv.SetHandleInformation(hObject, dwMask, dwFlags)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateEventA(lpEventAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, bInitialState: BOOL, lpName: LPCSTR)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateEventA(lpEventAttributes, bManualReset, bInitialState, lpName)
        if not h
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateEventW(lpEventAttributes: maybe *SECURITY_ATTRIBUTES, bManualReset: BOOL, bInitialState: BOOL, lpName: LPCWSTR)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateEventW(lpEventAttributes, bManualReset, bInitialState, lpName)
        if not h
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateMutexA(lpMutexAttributes: maybe *SECURITY_ATTRIBUTES, bInitialOwner: BOOL, lpName: LPCSTR)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateMutexA(lpMutexAttributes, bInitialOwner, lpName)
        if not h
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateMutexW(lpMutexAttributes: maybe *SECURITY_ATTRIBUTES, bInitialOwner: BOOL, lpName: LPCWSTR)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateMutexW(lpMutexAttributes, bInitialOwner, lpName)
        if not h
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("timerQueue is null or a queue that is not deleted, and callback runs on other threads: what it reads through parameter stays until the timer is deleted and each call has returned"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateTimerQueueTimer(phNewTimer: *HANDLE, timerQueue: HANDLE, callback: WAITORTIMERCALLBACK, parameter: maybe *void, dueTime: DWORD, period: DWORD, flags: ULONG) fail
    {
        if not Win32Priv.CreateTimerQueueTimer(phNewTimer, timerQueue, callback, parameter, dueTime, period, flags)
        {
            try failWinError(GetLastError())
        }
    }

    // Requests timer deletion and treats an outstanding callback as an accepted request.
    //
    // `ERROR_IO_PENDING` means the timer is already marked for deletion and its callback is
    // still running. Fails with [[Swag.SystemError]] for any other native failure, preserving
    // its Win32 code.
    #[Swag.NeedsTrust("the timer is one of timerQueue that is not deleted yet: the process keeps its state at this address"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func DeleteTimerQueueTimer(timerQueue: HANDLE, timer: HANDLE, completionEvent: HANDLE) fail
    {
        if Win32Priv.DeleteTimerQueueTimer(timerQueue, timer, completionEvent)
        {
            return
        }

        let errorCode = GetLastError()
        if errorCode == ERROR_IO_PENDING
        {
            return
        }

        try failWinError(errorCode)
    }

    #[Discardable,
      Swag.NeedsTrust("lpBuffer holds the number of bytes, and with lpOverlapped, the buffer and the structure stay until the end of the operation. Without it, hFile is not opened with FILE_FLAG_OVERLAPPED"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func WriteFile(hFile: HANDLE, lpBuffer: LPCVOID, nNumberOfBytesToWrite: DWORD, lpNumberOfBytesWritten: LPDWORD, lpOverlapped: LPOVERLAPPED)->BOOL fail
    {
        let res = Win32Priv.WriteFile(hFile, lpBuffer, nNumberOfBytesToWrite, lpNumberOfBytesWritten, lpOverlapped)
        if not res and GetLastError() != ERROR_IO_PENDING
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateFileMappingW(hFile: HANDLE, lpFileMappingAttributes: maybe *SECURITY_ATTRIBUTES, flProtect: DWORD, dwMaximumSizeHigh: DWORD, dwMaximumSizeLow: DWORD, lpName: LPCWSTR)->HANDLE fail
        where result from nothing
    {
        let result = Win32Priv.CreateFileMappingW(hFile, lpFileMappingAttributes, flProtect, dwMaximumSizeHigh, dwMaximumSizeLow, lpName)
        if not result
        {
            try failWinError(GetLastError())
        }

        return result
    }

    // Opens an existing named file mapping. Fails when the name is absent or access is denied.
    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func OpenFileMappingW(dwDesiredAccess: DWORD, bInheritHandle: BOOL, lpName: LPCWSTR)->HANDLE fail
        where result from nothing
    {
        let result = Win32Priv.OpenFileMappingW(dwDesiredAccess, bInheritHandle, lpName)
        if not result
        {
            try failWinError(GetLastError())
        }

        return result
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func MapViewOfFile(hFileMappingObject: HANDLE, dwDesiredAccess: DWORD, dwFileOffsetHigh: DWORD, dwFileOffsetLow: DWORD, dwNumberOfBytesToMap: SIZE_T)->LPVOID fail
        where result from nothing
    {
        let result = Win32Priv.MapViewOfFile(hFileMappingObject, dwDesiredAccess, dwFileOffsetHigh, dwFileOffsetLow, dwNumberOfBytesToMap)
        if not result
        {
            try failWinError(GetLastError())
        }

        return result
    }

    #[Swag.NeedsTrust("the view ends, and nothing reads it after"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func UnmapViewOfFile(lpBaseAddress: LPCVOID) fail
    {
        if not Win32Priv.UnmapViewOfFile(lpBaseAddress)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system only writes mapped pages to their file, and refuses another address")]
    func FlushViewOfFile(lpBaseAddress: LPCVOID, dwNumberOfBytesToFlush: SIZE_T) fail
    {
        if not Win32Priv.FlushViewOfFile(lpBaseAddress, dwNumberOfBytesToFlush)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("with DUPLICATE_CLOSE_SOURCE in dwOptions, the caller owns hSourceHandle, which the system closes"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func DuplicateHandle(hSourceProcessHandle: HANDLE, hSourceHandle: HANDLE, hTargetProcessHandle: HANDLE, lpTargetHandle: *HANDLE, dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwOptions: DWORD) fail
    {
        if not Win32Priv.DuplicateHandle(hSourceProcessHandle, hSourceHandle, hTargetProcessHandle, lpTargetHandle, dwDesiredAccess, bInheritHandle, dwOptions)
        {
            try failWinError(GetLastError())
        }
    }

    #[Discardable,
      Swag.NeedsTrust("lpBuffer holds nBufferLength bytes, and with lpOverlapped, the buffer and the structure stay until the end of the operation. Without it, hDirectory is not opened with FILE_FLAG_OVERLAPPED"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ReadDirectoryChangesW(hDirectory: HANDLE, lpBuffer: LPVOID, nBufferLength: DWORD, bWatchSubtree: BOOL, dwNotifyFilter: DWORD, lpBytesReturned: LPDWORD, lpOverlapped: LPOVERLAPPED, lpCompletionRoutine: maybe LPOVERLAPPED_COMPLETION_ROUTINE)->BOOL fail
    {
        let result = Win32Priv.ReadDirectoryChangesW(hDirectory, lpBuffer, nBufferLength, bWatchSubtree, dwNotifyFilter, lpBytesReturned, lpOverlapped, lpCompletionRoutine)
        if not result and GetLastError() != ERROR_IO_PENDING
        {
            try failWinError(GetLastError())
        }

        return result
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func GetOverlappedResult(hFile: HANDLE, lpOverlapped: *OVERLAPPED, lpNumberOfBytesTransferred: *DWORD, bWait: BOOL) fail
    {
        if not Win32Priv.GetOverlappedResult(hFile, lpOverlapped, lpNumberOfBytesTransferred, bWait)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func CancelIoEx(hFile: HANDLE, lpOverlapped: LPOVERLAPPED) fail
    {
        if not Win32Priv.CancelIoEx(hFile, lpOverlapped)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func FileTimeToSystemTime(lpFileTime: *const FILETIME, lpSystemTime: *SYSTEMTIME) fail
    {
        if not Win32Priv.FileTimeToSystemTime(lpFileTime, lpSystemTime)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func SystemTimeToFileTime(lpSystemTime: *const SYSTEMTIME, lpFileTime: *FILETIME) fail
    {
        if not Win32Priv.SystemTimeToFileTime(lpSystemTime, lpFileTime)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func SetFileTime(hFile: HANDLE, lpCreationTime: maybe *const FILETIME, lpLastAccessTime: maybe *const FILETIME, lpLastWriteTime: maybe *const FILETIME) fail
    {
        if not Win32Priv.SetFileTime(hFile, lpCreationTime, lpLastAccessTime, lpLastWriteTime)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func DeleteFileA(lpFileName: LPCSTR) fail
    {
        if not Win32Priv.DeleteFileA(lpFileName)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func DeleteFileW(lpFileName: LPCWSTR) fail
    {
        if not Win32Priv.DeleteFileW(lpFileName)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFileAttributesA(lpFileName: LPCSTR)->DWORD fail
    {
        let attributes = Win32Priv.GetFileAttributesA(lpFileName)
        if attributes == INVALID_FILE_ATTRIBUTES
        {
            try failWinError(GetLastError())
        }

        return attributes
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFileAttributesW(lpFileName: LPCWSTR)->DWORD fail
    {
        let attributes = Win32Priv.GetFileAttributesW(lpFileName)
        if attributes == INVALID_FILE_ATTRIBUTES
        {
            try failWinError(GetLastError())
        }

        return attributes
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpFileInformation holds the structure of fInfoLevelId"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFileAttributesExA(lpFileName: LPCSTR, fInfoLevelId: GET_FILEEX_INFO_LEVELS, lpFileInformation: LPVOID) fail
    {
        if not Win32Priv.GetFileAttributesExA(lpFileName, fInfoLevelId, lpFileInformation)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpFileInformation holds the structure of fInfoLevelId"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFileAttributesExW(lpFileName: LPCWSTR, fInfoLevelId: GET_FILEEX_INFO_LEVELS, lpFileInformation: LPVOID) fail
    {
        if not Win32Priv.GetFileAttributesExW(lpFileName, fInfoLevelId, lpFileInformation)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetCurrentDirectoryA(nBufferLength: DWORD, lpBuffer: LPSTR)->DWORD fail
    {
        let length = Win32Priv.GetCurrentDirectoryA(nBufferLength, lpBuffer)
        if not length
        {
            try failWinError(GetLastError())
        }

        return length
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetCurrentDirectoryW(nBufferLength: DWORD, lpBuffer: LPWSTR)->DWORD fail
    {
        let length = Win32Priv.GetCurrentDirectoryW(nBufferLength, lpBuffer)
        if not length
        {
            try failWinError(GetLastError())
        }

        return length
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetTempPathA(nBufferLength: DWORD, lpBuffer: LPSTR)->DWORD fail
    {
        let length = Win32Priv.GetTempPathA(nBufferLength, lpBuffer)
        if not length
        {
            try failWinError(GetLastError())
        }

        return length
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetTempPathW(nBufferLength: DWORD, lpBuffer: LPWSTR)->DWORD fail
    {
        let length = Win32Priv.GetTempPathW(nBufferLength, lpBuffer)
        if not length
        {
            try failWinError(GetLastError())
        }

        return length
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func SetCurrentDirectoryA(lpPathName: LPCSTR) fail
    {
        if not Win32Priv.SetCurrentDirectoryA(lpPathName)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func SetCurrentDirectoryW(lpPathName: LPCWSTR) fail
    {
        if not Win32Priv.SetCurrentDirectoryW(lpPathName)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateFileA(lpFileName: LPCSTR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwCreationDisposition: DWORD, dwFlagsAndAttributes: DWORD, hTemplateFile: HANDLE)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateFileA(lpFileName, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile)
        if h == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateFileW(lpFileName: LPCWSTR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwCreationDisposition: DWORD, dwFlagsAndAttributes: DWORD, hTemplateFile: HANDLE)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.CreateFileW(lpFileName, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwCreationDisposition, dwFlagsAndAttributes, hTemplateFile)
        if h == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("each string ends with a zero, and securityAttributes is null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateHardLinkW(lpFileName: LPCWSTR, lpExistingFileName: LPCWSTR, securityAttributes: LPVOID) fail
    {
        if not Win32Priv.CreateHardLinkW(lpFileName, lpExistingFileName, securityAttributes)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func OpenFileById(hVolumeHint: HANDLE, lpFileId: *FILE_ID_DESCRIPTOR, dwDesiredAccess: DWORD, dwShareMode: DWORD, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES, dwFlagsAndAttributes: DWORD)->HANDLE fail
        where result from nothing
    {
        let h = Win32Priv.OpenFileById(hVolumeHint, lpFileId, dwDesiredAccess, dwShareMode, lpSecurityAttributes, dwFlagsAndAttributes)
        if h == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return h
    }

    #[Swag.NeedsTrust("the name ends with a zero, and linkName holds stringLength characters"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstFileNameW(lpFileName: LPCWSTR, dwFlags: DWORD, stringLength: *DWORD, linkName: LPWSTR)->HANDLE fail
        where result from nothing
    {
        let handle = Win32Priv.FindFirstFileNameW(lpFileName, dwFlags, stringLength, linkName)
        if handle == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return handle
    }

    #[Swag.NeedsTrust("the handle is an open search of FindFirstFileNameW: the process keeps its state at this address, and linkName holds stringLength characters"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindNextFileNameW(hFindStream: HANDLE, stringLength: *DWORD, linkName: LPWSTR)->BOOL fail
    {
        let result = Win32Priv.FindNextFileNameW(hFindStream, stringLength, linkName)
        if not result and GetLastError() != ERROR_HANDLE_EOF
        {
            try failWinError(GetLastError())
        }

        return result
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstFileA(lpFileName: LPCSTR, lpFindFileData: *WIN32_FIND_DATAA)->HANDLE fail
        where result from nothing
    {
        let res = Win32Priv.FindFirstFileA(lpFileName, lpFindFileData)
        if res == INVALID_HANDLE_VALUE and GetLastError() != ERROR_FILE_NOT_FOUND
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstFileW(lpFileName: LPCWSTR, lpFindFileData: *WIN32_FIND_DATAW)->HANDLE fail
        where result from nothing
    {
        let res = Win32Priv.FindFirstFileW(lpFileName, lpFindFileData)
        if res == INVALID_HANDLE_VALUE and GetLastError() != ERROR_FILE_NOT_FOUND
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the name ends with a zero, lpFindFileData holds the structure of fInfoLevelId, and lpSearchFilter is null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstFileExA(lpFileName: LPCSTR, fInfoLevelId: FINDEX_INFO_LEVELS, lpFindFileData: LPVOID, fSearchOp: FINDEX_SEARCH_OPS, lpSearchFilter: LPVOID, dwAdditionalFlags: DWORD)->HANDLE fail
        where result from nothing
    {
        let res = Win32Priv.FindFirstFileExA(lpFileName, fInfoLevelId, lpFindFileData, fSearchOp, lpSearchFilter, dwAdditionalFlags)
        if res == INVALID_HANDLE_VALUE and GetLastError() != ERROR_FILE_NOT_FOUND
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the name ends with a zero, lpFindFileData holds the structure of fInfoLevelId, and lpSearchFilter is null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstFileExW(lpFileName: LPCWSTR, fInfoLevelId: FINDEX_INFO_LEVELS, lpFindFileData: LPVOID, fSearchOp: FINDEX_SEARCH_OPS, lpSearchFilter: LPVOID, dwAdditionalFlags: DWORD)->HANDLE fail
        where result from nothing
    {
        let res = Win32Priv.FindFirstFileExW(lpFileName, fInfoLevelId, lpFindFileData, fSearchOp, lpSearchFilter, dwAdditionalFlags)
        if res == INVALID_HANDLE_VALUE and GetLastError() != ERROR_FILE_NOT_FOUND
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of FindFirstFileA or FindFirstFileExA: the process keeps its state at this address"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindNextFileA(hFindFile: HANDLE, lpFindFileData: *WIN32_FIND_DATAA)->BOOL fail
    {
        let res = Win32Priv.FindNextFileA(hFindFile, lpFindFileData)
        if not res and GetLastError() != ERROR_NO_MORE_FILES
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of FindFirstFileW or FindFirstFileExW: the process keeps its state at this address"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindNextFileW(hFindFile: HANDLE, lpFindFileData: *WIN32_FIND_DATAW)->BOOL fail
    {
        let res = Win32Priv.FindNextFileW(hFindFile, lpFindFileData)
        if not res and GetLastError() != ERROR_NO_MORE_FILES
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of a FindFirstFile or FindFirstFileName function: the process keeps its state at this address"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindClose(hFindFile: HANDLE) fail
    {
        if not Win32Priv.FindClose(hFindFile)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstVolumeA(lpszVolumeName: LPSTR, cchBufferLength: DWORD)->HANDLE fail
    {
        let res = Win32Priv.FindFirstVolumeA(lpszVolumeName, cchBufferLength)
        if res == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindFirstVolumeW(lpszVolumeName: LPWSTR, cchBufferLength: DWORD)->HANDLE fail
    {
        let res = Win32Priv.FindFirstVolumeW(lpszVolumeName, cchBufferLength)
        if res == INVALID_HANDLE_VALUE
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of FindFirstVolumeA: the process keeps its state at this address, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindNextVolumeA(hFindVolume: HANDLE, lpszVolumeName: LPSTR, cchBufferLength: DWORD)->BOOL fail
    {
        let res = Win32Priv.FindNextVolumeA(hFindVolume, lpszVolumeName, cchBufferLength)
        if not res and GetLastError() != ERROR_NO_MORE_FILES
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of FindFirstVolumeW: the process keeps its state at this address, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindNextVolumeW(hFindVolume: HANDLE, lpszVolumeName: LPWSTR, cchBufferLength: DWORD)->BOOL fail
    {
        let res = Win32Priv.FindNextVolumeW(hFindVolume, lpszVolumeName, cchBufferLength)
        if not res and GetLastError() != ERROR_NO_MORE_FILES
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the handle is an open search of a FindFirstVolume function: the process keeps its state at this address"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func FindVolumeClose(hFindVolume: HANDLE) fail
    {
        if not Win32Priv.FindVolumeClose(hFindVolume)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetVolumePathNamesForVolumeNameA(lpszVolumeName: LPCSTR, lpszVolumePathNames: LPCH, cchBufferLength: DWORD, lpcchReturnLength: *DWORD) fail
    {
        if not Win32Priv.GetVolumePathNamesForVolumeNameA(lpszVolumeName, lpszVolumePathNames, cchBufferLength, lpcchReturnLength)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetVolumePathNamesForVolumeNameW(lpszVolumeName: LPCWSTR, lpszVolumePathNames: LPWCH, cchBufferLength: DWORD, lpcchReturnLength: *DWORD) fail
    {
        if not Win32Priv.GetVolumePathNamesForVolumeNameW(lpszVolumeName, lpszVolumePathNames, cchBufferLength, lpcchReturnLength)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetDiskFreeSpaceExW(lpDirectoryName: LPCWSTR, lpFreeBytesAvailableToCaller: maybe *ULARGE_INTEGER, lpTotalNumberOfBytes: maybe *ULARGE_INTEGER, lpTotalNumberOfFreeBytes: maybe *ULARGE_INTEGER) fail
    {
        if not Win32Priv.GetDiskFreeSpaceExW(lpDirectoryName, lpFreeBytesAvailableToCaller, lpTotalNumberOfBytes, lpTotalNumberOfFreeBytes)
        {
            try failWinError(GetLastError())
        }
    }

    // Clears the thread's last error before seeking, because the failure sentinel is also a valid position.
    //
    // The sentinel is four gigabytes less one byte into the file, so only the thread's
    // last error distinguishes success from failure. Without clearing that error first,
    // a successful seek to the sentinel position reports the failure of whatever ran before it.
    #[Discardable,
      Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func SetFilePointer(hFile: HANDLE, lDistanceToMove: LONG, lpDistanceToMoveHigh: PLONG, dwMoveMethod: DWORD)->DWORD fail
    {
        SetLastError(ERROR_SUCCESS)
        let low = Win32Priv.SetFilePointer(hFile, lDistanceToMove, lpDistanceToMoveHigh, dwMoveMethod)
        if low == INVALID_SET_FILE_POINTER
        {
            let errorCode = GetLastError()
            if errorCode != ERROR_SUCCESS
            {
                try failWinError(errorCode)
            }
        }

        return low
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func SetFilePointerEx(hFile: HANDLE, liDistanceToMove: LARGE_INTEGER, lpNewFilePointer: maybe *LARGE_INTEGER, dwMoveMethod: DWORD) fail
    {
        if not Win32Priv.SetFilePointerEx(hFile, liDistanceToMove, lpNewFilePointer, dwMoveMethod)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("lpFileInformation holds dwBufferSize bytes"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFileInformationByHandleEx(hFile: HANDLE, fileInformationClass: FILE_INFO_BY_HANDLE_CLASS, lpFileInformation: LPVOID, dwBufferSize: DWORD) fail
    {
        if not Win32Priv.GetFileInformationByHandleEx(hFile, fileInformationClass, lpFileInformation, dwBufferSize)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("lpFileInformation holds dwBufferSize bytes"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func SetFileInformationByHandle(hFile: HANDLE, fileInformationClass: FILE_INFO_BY_HANDLE_CLASS, lpFileInformation: LPVOID, dwBufferSize: DWORD) fail
    {
        if not Win32Priv.SetFileInformationByHandle(hFile, fileInformationClass, lpFileInformation, dwBufferSize)
        {
            try failWinError(GetLastError())
        }
    }

    // Uses the same failure sentinel and last-error clearing as [[Win32.SetFilePointer]].
    //
    // A file whose low size word is all ones returns the failure value on success.
    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func GetFileSize(hFile: HANDLE, lpFileSizeHigh: LPDWORD)->DWORD fail
    {
        SetLastError(ERROR_SUCCESS)
        let low = Win32Priv.GetFileSize(hFile, lpFileSizeHigh)
        if low == INVALID_FILE_SIZE
        {
            let errorCode = GetLastError()
            if errorCode != ERROR_SUCCESS
            {
                try failWinError(errorCode)
            }
        }

        return low
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func GetFileSizeEx(hFile: HANDLE, lpFileSize: *LARGE_INTEGER) fail
    {
        if not Win32Priv.GetFileSizeEx(hFile, lpFileSize)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func SetEndOfFile(hFile: HANDLE) fail
    {
        if not Win32Priv.SetEndOfFile(hFile)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Trusted("Handles and numbers only, which the system checks")]
    func FlushFileBuffers(hFile: HANDLE) fail
    {
        if not Win32Priv.FlushFileBuffers(hFile)
        {
            try failWinError(GetLastError())
        }
    }

    #[Discardable,
      Swag.NeedsTrust("the name ends with a zero, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFullPathNameA(lpFileName: LPCSTR, nBufferLength: DWORD, lpBuffer: LPSTR, lpFilePart: maybe *LPSTR)->DWORD fail
    {
        let res = Win32Priv.GetFullPathNameA(lpFileName, nBufferLength, lpBuffer, lpFilePart)
        if not res
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Discardable,
      Swag.NeedsTrust("the name ends with a zero, and the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetFullPathNameW(lpFileName: LPCTSTR, nBufferLength: DWORD, lpBuffer: LPWSTR, lpFilePart: maybe *LPWSTR)->DWORD fail
    {
        let res = Win32Priv.GetFullPathNameW(lpFileName, nBufferLength, lpBuffer, lpFilePart)
        if not res
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateDirectoryA(lpPathName: LPCSTR, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES) fail
    {
        let res = Win32Priv.CreateDirectoryA(lpPathName, lpSecurityAttributes)
        if not res
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the name ends with a zero, and lpSecurityDescriptor of the attributes is a security descriptor or null"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func CreateDirectoryW(lpPathName: LPCWSTR, lpSecurityAttributes: maybe *SECURITY_ATTRIBUTES) fail
    {
        let res = Win32Priv.CreateDirectoryW(lpPathName, lpSecurityAttributes)
        if not res
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func RemoveDirectoryA(lpPathName: LPCSTR) fail
    {
        let res = Win32Priv.RemoveDirectoryA(lpPathName)
        if not res
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func RemoveDirectoryW(lpPathName: LPCWSTR) fail
    {
        let res = Win32Priv.RemoveDirectoryW(lpPathName)
        if not res
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("the buffer holds the number of characters that its size says"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func GetUserDefaultLocaleName(lpLocaleName: LPWSTR, cchLocaleName: s32)->s32 fail
    {
        let res = Win32Priv.GetUserDefaultLocaleName(lpLocaleName, cchLocaleName)
        if not res
        {
            try failWinError(GetLastError())
        }

        return res
    }
}
