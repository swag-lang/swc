using Core, Gui

// The commands of the window.
//
// Each command is an entry of the lens, found by its name. The lens writes shortcuts beside their
// commands. The context menu and the unfolded card offer the same commands by identifier.
namespace VaultCommands
{
    const Lens             = "vault.lens"
    const NewVault         = "vault.new"
    const OpenFile         = "vault.openFile"
    const SelectVault      = "vault.select"
    const Vaults           = "vault.vaults"
    const Options          = "vault.options"
    const Mount            = "vault.mount"
    const Unmount          = "vault.unmount"
    const OpenDrive        = "vault.openDrive"
    const CreateContainer  = "vault.createContainer"
    const ChooseLocation   = "vault.chooseLocation"
    const CreateKeyFiles   = "vault.createKeyFiles"
    const UnlockKeyFiles   = "vault.unlockKeyFiles"
    const AddKeyFile       = "vault.addKeyFile"
    const GenerateKeyFile  = "vault.generateKeyFile"
    const RemoveKeyFile    = "vault.removeKeyFile"
    const EditMenu         = "vault.editMenu"
    const Shortcuts        = "vault.shortcuts"
    const ReadOnly         = "vault.readOnly"
    const ProtectHidden    = "vault.protectHidden"
    const AtStartup        = "vault.atStartup"
    const ChangePassword   = "vault.changePassword"
    const ChangeKeyFiles   = "vault.changeKeyFiles"
    const Resize           = "vault.resize"
    const CreateHidden     = "vault.createHidden"
    const Forget           = "vault.forget"
    const Stop             = "vault.stop"
    const PrivacyMode      = "vault.privacyMode"
    const UnmountOnLock    = "vault.unmountOnLock"
    const UnmountOnSuspend = "vault.unmountOnSuspend"
    const UnmountOnIdle    = "vault.unmountOnIdle"
    const IdleTimeout      = "vault.idleTimeout"
    const IdleTimeouts     = ["vault.idle.5", "vault.idle.15", "vault.idle.30", "vault.idle.60"]
    const ShowWindow       = "vault.showWindow"
    const UnmountAll       = "vault.unmountAll"
    const Quit             = "vault.quit"
    const ForceUnmount     = "vault.forceUnmount"
    const Resident         = "vault.resident"
    const SessionStartup   = "vault.sessionStartup"
    const InstallWinFsp    = "vault.installWinFsp"
}

struct VaultPathOptions
{
    path: String
}

struct VaultSwitchOptions { enabled: bool }
private struct VaultIdleOptions { minutes: u32 }

impl MainWindow
{
    const VaultEditIds = [VaultCommands.ChangePassword, VaultCommands.ChangeKeyFiles, VaultCommands.Resize]

    // The lens and the row's context menu draw from the same command groups.
    const VaultCommandGroups: [5] [..] const WndId = [
        [VaultCommands.Mount, VaultCommands.OpenDrive, VaultCommands.Unmount, VaultCommands.ForceUnmount],
        [VaultCommands.ReadOnly, VaultCommands.ProtectHidden, VaultCommands.AtStartup],
        VaultEditIds,
        [VaultCommands.CreateHidden, VaultCommands.Forget],
        [VaultCommands.Stop]]

    // The actions of the chosen vault the lens offers at rest; only those that apply to it now show.
    const RestVaultIds = [VaultCommands.OpenDrive, VaultCommands.Mount, VaultCommands.Unmount, VaultCommands.Stop]

