#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export
#global if #os == Swag.TargetOs.Windows

#foreignlib("winspool")

const PRINTER_ENUM_LOCAL       = 0x00000002_u32
const PRINTER_ENUM_CONNECTIONS = 0x00000004_u32

const PRINTER_ATTRIBUTE_FAX = 0x00004000_u32

const DM_ORIENTATION = 0x00000001_u32
const DM_PAPERSIZE   = 0x00000002_u32
const DM_PAPERLENGTH = 0x00000004_u32
const DM_PAPERWIDTH  = 0x00000008_u32
const DM_COPIES      = 0x00000100_u32

const DM_OUT_BUFFER = 2_u32
const DM_IN_BUFFER  = 8_u32

const DMORIENT_PORTRAIT  = 1_s16
const DMORIENT_LANDSCAPE = 2_s16
const DMPAPER_LETTER     = 1_s16
const DMPAPER_LEGAL      = 5_s16
const DMPAPER_A4         = 9_s16

struct DEVMODEW
{
    public
    {
        dmDeviceName:    [32] WCHAR
        dmSpecVersion:   WORD
        dmDriverVersion: WORD
        dmSize:          WORD
        dmDriverExtra:   WORD
        dmFields:        DWORD

        using DUMMYUNIONNAME: union
        {
            using DUMMYSTRUCTNAME: struct
            {
                dmOrientation:   SHORT
                dmPaperSize:     SHORT
                dmPaperLength:   SHORT
                dmPaperWidth:    SHORT
                dmScale:         SHORT
                dmCopies:        SHORT
                dmDefaultSource: SHORT
                dmPrintQuality:  SHORT
            }

            using DUMMYSTRUCTNAME2: struct
            {
                dmPosition: POINTL
                dmDisplayOrientation: DWORD
                dmDisplayFixedOutput: DWORD
            }
        }

        dmColor:       SHORT
        dmDuplex:      SHORT
        dmYResolution: SHORT
        dmTTOption:    SHORT
        dmCollate:     SHORT
        dmFormName:    [32] WCHAR
        dmLogPixels:   WORD
        dmBitsPerPel:  DWORD
        dmPelsWidth:   DWORD
        dmPelsHeight:  DWORD

        using DUMMYUNIONNAME2: union
        {
            dmDisplayFlags: DWORD
            dmNup: DWORD
        }

        dmDisplayFrequency: DWORD
        dmICMMethod:        DWORD
        dmICMIntent:        DWORD
        dmMediaType:        DWORD
        dmDitherType:       DWORD
        dmReserved1:        DWORD
        dmReserved2:        DWORD
        dmPanningWidth:     DWORD
        dmPanningHeight:    DWORD
    }
}

struct PRINTER_INFO_4W
{
    public
    {
        #[Swag.View]
        pPrinterName: LPWSTR
        #[Swag.View]
        pServerName: LPWSTR
        Attributes:  DWORD
    }
}

struct PRINTER_INFO_5W
{
    public
    {
        #[Swag.View]
        pPrinterName: LPWSTR
        #[Swag.View]
        pPortName:                LPWSTR
        Attributes:               DWORD
        DeviceNotSelectedTimeout: DWORD
        TransmissionRetryTimeout: DWORD
    }
}

struct PRINTER_DEFAULTSW
{
    public
    {
        #[Swag.View]
        pDatatype: LPWSTR
        #[Swag.View]
        pDevMode:      maybe *DEVMODEW
        DesiredAccess: DWORD
    }
}

#[Swag.Foreign("winspool.drv", callconv: Swag.CallConv.C), Swag.Discardable]
{
    func EnumPrintersW(flags: DWORD, name: LPWSTR, level: DWORD, printers: maybe [*] BYTE, size: DWORD, needed, returned: *DWORD)->BOOL
    func GetDefaultPrinterW(name: LPWSTR, length: *DWORD)->BOOL
    func OpenPrinterW(name: LPWSTR, printer: *HANDLE, defaults: maybe *PRINTER_DEFAULTSW)->BOOL
    func GetPrinterW(printer: HANDLE, level: DWORD, info: maybe [*] BYTE, size: DWORD, needed: *DWORD)->BOOL
    func ClosePrinter(printer: HANDLE)->BOOL
    func DocumentPropertiesW(wnd: HWND, printer: HANDLE, name: LPWSTR, output, input: maybe *DEVMODEW, mode: DWORD)->LONG
}

#assert(#sizeof(DEVMODEW) == 220)
