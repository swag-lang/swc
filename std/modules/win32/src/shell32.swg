#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

#foreignlib("shell32")
using Swag

alias HRESULT  = s32
alias SHSTDAPI = HRESULT
alias HDROP    = maybe *const void

const S_OK    = 0_s32
const S_FALSE = 1_s32

#assert(#sizeof(HRESULT) == 4)

const CSIDL_DESKTOP                 = 0x0000             // <desktop>
const CSIDL_INTERNET                = 0x0001             // Internet Explorer (icon on desktop)
const CSIDL_PROGRAMS                = 0x0002             // Start Menu/Programs
const CSIDL_CONTROLS                = 0x0003             // My Computer/Control Panel
const CSIDL_PRINTERS                = 0x0004             // My Computer/Printers
const CSIDL_PERSONAL                = 0x0005             // My Documents
const CSIDL_FAVORITES               = 0x0006             // <user name>/Favorites
const CSIDL_STARTUP                 = 0x0007             // Start Menu/Programs/Startup
const CSIDL_RECENT                  = 0x0008             // <user name>/Recent
const CSIDL_SENDTO                  = 0x0009             // <user name>/SendTo
const CSIDL_BITBUCKET               = 0x000A             // <desktop>/Recycle Bin
const CSIDL_STARTMENU               = 0x000B             // <user name>/Start Menu
const CSIDL_MYDOCUMENTS             = CSIDL_PERSONAL     //  Personal was just a silly name for My Documents
const CSIDL_MYMUSIC                 = 0x000D             // "My Music" folder
const CSIDL_MYVIDEO                 = 0x000E             // "My Videos" folder
const CSIDL_DESKTOPDIRECTORY        = 0x0010             // <user name>/Desktop
const CSIDL_DRIVES                  = 0x0011             // My Computer
const CSIDL_NETWORK                 = 0x0012             // Network Neighborhood (My Network Places)
const CSIDL_NETHOOD                 = 0x0013             // <user name>/nethood
const CSIDL_FONTS                   = 0x0014             // windows/fonts
const CSIDL_TEMPLATES               = 0x0015
const CSIDL_COMMON_STARTMENU        = 0x0016     // All Users/Start Menu
const CSIDL_COMMON_PROGRAMS         = 0x0017     // All Users/Start Menu/Programs
const CSIDL_COMMON_STARTUP          = 0x0018     // All Users/Startup
const CSIDL_COMMON_DESKTOPDIRECTORY = 0x0019     // All Users/Desktop
const CSIDL_APPDATA                 = 0x001A     // <user name>/Application Data
const CSIDL_PRINTHOOD               = 0x001B     // <user name>/PrintHood
const CSIDL_LOCAL_APPDATA           = 0x001C     // <user name>/Local Settings/Applicaiton Data (non roaming)
const CSIDL_ALTSTARTUP              = 0x001D     // non localized startup
const CSIDL_COMMON_ALTSTARTUP       = 0x001E     // non localized common startup
const CSIDL_COMMON_FAVORITES        = 0x001F
const CSIDL_INTERNET_CACHE          = 0x0020
const CSIDL_COOKIES                 = 0x0021
const CSIDL_HISTORY                 = 0x0022
const CSIDL_COMMON_APPDATA          = 0x0023     // All Users/Application Data
const CSIDL_WINDOWS                 = 0x0024     // GetWindowsDirectory()
const CSIDL_SYSTEM                  = 0x0025     // GetSystemDirectory()
const CSIDL_PROGRAM_FILES           = 0x0026     // C:/Program Files
const CSIDL_MYPICTURES              = 0x0027     // C:/Program Files/My Pictures
const CSIDL_PROFILE                 = 0x0028     // USERPROFILE
const CSIDL_SYSTEMX86               = 0x0029     // x86 system directory on RISC
const CSIDL_PROGRAM_FILESX86        = 0x002A     // x86 C:/Program Files on RISC
const CSIDL_PROGRAM_FILES_COMMON    = 0x002B     // C:/Program Files/Common
const CSIDL_PROGRAM_FILES_COMMONX86 = 0x002C     // x86 Program Files/Common on RISC
const CSIDL_COMMON_TEMPLATES        = 0x002D     // All Users/Templates
const CSIDL_COMMON_DOCUMENTS        = 0x002E     // All Users/Documents
const CSIDL_COMMON_ADMINTOOLS       = 0x002F     // All Users/Start Menu/Programs/Administrative Tools
const CSIDL_ADMINTOOLS              = 0x0030     // <user name>/Start Menu/Programs/Administrative Tools
const CSIDL_CONNECTIONS             = 0x0031     // Network and Dial-up Connections
const CSIDL_COMMON_MUSIC            = 0x0035     // All Users/My Music
const CSIDL_COMMON_PICTURES         = 0x0036     // All Users/My Pictures
const CSIDL_COMMON_VIDEO            = 0x0037     // All Users/My Video
const CSIDL_RESOURCES               = 0x0038     // Resource Direcotry
const CSIDL_RESOURCES_LOCALIZED     = 0x0039     // Localized Resource Direcotry
const CSIDL_COMMON_OEM_LINKS        = 0x003A     // Links to All Users OEM specific apps
const CSIDL_CDBURN_AREA             = 0x003B     // USERPROFILE/Local Settings/Application Data/Microsoft/CD Burning
const CSIDL_COMPUTERSNEARME         = 0x003D     // Computers Near Me (computered from Workgroup membership)
const CSIDL_FLAG_CREATE             = 0x8000     // combine with CSIDL_ value to force folder creation in SHGetFolderPath()
const CSIDL_FLAG_DONT_VERIFY        = 0x4000     // combine with CSIDL_ value to return an unverified folder path
const CSIDL_FLAG_DONT_UNEXPAND      = 0x2000     // combine with CSIDL_ value to avoid unexpanding environment variables
const CSIDL_FLAG_NO_ALIAS           = 0x1000     // combine with CSIDL_ value to insure non-alias versions of the pidl
const CSIDL_FLAG_PER_USER_INIT      = 0x0800     // combine with CSIDL_ value to indicate per-user init (eg. upgrade)
const CSIDL_FLAG_MASK               = 0xFF00     // mask for all possible flag values