    // Creates the lens, registers every command of the window under its family, the vaults it
    // knows as a source, and the appearance. At rest the lens keeps New Vault and Open File
    // first, followed by the actions of the chosen vault.
    mtd createLens()
        where ends .keyShortcuts
    {
        with .lens = Lens.View.create(me)
        {
            .addHelp(func(id)->string => commandHelp(id))
            .addRestSource(func|window = me|(results)
            {
                let section = results.addSection(appStrings().lens_File)
                window.lens.addCommandRows(section, [VaultCommands.NewVault, VaultCommands.OpenFile, VaultCommands.Options], enabledOnly: true)
            })
            .addRestSource(func|window = me|(results) { window.describeChosenVault(results) })
            .addSource(.File, func|window = me|(results) { window.describeVaults(results) })
            .addCommand(func()->string => appStrings().lens_File, VaultCommands.NewVault, func()->string => appStrings().search_Create)
            .addCommand(func()->string => appStrings().lens_File, VaultCommands.OpenFile, func()->string => appStrings().search_Open)
            .addCommand(func()->string => appStrings().lens_Vault, VaultCommands.SelectVault, inLens: false, inMenu: false)
            .addCommands(func()->string => appStrings().lens_File, [VaultCommands.Vaults, VaultCommands.Options, VaultCommands.ShowWindow,
                                                                    VaultCommands.UnmountAll, VaultCommands.Quit, VaultCommands.Resident, VaultCommands.SessionStartup])
            for ids in VaultCommandGroups
            {
                .addCommands(func()->string => appStrings().lens_Vault, ids)
            }

            #static if SupportsWinFspInstall
            {
                .addCommands(func()->string => appStrings().lens_File, [VaultCommands.InstallWinFsp])
            }

            .addCommands(func()->string => appStrings().lens_Privacy, [VaultCommands.PrivacyMode, VaultCommands.UnmountOnLock, VaultCommands.UnmountOnSuspend,
                                                                       VaultCommands.UnmountOnIdle])
            .addCommand(func()->string => appStrings().lens_Privacy, VaultCommands.IdleTimeout, inMenu: false)
            .addSource(.Action, func|window = me|(results) { window.describeIdleTimeouts(results) })
            .addCommands(func()->string => appStrings().lens_Vault,
                         [VaultCommands.CreateContainer, VaultCommands.ChooseLocation, VaultCommands.CreateKeyFiles,
                          VaultCommands.UnlockKeyFiles, VaultCommands.AddKeyFile, VaultCommands.RemoveKeyFile,
                          VaultCommands.EditMenu, VaultCommands.Shortcuts],
                         inMenu: false)
        }

        .appearanceButton.addToLens(.lens)

        // The lens uses one chord everywhere. Escape folds the unfolded vault, or leads back to
        // the list from another page.
        .registerKeyShortcut(.Control, .Space, VaultCommands.Lens)
        .registerKeyShortcut(.Control, .N, VaultCommands.NewVault)
        .registerKeyShortcut(.Control, .O, VaultCommands.OpenFile)
        .registerKeyShortcut(.None, .Escape, VaultCommands.Vaults)
    }

    // Answers the lens at rest with the actions of the chosen vault, under its name.
    mtd describeChosenVault(results: *Lens.Results)
        where ends results.sections
    {
        if .chosenPath.isEmpty()
        {
            return
        }

        let path    = .chosenPath.toString()
        let section = results.addSection(Path.fileName(path) orelse path)
        .lens.addCommandRows(section, RestVaultIds, enabledOnly: true)
    }

    // Answers the lens with the vaults the list knows; choosing one unfolds it.
    mtd describeVaults(results: *Lens.Results)
        where ends any Theme.res.icons
        where ends results.sections
    {
        var section: maybe *Lens.Section
        for ref vault in .vaults
        {
            let path  = vault.path.toString()
            let name  = Path.fileName(path) orelse path
            var found = Lens.match(results.folded, name)
            if not found.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(appStrings().lens_Vaults)
            }

            with let entry = section.addEntry(name, #move found)
            {
                .detail     = me.vaultIdentity(path)
                .monoDetail = true
                .checked    = me.chosenPath == path
                .glyph      = me.theme().fileGlyph(path, false, me.themeMetrics().menuPopup_IconSize)
                .id         = VaultCommands.SelectVault
                .arguments.add("path:")
                .arguments.add(path)
            }
        }
    }

    // Shows the commands of the chosen vault at `surfacePos`, as a row's context menu.
    mtd showVaultMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        for ids in VaultCommandGroups
        {
            var first = true
            for id in ids
            {
                if .sendComputeCommandStateEvent(id).hidden
                {
                    continue
                }

                if first
                {
                    menu.addSeparator()
                }

                menu.addItem(id)
                first = false
            }
        }

