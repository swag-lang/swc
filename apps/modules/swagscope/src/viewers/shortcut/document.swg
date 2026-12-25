#global internal
#global namespace Viewers.Shortcut

using Core, Gui

private const FolderAttribute = 0x10_u32

// The address of the link that opens the target. The viewer handles it; it never leaves the page.
const TargetAddress = "#scope-target"

// The kinds of file whose whole content is where something else is.
enum Kind
{
    ShellLink            // A Windows `.lnk`.
    InternetShortcut     // A Windows `.url` or `.website`.
    DesktopEntry         // A freedesktop `.desktop` launcher.
    WebLocation          // A macOS `.webloc`, `.inetloc` or `.fileloc`.
}

// One further command a desktop entry offers.
struct Action
{
    name:    String
    command: String
}

// What a shortcut records, and the reading page made of it.
//
// Reading a shortcut never resolves it: what it names is untrusted, and looking for a path on a
// share would already contact the computer it names.
struct Document
{
    fileName: String
    html:     String

    kind:              Kind
    name:              String     // Name the shortcut gives itself, or its file name.
    target:            String     // Path, address, or command line it opens.
    environmentTarget: String     // The target spelled with environment variables.
    itemPath:          String     // Path rebuilt from the shell items of a Windows shortcut.
    root:              String     // Identifier of the shell folder the target hangs from.
    relativePath:      String     // Path from the shortcut to its target.
    program:           String     // Program a desktop command starts.
    arguments:         String
    workingFolder:     String
    description:       String
    icon:              String
    iconIndex:         s32
    hotKey:            u16
    showCommand:       u32
    command:           bool     // Whether `target` is a command line rather than a path or an address.
    administrator:     bool
    terminal:          bool

    hasTargetRecord: bool     // Whether the fields below were recorded.
    attributes:      u32
    targetSize:      u32
    created:         u64     // Windows file time, or zero.
    accessed:        u64
    modified:        u64

    machine:      String
    shareName:    String
    volumeLabel:  String
    volumeSerial: u32
    driveType:    u32

    categories:    String
    mediaTypes:    String
    actions:       Array!{Action}
    trailingBytes: u64      // Bytes the file holds past the end of the shortcut.
    damaged:       bool     // Whether the file ended before the shortcut did.
}

// Returns the kind a file name announces. A shortcut is recognized by its bytes before its name.
private func namedKind(fileName: string)->Kind
{
    let extension = Path.lowercaseExtension(fileName)
    switch extension.toString()
    {
    case ".url", ".website": return .InternetShortcut
    case ".desktop":         return .DesktopEntry
    case ".webloc", ".inetloc", ".fileloc": return .WebLocation
    default:                 return .ShellLink
    }
}

// Returns the chord a shortcut key records, written the way every key is.
func hotKeyText(value: u16)->String
{
    let key = cast(u8, value & 0xFF)
    var name: String
    if (key >= '0' and key <= '9') or (key >= 'A' and key <= 'Z')
    {
        name += key
    }
    else if key >= 0x70 and key <= 0x87
    {
        name = Format.toString("F%", key - 0x6F_u8)
    }
    else
    {
        return {}
    }

    const Shift   = 0x100_u16
    const Control = 0x200_u16
    const Alt     = 0x400_u16

    var result: #returntype
    result += value & Control ? "Ctrl " : ""
    result += value & Alt ? "Alt " : ""
    result += value & Shift ? "Shift " : ""
    result += name
    return result
}

// Returns a file time, counted in 100 ns since 1601, as the calendar time it names.
private func fileTimeText(value: u64)->String
{
    const LastSecond = 253_402_300_800_u64 + 11_644_473_600     // The end of year 9999.

    if not value or value / Time.TicksPerSecond >= LastSecond
    {
        return {}
    }

    let epoch = Time.Timestamp.fromDateTime({1601, 1, 1})
    let stamp = Time.Timestamp.fromTicks(epoch.ticks + value)
    return Format.toString("% UTC", stamp.toDateTime().toString(.DateTimeIso))
}

private func driveText(type: u32)->string
{
    switch type
    {
    case 2:  return texts().ui_DriveRemovable
    case 3:  return texts().ui_DriveFixed
    case 4:  return texts().ui_DriveRemote
    case 5:  return texts().ui_DriveOptical
    case 6:  return texts().ui_DriveMemory
    default: return ""
    }
}