const SHGFI_ICON              = 0x000000100     // get icon
const SHGFI_DISPLAYNAME       = 0x000000200     // get display name
const SHGFI_TYPENAME          = 0x000000400     // get type name
const SHGFI_ATTRIBUTES        = 0x000000800     // get attributes
const SHGFI_ICONLOCATION      = 0x000001000     // get icon location
const SHGFI_EXETYPE           = 0x000002000     // return exe type
const SHGFI_SYSICONINDEX      = 0x000004000     // get system icon index
const SHGFI_LINKOVERLAY       = 0x000008000     // put a link overlay on icon
const SHGFI_SELECTED          = 0x000010000     // show icon in selected state
const SHGFI_ATTR_SPECIFIED    = 0x000020000     // get only specified attributes
const SHGFI_LARGEICON         = 0x000000000     // get large icon
const SHGFI_SMALLICON         = 0x000000001     // get small icon
const SHGFI_OPENICON          = 0x000000002     // get open icon
const SHGFI_SHELLICONSIZE     = 0x000000004     // get shell size icon
const SHGFI_PIDL              = 0x000000008     // pszPath is a pidl
const SHGFI_USEFILEATTRIBUTES = 0x000000010     // use passed dwFileAttribute
const SHGFI_ADDOVERLAYS       = 0x000000020     // apply the appropriate overlays
const SHGFI_OVERLAYINDEX      = 0x000000040     // Get the index of the overlay

const SHGSI_ICONLOCATION  = 0     // you always get the icon location
const SHGSI_ICON          = SHGFI_ICON
const SHGSI_SYSICONINDEX  = SHGFI_SYSICONINDEX
const SHGSI_LINKOVERLAY   = SHGFI_LINKOVERLAY
const SHGSI_SELECTED      = SHGFI_SELECTED
const SHGSI_LARGEICON     = SHGFI_LARGEICON
const SHGSI_SMALLICON     = SHGFI_SMALLICON
const SHGSI_SHELLICONSIZE = SHGFI_SHELLICONSIZE