        discard menu.doModal(surfacePos, .TopLeft, autoDestroy: true)
    }

    // Opens the modification commands from the unfolded vault's header.
    mtd showVaultEditMenu(button: *IconButton)
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        if .chosenLockedPath().count == 0
        {
            return
        }

        let menu = MenuCtrl.createPopup(button, owner: me)
        menu.addItems(VaultEditIds)
        discard menu.doModal(button, autoDestroy: true)
    }

    private mtd activeKeyFiles()->maybe *KeyFileField
    {
        let field = .list.card.keyFileList
        return .page == .List and .chosenLockedPath().count and field.isLocallyVisible() ? field : null
    }

    // Describes one command of the window for the lens and every other presenter: its name, and
    // whether it applies, is available and is in force now.
    mtd computeCommandState(evt: *CommandStateEvent)->bool
        where evt.icon.imageList keeps me
    {
        let texts    = appStrings()
        let ready    = .operation.kind == .None and not .resident.batch
        let chosen   = not .chosenPath.isEmpty()
        let drive    = .mountedDrives.find(.chosenPath)
        let locked   = chosen and drive == null
        let stopping = .operation.kind == .Create or .operation.kind == .Resize

        var name:     String
        var hidden:   bool
        var disabled: bool
        var toggle:   bool
        var checked:  bool
        var icon:     ThemeIcons
        switch evt.id
        {
        case VaultCommands.ShowWindow:
            name = texts.cmd_ShowWindow
            icon = .WndMaximize

        case VaultCommands.UnmountAll:
            name     = texts.cmd_UnmountAll
            icon     = .RemoveAll
            disabled = not ready or .mountedDrives.drives.count == 0

        case VaultCommands.Quit:
            name     = texts.cmd_Quit
            icon     = .Quit
            disabled = not ready

        case VaultCommands.Resident:
            name    = texts.ui_Resident
            icon    = .Minimize
            toggle  = true
            checked = .resident.settings.enabled

        case VaultCommands.SessionStartup:
            name     = texts.ui_SessionStartup
            icon     = .Update
            toggle   = true
            checked  = .resident.settings.startWithSession
            disabled = not .resident.settings.enabled

        case VaultCommands.Lens:
            return false

        case VaultCommands.NewVault:
            name     = texts.ui_NewVault
            icon     = .Plus
            disabled = (not .canOpenVaultFile() or .resident.batch)

        case VaultCommands.OpenFile:
            evt.help         = texts.help_OpenFile
            evt.argumentHelp = texts.args_OpenFile
            evt.argumentType = #typeof(VaultPathOptions)
            name             = texts.ui_OpenFile
            icon             = .OpenFile
            disabled         = (not .canOpenVaultFile() or .resident.batch)

        case VaultCommands.SelectVault:
            evt.help             = texts.help_SelectVault
            evt.argumentHelp     = texts.args_SelectVault
            evt.argumentType     = #typeof(VaultPathOptions)
            evt.argumentRequired = true
            name                 = texts.lens_Vaults
            icon                 = .Folder
            disabled             = not .canOpenVaultFile() or .resident.batch

        case VaultCommands.Vaults:
            name   = texts.ui_VaultsTitle
            icon   = .Folder
            hidden = .page == .List and not locked

        case VaultCommands.Options:
            name   = texts.cmd_Options
            icon   = .Settings
            hidden = .page == .Options

        case VaultCommands.InstallWinFsp:
            name     = texts.cmd_InstallWinFsp
            hidden   = not SupportsWinFspInstall or hasInstalledWinFsp()
            disabled = not ready or not .mountedDrives.drives.isEmpty()

        case VaultCommands.Mount:
            name     = texts.ui_Mount
            icon     = .Link
            hidden   = not locked
            disabled = (not .canOpenVaultFile() or .resident.batch) or not .canMount()

        case VaultCommands.Unmount:
            name     = texts.ui_Unmount
            icon     = .Minus
            hidden   = drive == null
            disabled = not ready

        case VaultCommands.ForceUnmount:
            name     = texts.cmd_ForceUnmount
            icon     = .Warning
            hidden   = drive == null
            disabled = not ready

        case VaultCommands.OpenDrive:
            icon   = .OpenExternal
            hidden = drive == null
            if drive
            {
                name = Format.toString(texts.ui_OpenDrive, drive.mountLabel)
            }

        case VaultCommands.CreateContainer:
            name     = texts.ui_CreateVault
            icon     = .Plus
            hidden   = .page != .Create
            disabled = not ready or not .canCreate()

        case VaultCommands.ChooseLocation:
            name     = texts.ui_Browse
            icon     = .OpenFile
            hidden   = .page != .Create
            disabled = not ready

        case VaultCommands.CreateKeyFiles:
            name     = texts.ui_AddKeyFilesLink
            icon     = .File
            hidden   = .page != .Create
            disabled = not ready

        case VaultCommands.UnlockKeyFiles:
            name     = texts.ui_KeyFilesLink
            icon     = .File
            hidden   = .page != .List or not locked
            disabled = not ready

        case VaultCommands.AddKeyFile, VaultCommands.RemoveKeyFile:
            if let field = .activeKeyFiles()
            {
                return field.computeKeyFileCommandState(evt)
            }

            hidden   = true
            disabled = true

        case VaultCommands.EditMenu:
            name     = texts.ui_ModifyVault
            icon     = .Edit
            hidden   = .page != .List or not locked
            disabled = not ready

        case VaultCommands.Shortcuts:
            name = Gui.strings().shortcuts_Open
            icon = .LineNumbers

        case VaultCommands.ReadOnly:
            name    = texts.ui_ReadOnly
            icon    = .Lock
            hidden  = not locked
            toggle  = true
            checked = .readOnly.isChecked()

        case VaultCommands.ProtectHidden:
            name     = texts.ui_ProtectHidden
            icon     = .Eye
            hidden   = not locked
            disabled = .readOnly.isChecked()
            toggle   = true
            checked  = .protectHiddenOnMount

        case VaultCommands.AtStartup:
            name     = texts.ui_MountAtStartup
            icon     = .Update
            hidden   = drive == null
            disabled = .privacyMode
            toggle   = true
            if drive
            {
                checked = drive.atStartup
            }

        case VaultCommands.ChangePassword:
            name     = texts.ui_ChangePassword
            icon     = .Edit
            hidden   = not locked
            disabled = not ready

        case VaultCommands.ChangeKeyFiles:
            name     = texts.ui_ChangeKeyFiles
            icon     = .File
            hidden   = not locked
            disabled = not ready

        case VaultCommands.Resize:
            name     = texts.ui_Resize
            icon     = .FitWidth
            hidden   = not locked
            disabled = not ready

        case VaultCommands.CreateHidden:
            name     = texts.ui_CreateHidden
            icon     = .Plus
            hidden   = not locked
            disabled = not ready

        case VaultCommands.Forget:
            name     = texts.ui_Forget
            icon     = .WndClose
            hidden   = not locked
            disabled = not ready

        case VaultCommands.Stop:
            name     = .operation.kind == .Resize ? texts.ui_StopResizing : texts.ui_StopCreating
            icon     = .Stop
            hidden   = not stopping
            disabled = .operation.progress.isCanceled()

        case VaultCommands.PrivacyMode:
            evt.argumentType = #typeof(VaultSwitchOptions)
            name    = texts.ui_PrivacyMode
            icon    = .Lock
            toggle  = true
            checked = .privacyMode

        case VaultCommands.UnmountOnLock:
            evt.argumentType = #typeof(VaultSwitchOptions)
            name    = texts.ui_UnmountOnLock
            icon    = .Lock
            toggle  = true
            checked = .autoUnmount.onSessionLock

        case VaultCommands.UnmountOnSuspend:
            evt.argumentType = #typeof(VaultSwitchOptions)
            name    = texts.ui_UnmountOnSuspend
            icon    = .Pause
            toggle  = true
            checked = .autoUnmount.onSuspend

        case VaultCommands.UnmountOnIdle:
            evt.argumentType = #typeof(VaultSwitchOptions)
            name    = texts.ui_UnmountOnIdle
            icon    = .HourGlass
            toggle  = true
            checked = .autoUnmount.onIdle

        case VaultCommands.IdleTimeout:
            evt.argumentHelp = texts.args_IdleTimeout
            evt.argumentType = #typeof(VaultIdleOptions)
            name             = texts.ui_IdleTimeout
            icon             = .HourGlass
            disabled         = not .autoUnmount.onIdle

        default:
            for id, index in VaultCommands.IdleTimeouts where evt.id == id
            {
                name     = Format.toString(texts.ui_Minutes, IdleChoices[index])
                icon     = .HourGlass
                disabled = not .autoUnmount.onIdle
                toggle   = true
                checked  = .optionsPage.timeoutIndex == index
                evt.updatedFields.add(.RenderingHint)
                evt.renderingHint = .ExclusiveGroup
                break
            }

            if name.isEmpty()
            {
                return false
            }
        }

        evt.name = name
        evt.updatedFields.add(.Name)
        evt.icon = .theme().icon(icon, .themeMetrics().menuPopup_IconSize)
        evt.updatedFields.add(.Icon)

        if hidden
        {
            evt.hidden = true
            evt.updatedFields.add(.Hidden)
        }

        if disabled
        {
            evt.disabled = true
            evt.updatedFields.add(.Disabled)
        }

        if toggle
        {
            evt.checked = checked
            evt.updatedFields.add(.Checked)
        }

        evt.accepted = true
        return true
    }

    private mtd describeIdleTimeouts(results: *Lens.Results)
    {
        if results.prefix == .None and results.query.isEmpty()
        {
            return
        }

        let texts = appStrings()
        var section: maybe *Lens.Section
        for minutes in IdleChoices
        {
            let title = Format.toString(texts.ui_Minutes, minutes)
            var hit   = Lens.match(results.folded, title)
            if not hit.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(texts.ui_IdleTimeout)
            }

            with let row = section.addEntry(title, #move hit)
            {
                .id        = VaultCommands.IdleTimeout
                .target    = me
                .glyph     = me.theme().icon(.HourGlass, me.themeMetrics().menuPopup_IconSize)
                .disabled  = not me.autoUnmount.onIdle
                .checked   = me.autoUnmount.idleMinutes == minutes
                .checkable = true
                .arguments.add(Format.toString("minutes: %", minutes))
            }
        }
    }

    private mtd setIdleTimeout(minutes: u32)
    {
        if not .autoUnmount.onIdle
        {
            return
        }

        for choice, index in IdleChoices where choice == minutes
        {
            .optionsPage.setTimeout(cast(u32, index))
            .readAutoUnmountControls()
            return
        }
    }

    private mtd setPrivacyOption(id: WndId, arguments: [..] const string = [])
    {
        var options: VaultSwitchOptions
        let parsed = catch Commands.parse(ref options, arguments) { return; }
        switch id
        {
        case VaultCommands.PrivacyMode:
            .privacyModeControl.setChecked(parsed.isSet(ref options.enabled) ? options.enabled : not .privacyMode)
            .readPrivacyControl()

        default:
            switch id
            {
            case VaultCommands.UnmountOnLock:    .unmountOnLock.setChecked(parsed.isSet(ref options.enabled) ? options.enabled : not .autoUnmount.onSessionLock)
            case VaultCommands.UnmountOnSuspend: .unmountOnSuspend.setChecked(parsed.isSet(ref options.enabled) ? options.enabled : not .autoUnmount.onSuspend)
            case VaultCommands.UnmountOnIdle:    .unmountOnIdle.setChecked(parsed.isSet(ref options.enabled) ? options.enabled : not .autoUnmount.onIdle)
            }

            .readAutoUnmountControls()
        }
    }

    mtd runNamedCommand(id: WndId, arguments: [..] const string)->bool
    {
        if id == VaultCommands.AddKeyFile or id == VaultCommands.RemoveKeyFile
        {
            if let field = .activeKeyFiles()
            {
                return field.runKeyFileCommand(id, arguments)
            }

            return true
        }

        if not arguments.count
        {
            return .runCommand(id)
        }

        switch id
        {
        case VaultCommands.PrivacyMode, VaultCommands.UnmountOnLock,
             VaultCommands.UnmountOnSuspend, VaultCommands.UnmountOnIdle:
            .setPrivacyOption(id, arguments)
            return true

        case VaultCommands.IdleTimeout:
            var options: VaultIdleOptions
            discard catch Commands.parse(ref options, arguments) { return true; }
            .setIdleTimeout(options.minutes)
            return true

        case VaultCommands.OpenFile, VaultCommands.SelectVault,
             VaultCommands.OpenDrive, VaultCommands.Unmount, VaultCommands.ForceUnmount:
            if arguments.count == 1 and not Commands.isNamed(#typeof(VaultPathOptions), arguments[0])
            {
                return .runCommand(id, arguments[0])
            }

            var options: VaultPathOptions
            discard catch Commands.parse(ref options, arguments) { return true; }
            if not options.path.isEmpty()
            {
                return .runCommand(id, options.path)
            }

            return true

        default:
            return false
        }
    }

    // Runs one command of the window, and reports whether it was one.
    mtd runCommand(id: WndId, argument: string = "")->bool
    {
        switch id
        {
        case VaultCommands.ShowWindow:
            .resident.showWindow()

        case VaultCommands.UnmountAll:
            .resident.unmountAll(quit: false)

        case VaultCommands.Quit:
            .resident.unmountAll(quit: true)

        case VaultCommands.ForceUnmount:
            .forceUnmountVault(argument.count ? String.from(argument) : .chosenPath)

        case VaultCommands.Resident:
            .resident.setEnabled(not .resident.settings.enabled)

        case VaultCommands.SessionStartup:
            .resident.setSessionStartup(not .resident.settings.startWithSession)

        case VaultCommands.Lens:
            .lens.open()

        case VaultCommands.NewVault:
            .showPage(.Create)

        case VaultCommands.OpenFile:
            if .canOpenVaultFile() and not .resident.batch
            {
                if argument.count
                {
                    .queueAutomaticMount(argument)
                }
                else
                {
                    .openVaultFile()
                }
            }

        case VaultCommands.SelectVault:
            if .canOpenVaultFile() and not .resident.batch and .findVault(argument)
            {
                .chooseVault(argument)
            }

        case VaultCommands.Vaults:
            .goBack()

        case VaultCommands.Options:
            .showPage(.Options)

        case VaultCommands.InstallWinFsp:
            .startDriverInstall()

        case VaultCommands.Mount:
            .mountContainer()

        case VaultCommands.Unmount:
            .unmountVault(argument.count ? argument : .chosenPath.toString())

        case VaultCommands.OpenDrive:
            .openDrive(argument.count ? argument : .chosenPath.toString())

        case VaultCommands.CreateContainer:
            if .page == .Create
            {
                .submitCreate()
            }

        case VaultCommands.ChooseLocation:
            if .page == .Create
            {
                .chooseContainer(.createPath, true)
            }

        case VaultCommands.CreateKeyFiles:
            if .page == .Create
            {
                .chooseCreateKeyFiles()
            }

        case VaultCommands.UnlockKeyFiles:
            if .page == .List and .chosenLockedPath().count
            {
                .chooseUnlockKeyFiles()
            }

        case VaultCommands.EditMenu:
            if .page == .List and .chosenLockedPath().count and .list.card.header.modify
            {
                .showVaultEditMenu(.list.card.header.modify)
            }

        case VaultCommands.Shortcuts:
            .lens.showKeyboardShortcuts()

        case VaultCommands.ReadOnly:
            .toggleReadOnly()

        case VaultCommands.ProtectHidden:
            .toggleProtectHidden()

        case VaultCommands.AtStartup:
            .toggleStartup(String.from(.chosenPath))

        case VaultCommands.ChangePassword:
            .changeVaultPassword()

        case VaultCommands.ChangeKeyFiles:
            .changeVaultKeyFiles()

        case VaultCommands.Resize:
            .resizeVault()

        case VaultCommands.CreateHidden:
            .createHiddenContainer()

        case VaultCommands.Forget:
            .forgetVault(String.from(.chosenPath))

        case VaultCommands.Stop:
            .stopLongOperation()

        case VaultCommands.PrivacyMode, VaultCommands.UnmountOnLock,
             VaultCommands.UnmountOnSuspend, VaultCommands.UnmountOnIdle:
            .setPrivacyOption(id)

        case VaultCommands.IdleTimeout:
            if .autoUnmount.onIdle
            {
                .optionsPage.chooseTimeout()
            }

        default:
            for timeout, index in VaultCommands.IdleTimeouts where id == timeout
            {
                .setIdleTimeout(IdleChoices[index])
                return true
            }

            return false
        }

        return true
    }

    // Folds the unfolded vault, or leads back to the list from another page. A running creation
    // keeps its page: the way off it is to stop it.
    mtd goBack()
    {
        switch .page
        {
        case .List:     .foldVault()
        case .Progress: break
        default:        .showPage(.List)
        }
    }

    // Puts the container at `path` on the list and unfolds it, ready for its access.
    mtd openVault(path: string)
        where ends .vaults
    {
        .addVault(path)
        .chooseVault(path)
    }

    // Lets the reader pick a container to mount or unlock.
    mtd openVaultFile()
    {
        if not .canOpenVaultFile()
        {
            return
        }

        // Privacy controls persistence, not the convenience of returning to the last folder
        // during this run. Serialization remains the only path from this state to disk.
        with var options: FileDlgOptions
        {
            .state = ref me.fileDlgState
            .mode  = .SelectFile
            .title = appStrings().dlg_TitleOpen
            .confirmButtonText = appStrings().dlg_BtnOpen
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: Gui.strings().browser_Documents})
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            .queueAutomaticMount(dialog.selectedPath())
        }
    }

    // Opens the drive of the mounted vault at `path` in the file explorer.
    mtd openDrive(path: string)
    {
        let drive = .mountedDrives.find(path)
        if not drive
        {
            return
        }

        // A letter names a drive, not its root folder: the shell opens the folder it is given.
        var target = String.from(drive.mountLabel)
        if Utf8.endsWith(target.toSlice(), ":")
        {
            target += "\\"
        }

        Env.openFile(target)
    }

    // Turns read-only mounting of the unfolded vault on or off, as its check box does.
    mtd toggleReadOnly()
    {
        if .chosenLockedPath().count == 0
        {
            return
        }

        .readOnly.toggle()
    }

    // Asks the next mount of the unfolded vault to protect its hidden volume, or not.
    //
    // A drive opened for reading alone writes nothing over a hidden volume, so it needs no
    // protection and the choice waits until read only is off.
    mtd toggleProtectHidden()
    {
        if .chosenLockedPath().count == 0 or .readOnly.isChecked()
        {
            return
        }

        .protectHiddenOnMount = not .protectHiddenOnMount
        .refreshVaults()
    }

    // Takes the vault at `path` off the list, and out of the vaults mounted at startup with it.
    mtd forgetVault(path: string)
    {
        if .operation.kind != .None or .isMounted(path)
        {
            return
        }

        let known = .startupIndex(path)
        if known != Swag.U64.Max
        {
            .startupVaults.removeAtOrdered(known)
        }

        for ref one, index in .vaults where one.path == path
        {
            .vaults.removeAtOrdered(index)
            break
        }

        if .chosenPath == path
        {
            .forgetAccess()
            .chosenPath.clear()
        }

        .refreshVaults()
        catch g_App.saveState()
    }

    // Lets the reader state the key files of an access in a box of their own, starting from
    // `paths`, and writes the choice back there. Returns whether the box was confirmed.
    mtd chooseKeyFiles(paths: *Array!{String}, canGenerate: bool)->bool
        where ends any Surface
        where ends paths
    {
        with var options: FormDlgOptions
        {
            .title = appStrings().dlg_TitleAccessKeyFiles
            .confirmButtonText = appStrings().dlg_BtnApply
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let field  = buildKeyFileChangeForm(dialog, paths.toSlice(), canGenerate)
        if dialog.doModal() != Dialog.BtnOk
        {
            return false
        }

        field.copyPaths(paths)
        return true
    }

    // Opens the key-file list on the unfolded vault's mount card.
    mtd chooseUnlockKeyFiles()
        where ends any VaultList
    {
        .list.card.toggleKeyFiles()
    }

    // States the key files the new vault will need besides its password.
    mtd chooseCreateKeyFiles()
    {
        if .chooseKeyFiles(ref .createKeyFiles, canGenerate: true)
        {
            .createPage.setKeyFileCount(.createKeyFiles.count)
        }
    }
}