// Returns the name of a shell folder a shortcut can hang from.
private func rootText(identifier: string)->string
{
    let lower = String.toLower(identifier)
    switch lower.toString()
    {
    case "20d04fe0-3aea-1069-a2d8-08002b30309d":                                         return texts().root_Computer
    case "645ff040-5081-101b-9f08-00aa002f954e":                                         return texts().root_RecycleBin
    case "208d2c60-3aea-1069-a2d7-08002b30309d", "f02c1a0d-be21-4350-88b0-7367fc96ef3c": return texts().root_Network
    case "21ec2020-3aea-1069-a2dd-08002b30309d", "26ee0668-a00a-44d7-9371-beb064c98683": return texts().root_ControlPanel
    case "4234d49b-0245-4df3-b780-3893943456e1":                                         return texts().root_Applications
    default: return texts().root_Other
    }
}

// Collects the rows of one section, which is written only when it holds any.
private struct FactRows
{
    html: String
}

private impl FactRows
{
    mtd add(label, value: string, mono = false)
    {
        if not value.count
        {
            return
        }

        .html += "<tr><td class=\"name\">"
        Package.appendHtmlEscaped(ref .html, label)
        .html += mono ? "</td><td class=\"value mono\">" : "</td><td class=\"value\">"
        Package.appendHtmlEscaped(ref .html, value)
        .html += "</td></tr>"
    }

    mtd appendTo(result: *String, title: string)
    {
        if .html.isEmpty()
        {
            return
        }

        deref result += "<tr><td class=\"section\" colspan=\"2\">"
        Package.appendHtmlEscaped(result, title)
        deref result += "</td></tr>"
        deref result += .html
    }
}