enum SHSTOCKICONID
{
    SIID_DOCNOASSOC        = 0       // document (blank page) no associated program
    SIID_DOCASSOC          = 1       // document with an associated program
    SIID_APPLICATION       = 2       // generic application with no custom icon
    SIID_FOLDER            = 3       // folder (closed)
    SIID_FOLDEROPEN        = 4       // folder (open)
    SIID_DRIVE525          = 5       // 5.25" floppy disk drive
    SIID_DRIVE35           = 6       // 3.5" floppy disk drive
    SIID_DRIVEREMOVE       = 7       // removable drive
    SIID_DRIVEFIXED        = 8       // fixed (hard disk) drive
    SIID_DRIVENET          = 9       // network drive
    SIID_DRIVENETDISABLED  = 10      // disconnected network drive
    SIID_DRIVECD           = 11      // CD drive
    SIID_DRIVERAM          = 12      // RAM disk drive
    SIID_WORLD             = 13      // entire network
    SIID_SERVER            = 15      // a computer on the network
    SIID_PRINTER           = 16      // printer
    SIID_MYNETWORK         = 17      // My network places
    SIID_FIND              = 22      // Find
    SIID_HELP              = 23      // Help
    SIID_SHARE             = 28      // overlay for shared items
    SIID_LINK              = 29      // overlay for shortcuts to items
    SIID_SLOWFILE          = 30      // overlay for slow items
    SIID_RECYCLER          = 31      // empty recycle bin
    SIID_RECYCLERFULL      = 32      // full recycle bin
    SIID_MEDIACDAUDIO      = 40      // Audio CD Media
    SIID_LOCK              = 47      // Security lock
    SIID_AUTOLIST          = 49      // AutoList
    SIID_PRINTERNET        = 50      // Network printer
    SIID_SERVERSHARE       = 51      // Server share
    SIID_PRINTERFAX        = 52      // Fax printer
    SIID_PRINTERFAXNET     = 53      // Networked Fax Printer
    SIID_PRINTERFILE       = 54      // Print to File
    SIID_STACK             = 55      // Stack
    SIID_MEDIASVCD         = 56      // SVCD Media
    SIID_STUFFEDFOLDER     = 57      // Folder containing other items
    SIID_DRIVEUNKNOWN      = 58      // Unknown drive
    SIID_DRIVEDVD          = 59      // DVD Drive
    SIID_MEDIADVD          = 60      // DVD Media
    SIID_MEDIADVDRAM       = 61      // DVD-RAM Media
    SIID_MEDIADVDRW        = 62      // DVD-RW Media
    SIID_MEDIADVDR         = 63      // DVD-R Media
    SIID_MEDIADVDROM       = 64      // DVD-ROM Media
    SIID_MEDIACDAUDIOPLUS  = 65      // CD+ (Enhanced CD) Media
    SIID_MEDIACDRW         = 66      // CD-RW Media
    SIID_MEDIACDR          = 67      // CD-R Media
    SIID_MEDIACDBURN       = 68      // Burning CD
    SIID_MEDIABLANKCD      = 69      // Blank CD Media
    SIID_MEDIACDROM        = 70      // CD-ROM Media
    SIID_AUDIOFILES        = 71      // Audio files
    SIID_IMAGEFILES        = 72      // Image files
    SIID_VIDEOFILES        = 73      // Video files
    SIID_MIXEDFILES        = 74      // Mixed files
    SIID_FOLDERBACK        = 75      // Folder back
    SIID_FOLDERFRONT       = 76      // Folder front
    SIID_SHIELD            = 77      // Security shield. Use for UAC prompts only.
    SIID_WARNING           = 78      // Warning
    SIID_INFO              = 79      // Informational
    SIID_ERROR             = 80      // Error
    SIID_KEY               = 81      // Key / Secure
    SIID_SOFTWARE          = 82      // Software
    SIID_RENAME            = 83      // Rename
    SIID_DELETE            = 84      // Delete
    SIID_MEDIAAUDIODVD     = 85      // Audio DVD Media
    SIID_MEDIAMOVIEDVD     = 86      // Movie DVD Media
    SIID_MEDIAENHANCEDCD   = 87      // Enhanced CD Media
    SIID_MEDIAENHANCEDDVD  = 88      // Enhanced DVD Media
    SIID_MEDIAHDDVD        = 89      // HD-DVD Media
    SIID_MEDIABLURAY       = 90      // BluRay Media
    SIID_MEDIAVCD          = 91      // VCD Media
    SIID_MEDIADVDPLUSR     = 92      // DVD+R Media
    SIID_MEDIADVDPLUSRW    = 93      // DVD+RW Media
    SIID_DESKTOPPC         = 94      // desktop computer
    SIID_MOBILEPC          = 95      // mobile computer (laptop/notebook)
    SIID_USERS             = 96      // users
    SIID_MEDIASMARTMEDIA   = 97      // Smart Media
    SIID_MEDIACOMPACTFLASH = 98      // Compact Flash
    SIID_DEVICECELLPHONE   = 99      // Cell phone
    SIID_DEVICECAMERA      = 100     // Camera
    SIID_DEVICEVIDEOCAMERA = 101     // Video camera
    SIID_DEVICEAUDIOPLAYER = 102     // Audio player
    SIID_NETWORKCONNECT    = 103     // Connect to network
    SIID_INTERNET          = 104     // Internet
    SIID_ZIPFILE           = 105     // ZIP file
    SIID_SETTINGS          = 106     // Settings
    // 107-131 are private Vista RTM icons
    // 132-159 for SP1 icons
    SIID_DRIVEHDDVD     = 132     // HDDVD Drive (all types)
    SIID_DRIVEBD        = 133     // BluRay Drive (all types)
    SIID_MEDIAHDDVDROM  = 134     // HDDVD-ROM Media
    SIID_MEDIAHDDVDR    = 135     // HDDVD-R Media
    SIID_MEDIAHDDVDRAM  = 136     // HDDVD-RAM Media
    SIID_MEDIABDROM     = 137     // BluRay ROM Media
    SIID_MEDIABDR       = 138     // BluRay R Media
    SIID_MEDIABDRE      = 139     // BluRay RE Media (Rewriable and RAM)
    SIID_CLUSTEREDDRIVE = 140     // Clustered disk
    // 160+ are for Windows 7 icons
    SIID_MAX_ICONS = 181
}

