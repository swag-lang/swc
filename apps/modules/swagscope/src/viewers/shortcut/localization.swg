#global internal
#global namespace Viewers.Shortcut

using Core, Gui

// Visible strings of the shortcut viewer.
struct Texts
{
    ui_Name:      string = "Shortcut"
    ui_Preparing: string = "Reading the shortcut"

    kind_Windows:     string = "Windows shortcut"
    kind_Internet:    string = "Internet shortcut"
    kind_Desktop:     string = "Desktop entry"
    kind_WebLocation: string = "Web location"

    ui_Opening:  string = "Opening"
    ui_Recorded: string = "Target when last seen"
    ui_Origin:   string = "Origin"
    ui_Actions:  string = "Actions"

    ui_Arguments:      string = "Arguments"
    ui_StartIn:        string = "Start in"
    ui_RelativePath:   string = "Relative path"
    ui_Environment:    string = "With variables"
    ui_ShortcutKey:    string = "Shortcut key"
    ui_Window:         string = "Window"
    ui_WindowNormal:   string = "Normal"
    ui_WindowMaximal:  string = "Maximized"
    ui_WindowMinimal:  string = "Minimized"
    ui_Administrator:  string = "Run as administrator"
    ui_Terminal:       string = "Run in a terminal"
    ui_Yes:            string = "Yes"
    ui_Icon:           string = "Icon"
    ui_Categories:     string = "Categories"
    ui_MediaTypes:     string = "Opens"
    ui_Type:           string = "Type"
    ui_Folder:         string = "Folder"
    ui_File:           string = "File"
    ui_Size:           string = "Size"
    ui_Created:        string = "Created"
    ui_Modified:       string = "Modified"
    ui_Accessed:       string = "Accessed"
    ui_Computer:       string = "Computer"
    ui_Volume:         string = "Volume"
    ui_VolumeSerial:   string = "Volume serial number"
    ui_Drive:          string = "Drive"
    ui_Share:          string = "Network share"
    ui_DriveRemovable: string = "Removable drive"
    ui_DriveFixed:     string = "Local drive"
    ui_DriveRemote:    string = "Network drive"
    ui_DriveOptical:   string = "Optical drive"
    ui_DriveMemory:    string = "Memory drive"

    root_Computer:     string = "This PC"
    root_RecycleBin:   string = "Recycle Bin"
    root_Network:      string = "Network"
    root_ControlPanel: string = "Control Panel"
    root_Applications: string = "Installed application"
    root_Other:        string = "Windows system item"

    ui_NoTarget: string = "No target is recorded."
    ui_Trailing: string = "The file holds % of data after the shortcut."
    ui_Damaged:  string = "The file ends before the shortcut does. What could be read is shown."

    cmd_OpenTarget: string = "Open Target"
    cmd_CopyTarget: string = "Copy Target"
    ui_Copied:      string = "Target copied."
    ui_NotFound:    string = "The target is not on this computer."

    err_Invalid:  string = "This shortcut has a damaged structure."
    err_NoTarget: string = "This shortcut names no address."
    err_TooLarge: string = "This shortcut is too large to open safely."
}

private const FrenchStringsName = "lang/fr/scope.shortcut.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.shortcut.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.shortcut")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