impl Document
{
    // Reads a shortcut of any kind, without resolving, contacting or starting what it names.
    func load(fileName: string)->Document fail
    {
        var image: Binary.BinaryImage
        if not image.load(fileName)
        {
            // Reading the file again raises the reason the mapping could only spell.
            discard try File.info(fileName)
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var result = Document{fileName: fileName, kind: isShellLink(image.bytes) ? .ShellLink : namedKind(fileName)}
        switch result.kind
        {
        case .ShellLink:        try result.readShellLink(ref image)
        case .InternetShortcut: try result.readInternetShortcut(image.bytes)
        case .DesktopEntry:     try result.readDesktopEntry(image.bytes)
        case .WebLocation:      try result.readWebLocation(image.bytes)
        }

        if result.name.isEmpty()
        {
            result.name = Path.fileNameWithoutExtension(fileName) orelse fileName
        }

        result.writePage()
        return result
    }

    mtd const kindText()->string
    {
        switch .kind
        {
        case .ShellLink:        return texts().kind_Windows
        case .InternetShortcut: return texts().kind_Internet
        case .DesktopEntry:     return texts().kind_Desktop
        case .WebLocation:      return texts().kind_WebLocation
        }
    }

    mtd const details()->String => .kindText()

    // Returns the path the target can be opened at, or an empty text for an address or a program
    // only a search path would find.
    mtd const targetPath()->String
    {
        if .command
        {
            return Utf8.startsWith(.program, "/") ? .program : String{}
        }

        let path = addressPath(.target)
        if not path.isEmpty()
        {
            return path
        }

        return .kind == .ShellLink ? .target : String{}
    }

    mtd const canOpenTarget()->bool => Env.isWebUrl(.target) or not .targetPath().isEmpty()

    // Writes the reading page again, in the current language.
    mtd writePage()
    {
        .html = """
            <html><head><style>
            body{padding:28px 0 40px}
            h1{font-size:26px;margin:0}
            p{margin:4px 0}
            table{border-collapse:collapse;width:100%}
            td{padding:6px 0;vertical-align:top;border:0}
            .kind{font-size:13px;opacity:.7;margin-bottom:24px}
            .target{font-family:monospace;font-size:15px;overflow-wrap:anywhere}
            .about{margin-top:14px}
            .section{font-size:11px;font-weight:600;letter-spacing:.14em;text-transform:uppercase;opacity:.8;padding:30px 0 8px}
            .name{width:190px;font-size:13px;opacity:.8}
            .value{width:530px;font-size:14px;overflow-wrap:anywhere}
            .mono{font-family:monospace;font-size:13px}
            </style></head><body><h1>
            """
        Package.appendHtmlEscaped(ref .html, .name)
        .html += "</h1><p class=\"kind\">"
        Package.appendHtmlEscaped(ref .html, .kindText())
        .html += "</p>"
        .writeTarget()
        if not .description.isEmpty()
        {
            .html += "<p class=\"about\">"
            Package.appendHtmlEscaped(ref .html, .description)
            .html += "</p>"
        }

        // Every section shares one table, so their values stand on one edge.
        .html += "<table>"
        .writeOpening()
        .writeRecord()
        .writeOrigin()

        var actions: FactRows
        for ref action in .actions
        {
            actions.add(action.name, action.command, mono: true)
        }

        actions.appendTo(ref .html, texts().ui_Actions)
        .html += "</table>"
        if .trailingBytes
        {
            .writeNote(Format.toString(texts().ui_Trailing, displaySize(.trailingBytes)))
        }

        if .damaged
        {
            .writeNote(texts().ui_Damaged)
        }

        .html += "</body></html>"
    }

    private mtd writeNote(text: string)
    {
        .html += "<p class=\"about\">"
        Package.appendHtmlEscaped(ref .html, text)
        .html += "</p>"
    }

    private mtd writeTarget()
    {
        if .target.isEmpty()
        {
            .writeNote(.root.isEmpty() ? texts().ui_NoTarget : rootText(.root))
            return
        }

        let open = .canOpenTarget()
        .html += "<p class=\"target\">"
        if open
        {
            .html += Format.toString("<a href=\"%\">", TargetAddress)
        }

        Package.appendHtmlEscaped(ref .html, .target)
        .html += open ? "</a></p>" : "</p>"
    }

    private mtd writeOpening()
    {
        let strings = texts()
        var rows: FactRows
        rows.add(strings.ui_Arguments, .arguments, mono: true)
        rows.add(strings.ui_StartIn, .workingFolder, mono: true)
        rows.add(strings.ui_ShortcutKey, hotKeyText(.hotKey))
        switch .showCommand
        {
        case 1:  rows.add(strings.ui_Window, strings.ui_WindowNormal)
        case 3:  rows.add(strings.ui_Window, strings.ui_WindowMaximal)
        case 7:  rows.add(strings.ui_Window, strings.ui_WindowMinimal)
        default: break
        }

        rows.add(strings.ui_Administrator, .administrator ? strings.ui_Yes : "")
        rows.add(strings.ui_Terminal, .terminal ? strings.ui_Yes : "")
        if .environmentTarget != .target
        {
            rows.add(strings.ui_Environment, .environmentTarget, mono: true)
        }

        rows.add(strings.ui_RelativePath, .relativePath, mono: true)
        if not .icon.isEmpty()
        {
            rows.add(strings.ui_Icon, .iconIndex ? Format.toString("%, %", .icon, .iconIndex) : .icon, mono: true)
        }

        rows.add(strings.ui_Categories, .categories)
        rows.add(strings.ui_MediaTypes, .mediaTypes, mono: true)
        rows.appendTo(ref .html, strings.ui_Opening)
    }

    // The facts of the target Windows copied into the shortcut. One made for a target that was
    // never found holds only zeros, and says nothing.
    private mtd writeRecord()
    {
        if not .hasTargetRecord or (not .attributes and not .modified)
        {
            return
        }

        let strings = texts()
        let folder  = (.attributes & FolderAttribute) != 0
        var rows: FactRows
        rows.add(strings.ui_Type, folder ? strings.ui_Folder : strings.ui_File)
        if not folder
        {
            rows.add(strings.ui_Size, displaySize(.targetSize))
        }

        rows.add(strings.ui_Created, fileTimeText(.created))
        rows.add(strings.ui_Modified, fileTimeText(.modified))
        rows.add(strings.ui_Accessed, fileTimeText(.accessed))
        rows.appendTo(ref .html, strings.ui_Recorded)
    }

    private mtd writeOrigin()
    {
        let strings = texts()
        var rows: FactRows
        rows.add(strings.ui_Computer, .machine)
        rows.add(strings.ui_Share, .shareName, mono: true)
        rows.add(strings.ui_Drive, driveText(.driveType))
        rows.add(strings.ui_Volume, .volumeLabel)
        if .volumeSerial
        {
            let serial = Format.toString("%{X04}-%{X04}", .volumeSerial >> 16, .volumeSerial & 0xFFFF)
            rows.add(strings.ui_VolumeSerial, serial, mono: true)
        }

        rows.appendTo(ref .html, strings.ui_Origin)
    }
}