struct SHFILEINFOA
{
    public
    {
        hIcon:         HICON
        iIcon:         s32
        dwAttributes:  DWORD
        szDisplayName: [MAX_PATH] CHAR
        szTypeName:    [80] CHAR
    }
}

struct SHFILEINFOW
{
    public
    {
        hIcon:         HICON
        iIcon:         s32
        dwAttributes:  DWORD
        szDisplayName: [MAX_PATH] WCHAR
        szTypeName:    [80] WCHAR
    }
}

struct SHSTOCKICONINFO
{
    public
    {
        cbSize:         DWORD
        hIcon:          HICON
        iSysImageIndex: s32
        iIcon:          s32
        szPath:         [MAX_PATH] WCHAR
    }
}

struct DROPFILES
{
    public
    {
        pFiles: DWORD
        pt:     POINT
        fNC:    BOOL
        fWide:  BOOL
    }
}

#assert(#sizeof(DROPFILES) == 20)

struct GUID
{
    public
    {
        Data1: u32
        Data2: u16
        Data3: u16
        Data4: [8] u8
    }
}

// Known folder identifier for the current user's Downloads directory (`FOLDERID_Downloads`).
const FOLDERID_Downloads = GUID{0x374DE290, 0x123F, 0x4565, [0x91, 0x64, 0x39, 0xC4, 0x92, 0x5E, 0x46, 0x7B]}

// Registered formats for files held in memory rather than on disk.
//
// The group descriptor lists what is offered, and one `FileContents` medium per index
// carries the bytes. This is how a mail client hands over an attachment.
const CFSTR_FILEDESCRIPTORW = "FileGroupDescriptorW"
const CFSTR_FILECONTENTS    = "FileContents"

// Which fields of a [[Win32.FILEDESCRIPTORW]] the source actually filled in.
const FD_CLSID      = 0x00000001_u32
const FD_SIZEPOINT  = 0x00000002_u32
const FD_ATTRIBUTES = 0x00000004_u32
const FD_CREATETIME = 0x00000008_u32
const FD_ACCESSTIME = 0x00000010_u32
const FD_WRITESTIME = 0x00000020_u32
const FD_FILESIZE   = 0x00000040_u32
const FD_PROGRESSUI = 0x00004000_u32
const FD_LINKUI     = 0x00008000_u32
const FD_UNICODE    = 0x80000000_u32

struct SIZEL
{
    public
    {
        cx: LONG
        cy: LONG
    }
}

struct FILEDESCRIPTORW
{
    public
    {
        dwFlags:          DWORD
        clsid:            GUID
        sizel:            SIZEL
        pointl:           POINTL
        dwFileAttributes: DWORD
        ftCreationTime:   FILETIME
        ftLastAccessTime: FILETIME
        ftLastWriteTime:  FILETIME
        nFileSizeHigh:    DWORD
        nFileSizeLow:     DWORD
        cFileName:        [MAX_PATH] WCHAR
    }
}

// Header followed by `cItems` file descriptors.
//
// The declared array is the first descriptor rather than the whole list.
struct FILEGROUPDESCRIPTORW
{
    public
    {
        cItems: UINT
        fgd:    [1] FILEDESCRIPTORW
    }
}

#assert(#sizeof(FILEDESCRIPTORW) == 592)
#assert(#sizeof(FILEGROUPDESCRIPTORW) == 596)

// The shell object that draws the picture under the pointer for both sides of a drag.
const CLSID_DragDropHelper  = GUID{0x4657278A, 0x411B, 0x11D2, [0x83, 0x9A, 0x00, 0xC0, 0x4F, 0xD9, 0x18, 0xD0]}
const IID_IDropTargetHelper = GUID{0x4657278B, 0x411B, 0x11D2, [0x83, 0x9A, 0x00, 0xC0, 0x4F, 0xD9, 0x18, 0xD0]}
const IID_IDragSourceHelper = GUID{0xDE5BF786, 0x477A, 0x11D2, [0x83, 0x9D, 0x00, 0xC0, 0x4F, 0xD9, 0x18, 0xD0]}

// Color key indicating that a picture has no transparent color.
//
// A bitmap carrying its own alpha uses this value.
const CLR_NONE = 0xFFFFFFFF_u32

// The picture a source hands the drag helper, and where the pointer sits inside it.
//
// The bitmap becomes the helper's once `InitializeFromBitmap` succeeds, so the caller neither
// deletes it nor uses it again.
struct SHDRAGIMAGE
{
    public
    {
        sizeDragImage: SIZEL
        ptOffset:      POINT
        hbmpDragImage: HBITMAP
        crColorKey:    COLORREF
    }
}

#assert(#sizeof(SHDRAGIMAGE) == 32)

struct IDropTargetHelper
{
    #[Swag.View]
    public lpVtbl: *IDropTargetHelperVtbl
}

#[Swag.CallingConvention(.C)]
struct IDropTargetHelperVtbl
{
    public
    {
        QueryInterface: func(*IDropTargetHelper, *const GUID, *LPVOID)->HRESULT
        AddRef:         func(*IDropTargetHelper)->ULONG
        Release:        func(*IDropTargetHelper)->ULONG
        DragEnter:      func(*IDropTargetHelper, HWND, maybe *IDataObject, *POINT, DWORD)->HRESULT
        DragLeave:      func(*IDropTargetHelper)->HRESULT
        DragOver:       func(*IDropTargetHelper, *POINT, DWORD)->HRESULT
        Drop:           func(*IDropTargetHelper, maybe *IDataObject, *POINT, DWORD)->HRESULT
    }
}

struct IDragSourceHelper
{
    #[Swag.View]
    public lpVtbl: *IDragSourceHelperVtbl
}

#[Swag.CallingConvention(.C)]
struct IDragSourceHelperVtbl
{
    public
    {
        QueryInterface:       func(*IDragSourceHelper, *const GUID, *LPVOID)->HRESULT
        AddRef:               func(*IDragSourceHelper)->ULONG
        Release:              func(*IDragSourceHelper)->ULONG
        InitializeFromBitmap: func(*IDragSourceHelper, *SHDRAGIMAGE, *IDataObject)->HRESULT
        InitializeFromWindow: func(*IDragSourceHelper, HWND, *POINT, *IDataObject)->HRESULT
    }
}

const NIM_ADD        = 0x00000000
const NIM_MODIFY     = 0x00000001
const NIM_DELETE     = 0x00000002
const NIM_SETFOCUS   = 0x00000003
const NIM_SETVERSION = 0x00000004

const NIF_MESSAGE  = 0x00000001
const NIF_ICON     = 0x00000002
const NIF_TIP      = 0x00000004
const NIF_STATE    = 0x00000008
const NIF_INFO     = 0x00000010
const NIF_GUID     = 0x00000020
const NIF_REALTIME = 0x00000040
const NIF_SHOWTIP  = 0x00000080

const NIIF_NONE               = 0x00000000
const NIIF_INFO               = 0x00000001
const NIIF_WARNING            = 0x00000002
const NIIF_ERROR              = 0x00000003
const NIIF_USER               = 0x00000004
const NIIF_NOSOUND            = 0x00000010
const NIIF_LARGE_ICON         = 0x00000020
const NIIF_RESPECT_QUIET_TIME = 0x00000080

struct NOTIFYICONDATAA
{
    public
    {
        cbSize:               DWORD
        hWnd:                 HWND
        uID:                  UINT
        uFlags:               UINT
        uCallbackMessage:     UINT
        hIcon:                HICON
        szTip:                [128] CHAR
        dwState:              DWORD
        dwStateMask:          DWORD
        szInfo:               [256] CHAR
        using DUMMYUNIONNAME: union
        {
            uTimeout: UINT
            uVersion: UINT
        }
        szInfoTitle:  [64] CHAR
        dwInfoFlags:  DWORD
        guidItem:     GUID
        hBalloonIcon: HICON
    }
}

struct NOTIFYICONDATAW
{
    public
    {
        cbSize:               DWORD
        hWnd:                 HWND
        uID:                  UINT
        uFlags:               UINT
        uCallbackMessage:     UINT
        hIcon:                HICON
        szTip:                [128] WCHAR
        dwState:              DWORD
        dwStateMask:          DWORD
        szInfo:               [256] WCHAR
        using DUMMYUNIONNAME: union
        {
            uTimeout: UINT
            uVersion: UINT
        }
        szInfoTitle:  [64] WCHAR
        dwInfoFlags:  DWORD
        guidItem:     GUID
        hBalloonIcon: HICON
    }
}

const SEE_MASK_NOCLOSEPROCESS = 0x00000040_u32
const SEE_MASK_NOASYNC        = 0x00000100_u32

// Parameters and result of [[Win32.ShellExecuteExW]].
struct SHELLEXECUTEINFOW
{
    public
    {
        cbSize: DWORD
        fMask:  ULONG
        hwnd:   HWND
        #[Swag.View]
        lpVerb: LPCWSTR
        #[Swag.View]
        lpFile: LPCWSTR
        #[Swag.View]
        lpParameters: LPCWSTR
        #[Swag.View]
        lpDirectory: LPCWSTR
        nShow:       INT
        hInstApp:    HINSTANCE
        lpIDList:    LPVOID
        #[Swag.View]
        lpClass:   LPCWSTR
        hkeyClass: HKEY
        dwHotKey:  DWORD
        hMonitor:  HANDLE
        hProcess:  HANDLE
    }
}

struct NOTIFYICONIDENTIFIER
{
    public
    {
        cbSize:   DWORD
        hWnd:     HWND
        uID:      UINT
        guidItem: GUID
    }
}

internal namespace Shell32Priv
{
    #[Foreign("shell32", callconv: Swag.CallConv.C)]
    {
        func SHGetSpecialFolderPathA(hwnd: HWND, pszPath: LPSTR, csidl: s32, fCreate: BOOL)->BOOL
        func SHGetSpecialFolderPathW(hwnd: HWND, pszPath: LPWSTR, csidl: s32, fCreate: BOOL)->BOOL
        func ExtractIconExA(lpszFile: LPCSTR, nIconIndex: s32, phiconLarge: maybe *HICON, phiconSmall: maybe *HICON, nIcons: UINT)->UINT
        func ExtractIconExW(lpszFile: LPCWSTR, nIconIndex: s32, phiconLarge: maybe *HICON, phiconSmall: maybe *HICON, nIcons: UINT)->UINT
        func SHGetStockIconInfo(siid: SHSTOCKICONID, uFlags: UINT, psii: *SHSTOCKICONINFO)->SHSTDAPI
        func Shell_NotifyIconA(dwMessage: DWORD, lpData: *NOTIFYICONDATAA)->BOOL
        func Shell_NotifyIconW(dwMessage: DWORD, lpData: *NOTIFYICONDATAW)->BOOL
        func Shell_NotifyIconGetRect(identifier: *const NOTIFYICONIDENTIFIER, iconLocation: *RECT)->SHSTDAPI
        func ShellExecuteA(hwnd: HWND, lpOperation: LPCSTR, lpFile: LPCSTR, lpParameters: LPCSTR, lpDirectory: LPCSTR, nShowCmd: INT)->HINSTANCE
            where result from nothing
        func ShellExecuteExW(pExecInfo: *SHELLEXECUTEINFOW)->BOOL
        func ShellExecuteW(hwnd: HWND, lpOperation: LPCWSTR, lpFile: LPCWSTR, lpParameters: LPCWSTR, lpDirectory: LPCWSTR, nShowCmd: INT)->HINSTANCE
            where result from nothing
    }
}

#[Foreign("shell32", callconv: Swag.CallConv.C)]
{
    func IsUserAnAdmin()->BOOL
    func SHParseDisplayName(pszName: PCWSTR, pbc: maybe *IBindCtx, ppidl: *PIDLIST_ABSOLUTE, sfgaoIn: SFGAOF, psfgaoOut: maybe *SFGAOF)->HRESULT
    func SHCreateShellItemArrayFromIDLists(cidl: UINT, rgpidl: [*] const PCIDLIST_ABSOLUTE, ppsiItemArray: *maybe *IShellItemArray)->HRESULT
    func SHGetFileInfoA(pszPath: LPCSTR, dwFileAttributes: DWORD, psfi: *SHFILEINFOA, cbFileInfo: UINT, uFlags: UINT)->DWORD_PTR
    func SHGetFileInfoW(pszPath: LPCWSTR, dwFileAttributes: DWORD, psfi: *SHFILEINFOW, cbFileInfo: UINT, uFlags: UINT)->DWORD_PTR

    // Allocates the returned UTF-16 path with CoTaskMemAlloc; callers release it with CoTaskMemFree, even on failure.
    func SHGetKnownFolderPath(rfid: *const GUID, dwFlags: DWORD, hToken: HANDLE, ppszPath: maybe *LPWSTR)->HRESULT
    func DragAcceptFiles(hWnd: HWND, fAccept: BOOL)
    func DragQueryFileW(hDrop: HDROP, iFile: UINT, lpszFile: maybe LPWSTR, cch: UINT)->UINT
    func DragQueryPoint(hDrop: HDROP, ppt: *POINT)->BOOL
    func DragFinish(hDrop: HDROP)
    func SHChangeNotify(wEventId: LONG, uFlags: UINT, dwItem1: maybe *const void, dwItem2: maybe *const void)
}

const SHCNE_ASSOCCHANGED = 0x08000000_s32
const SHCNF_IDLIST       = 0x0000_u32

// Who calls these functions answers for what the arguments show and for how much of it there is, as with the
// functions of the system that receive them: 'Swag.NeedsTrust' tells which ones ask this of a strict caller.
#[Inline]
{
    #[Swag.NeedsTrust("pszPath holds MAX_PATH characters"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func SHGetSpecialFolderPathA(hwnd: HWND, pszPath: LPSTR, csidl: s32, fCreate: BOOL) fail
    {
        if not Shell32Priv.SHGetSpecialFolderPathA(hwnd, pszPath, csidl, fCreate)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("pszPath holds MAX_PATH characters"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func SHGetSpecialFolderPathW(hwnd: HWND, pszPath: LPWSTR, csidl: s32, fCreate: BOOL) fail
    {
        if not Shell32Priv.SHGetSpecialFolderPathW(hwnd, pszPath, csidl, fCreate)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.Discardable,
      Swag.NeedsTrust("the name ends with a zero, and each array holds nIcons handles"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ExtractIconExA(lpszFile: LPCSTR, nIconIndex: s32, phiconLarge: maybe *HICON, phiconSmall: maybe *HICON, nIcons: UINT)->UINT fail
    {
        let res = Shell32Priv.ExtractIconExA(lpszFile, nIconIndex, phiconLarge, phiconSmall, nIcons)
        if res == Swag.U32.Max
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.Discardable,
      Swag.NeedsTrust("the name ends with a zero, and each array holds nIcons handles"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ExtractIconExW(lpszFile: LPCWSTR, nIconIndex: s32, phiconLarge: maybe *HICON, phiconSmall: maybe *HICON, nIcons: UINT)->UINT fail
    {
        let res = Shell32Priv.ExtractIconExW(lpszFile, nIconIndex, phiconLarge, phiconSmall, nIcons)
        if res == Swag.U32.Max
        {
            try failWinError(GetLastError())
        }

        return res
    }

    #[Swag.Trusted("The system reads and writes only the values that the types of the pointers hold")]
    func SHGetStockIconInfo(siid: SHSTOCKICONID, uFlags: UINT, psii: *SHSTOCKICONINFO) fail
    {
        let result = Shell32Priv.SHGetStockIconInfo(siid, uFlags, psii)
        if result != S_OK
        {
            try failWinError(cast #bit (u32, result))
        }
    }

    #[Swag.NeedsTrust("lpData.cbSize is not larger than the structure, and its handles are right"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func Shell_NotifyIconA(dwMessage: DWORD, lpData: *NOTIFYICONDATAA) fail
    {
        if not Shell32Priv.Shell_NotifyIconA(dwMessage, lpData)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("lpData.cbSize is not larger than the structure, and its handles are right"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func Shell_NotifyIconW(dwMessage: DWORD, lpData: *NOTIFYICONDATAW) fail
    {
        if not Shell32Priv.Shell_NotifyIconW(dwMessage, lpData)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("identifier.cbSize is not larger than the structure"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func Shell_NotifyIconGetRect(identifier: *const NOTIFYICONIDENTIFIER, iconLocation: *RECT)->SHSTDAPI =>
        Shell32Priv.Shell_NotifyIconGetRect(identifier, iconLocation)

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ShellExecuteA(hwnd: HWND, lpOperation: LPCSTR, lpFile: LPCSTR, lpParameters: LPCSTR, lpDirectory: LPCSTR, nShowCmd: INT)->HINSTANCE fail
        where result from nothing
    {
        let result = Shell32Priv.ShellExecuteA(hwnd, lpOperation, lpFile, lpParameters, lpDirectory, nShowCmd)
        if cast(u64, result) <= 32
        {
            try failWinError(GetLastError())
        }

        return result
    }

    // Launches the registered shell verb and reports the native failure code.
    #[Swag.NeedsTrust("info.cbSize is the size of the structure, its strings end with a zero, and its other pointers are right"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ShellExecuteExW(info: *SHELLEXECUTEINFOW) fail
    {
        if not Shell32Priv.ShellExecuteExW(info)
        {
            try failWinError(GetLastError())
        }
    }

    #[Swag.NeedsTrust("each string ends with a zero"),
      Swag.Trusted("The arguments go unchanged to the system, and the callers answer for what 'NeedsTrust' says")]
    func ShellExecuteW(hwnd: HWND, lpOperation: LPCWSTR, lpFile: LPCWSTR, lpParameters: LPCWSTR, lpDirectory: LPCWSTR, nShowCmd: INT)->HINSTANCE fail
        where result from nothing
    {
        let result = Shell32Priv.ShellExecuteW(hwnd, lpOperation, lpFile, lpParameters, lpDirectory, nShowCmd)
        if cast(u64, result) <= 32
        {
            try failWinError(GetLastError())
        }

        return result
    }
}
