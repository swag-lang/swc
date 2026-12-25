impl MainWindow
{
    // Starts `kind` on the worker and polls it until `finishOperation` takes the result.
    //
    // A creation and a resize write every byte of the container, so they get the page that follows
    // them; the other operations wait on the driver or on a key derivation, and the notice line
    // under the list's title says what they are doing.
    mtd beginOperation(kind: OperationKind)
    {
        Swag.assert(.operation.kind == .None)
        .operation.kind = kind
        .operation.error.reset()
        .operation.timer = .addTimer(50_ms)
        if kind == .CheckEmptyAccess
        {
            .operation.task.submit(func|window = me|() { window.runOperation() })
            return
        }

        .statusHeadline = {}
        .statusDetail   = {}
        let hasKeyFiles = .operation.access.keyFiles.count != 0 or
                          (.operation.createHidden and .operation.hiddenAccess.keyFiles.count != 0)
        let phase = hasKeyFiles ? VolumeProgressPhase.KeyFile : VolumeProgressPhase.Volume
        .operation.progress.begin(0, phase)

        if kind == .Create or kind == .Resize
        {
            let stage = .progressStage(phase)
            .setStatus(stage)
            .progressPage.begin(.operation.path, stage)
            .progressClock.restart()
            .showOperation()
            .showPage(.Progress)
        }
        else
        {
            .showOperation()
            .showBusy(true)
        }

        .operation.task.submit(func|window = me|() { window.runOperation() })
    }

    // Checks the create page, then creates the container in the background.
    mtd createContainer()
    {
        let path = .createPath.text()
        if path.count == 0
        {
            .showError(ref appStrings().msg_ChooseCreateFile)
            return
        }

        if File.exists(path)
        {
            .showError(ref appStrings().msg_FileExists)
            return
        }

        if not Core.Crypto.constantTimeEqual(.createPassword.bytes(), .confirmPassword.bytes())
        {
            .showError(ref appStrings().msg_PasswordMismatch)
            return
        }

        let size = parseCapacity(.createSize.text(), .createUnit.selectedIndex)
        if let error = size.error
        {
            .showError(error)
            return
        }

        if size.bytes < MinimumSize
        {
            .showError(ref appStrings().msg_SizeMinimum, number: MinimumSizeMiB)
            return
        }

        .operation.createHidden  = false
        .operation.protectHidden = false
        .operation.hiddenAccess.clear()
        .operation.path = path
        .operation.size = size.bytes
        .operation.access.setInputs(.createPassword.bytes(), .createKeyFiles.toSlice())
        .createPassword.clear()
        .confirmPassword.clear()
        .statusProgress = 0
        .beginOperation(.Create)
    }

    // Creates the container when the create page holds everything it needs.
    //
    // A form that cannot answer stays silent instead of opening a box: the button is already down
    // for the same reason, so Enter says exactly what the button says.
    mtd submitCreate()
    {
        if .operation.kind != .None or not .canCreate()
        {
            return
        }

        .createContainer()
    }

    // Mounts the drive when the unfolded vault holds everything it needs.
    mtd submitMount()
    {
        if not .canOpenVaultFile() or not .canMount()
        {
            return
        }

        .mountContainer()
    }

    // The unfolded vault identifies the outer container; this form owns only the new hidden access.
    mtd createHiddenContainer()
    {
        if not .canChangeVault()
        {
            return
        }

        with var options: FormDlgOptions
        {
            .title = appStrings().dlg_TitleCreateHidden
            .confirmButtonText = appStrings().dlg_BtnCreate
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let fields = buildHiddenCreateForm(dialog)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if not Core.Crypto.constantTimeEqual(fields.password.bytes(), fields.confirm.bytes())
        {
            .showError(ref appStrings().msg_PasswordMismatch)
            return
        }

        let size = parseCapacity(fields.capacity.text(), fields.unit.selectedIndex)
        if let error = size.error
        {
            .showError(error)
            return
        }

        let reserve = parseCapacity(fields.reserve.text(), fields.reserveUnit.selectedIndex)
        if let error = reserve.error
        {
            .showError(error)
            return
        }

        .operation.outerReserve = reserve.bytes
        .operation.hiddenAccess.setInputs(fields.password.bytes(), fields.keyFiles.paths.toSlice())
        if not .operation.hiddenAccess.isProtected()
        {
            .showError(ref appStrings().msg_PasswordRequired)
            return
        }

        .operation.path          = .chosenPath
        .operation.size          = size.bytes
        .operation.createHidden  = true
        .operation.protectHidden = false
        .operation.access.setInputs(.mountPassword.bytes(), .unlockKeyFiles.toSlice())
        .operation.resultKeyFiles = fields.keyFiles.paths
        .mountPassword.clear()
        .statusProgress = 0
        .beginOperation(.Create)
    }

    // Asks for the access of the hidden volume the outer drive must not write over.
    mtd askHiddenProtection()->bool
    {
        with var options: FormDlgOptions
        {
            .title = appStrings().ui_ProtectHidden
            .confirmButtonText = appStrings().ui_Mount
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let fields = buildHiddenProtectionForm(dialog)
        if dialog.doModal() != Dialog.BtnOk
        {
            return false
        }

        .operation.hiddenAccess.setInputs(fields.password.bytes(), fields.keyFiles.paths.toSlice())
        if not .operation.hiddenAccess.isProtected()
        {
            .showError(ref appStrings().msg_PasswordRequired)
            return false
        }

        return true
    }

    // Asks the running creation or growth to stop.
    //
    // The worker gives up at its next chunk boundary and unwinds like any other failure, which
    // is what deletes the partial container or puts a grown one back to its previous size. The
    // button goes down immediately so a second press cannot start anything while that happens.
    mtd stopLongOperation()
    {
        if .operation.kind != .Create and .operation.kind != .Resize
        {
            return
        }

        .operation.progress.cancel()
        .progressPage.stop.enable(false)
        .setStatus(.StopRequested)
        .reportProgress()
    }

    // Checks the unfolded vault, then mounts its container in the background.
    mtd mountContainer()
    {
        if .operation.kind == .CheckEmptyAccess
        {
            if not .resident.batch and .canMount()
            {
                .manualMountPath = .chosenLockedPath()
            }

            return
        }

        if .operation.kind != .None or .resident.batch
        {
            return
        }

        let path = String.from(.chosenLockedPath())
        if path.isEmpty()
        {
            .showError(ref appStrings().msg_ChooseExisting)
            return
        }

        if .isMounted(path)
        {
            .showError(ref appStrings().msg_AlreadyMounted)
            return
        }

        let mountPoint = .selectedMountPoint()
        if mountPoint.isEmpty()
        {
            .showError(ref appStrings().msg_NoDriveLetter)
            return
        }

        if .needsDriverChoice() and not .chooseDriverForMount(path)
        {
            return
        }

        .operation.createHidden = false
        .operation.hiddenAccess.clear()
        .operation.protectHidden = .protectHiddenOnMount and not .readOnly.isChecked()
        .protectHiddenOnMount    = false
        if .operation.protectHidden and not .askHiddenProtection()
        {
            return
        }

        .operation.access.setInputs(.mountPassword.bytes(), .unlockKeyFiles.toSlice())
        .mountPassword.clear()
        .startMount(path, mountPoint, false, .readOnly.isChecked())
    }

    // Starts the mount the password already staged in the operation opens.
    mtd startMount(path, mountPoint: String, fromStartup: bool, readOnly: bool)
    {
        .operation.path           = path
        .operation.mount          = mountPoint
        .operation.mountLabel     = .mountPointLabel(.operation.mount)
        .operation.fromStartup    = fromStartup
        .operation.readOnly       = readOnly
        .operation.usedProtection = .operation.access.isProtected() or .operation.protectHidden
        .operation.securityEpoch  = .securityEpoch
        .setStatus(.StartingDriver)
        .beginOperation(.Mount)
    }

    // The worker borrows the row's mount. A refusal keeps that row and its ownership intact.
    mtd unmountVault(path: string, force = false)
    {
        if .operation.kind != .None
        {
            return
        }

        let index = .mountedDrives.indexOf(path)
        if index == Swag.U64.Max
        {
            return
        }

        .operation.path         = .mountedDrives.drives[index].path
        .operation.mount        = .mountedDrives.drives[index].drive
        .operation.mountLabel   = .mountedDrives.drives[index].mountLabel
        .operation.closing      = .mountedDrives.drives[index].volume.isEmpty() ? null : .mountedDrives.drives[index].volume.getMutable()
        .operation.forceUnmount = force

        // The row goes back to rest rather than unfolding: unmounting is not asking to open it again.
        if .chosenPath == path
        {
            .chosenPath.clear()
        }

        .pruneVaults()
        .refreshVaults()
        .setStatus(.Unmounting)
        .beginOperation(.Unmount)
    }

    mtd forceUnmountVault(path: string)
        where ends any Timer
        where ends any Application.timersToDelete
    {
        if .operation.kind != .None or not .isMounted(path)
        {
            return
        }

        .resident.showWindow()
        let texts  = appStrings()
        let dialog = MessageDlg.create(unwrap .surface, texts.msg_ForceUnmountText, {title: texts.msg_ForceUnmountTitle, mark: .Warning})
        dialog.addButton(Gui.strings().dlg_Cancel, Dialog.BtnCancel, true)
        dialog.addButton(texts.dlg_BtnForceUnmount, Dialog.BtnOk).setForm(.Destructive)
        if dialog.doModal() == Dialog.BtnOk
        {
            .unmountVault(path, force: true)
        }
    }

    // Whether the unfolded vault names a container that can be changed now, saying why when it cannot.
    //
    // A mounted container is in use by Windows: changing its geometry or its key slots under the
    // driver would corrupt what the drive is reading.
    mtd canChangeVault()->bool
        where ends any Timer
        where ends any Application.timersToDelete
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends any Theme.res.icons.lists
    {
        if .operation.kind != .None or not .canModifyVault()
        {
            return false
        }

        if .isMounted(.chosenPath)
        {
            .showError(ref appStrings().msg_UnmountFirst)
            return false
        }

        return true
    }

    // Changes only the password. Current access and the retained key-file set come from the
    // unfolded vault, so the box contains the new password and its confirmation alone.
    mtd changeVaultPassword()
    {
        if not .canChangeVault()
        {
            return
        }

        with var options: FormDlgOptions
        {
            .title = appStrings().dlg_TitlePassword
            .confirmButtonText = appStrings().dlg_BtnApply
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let fields = buildPasswordChangeForm(dialog)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        if not Core.Crypto.constantTimeEqual(fields.replacement.bytes(), fields.confirm.bytes())
        {
            .showError(ref appStrings().msg_PasswordMismatch)
            return
        }

        .operation.path = .chosenPath
        .operation.access.setInputs(.mountPassword.bytes(), .unlockKeyFiles.toSlice())
        .operation.replacement.setInputs(fields.replacement.bytes(), .unlockKeyFiles.toSlice())
        .mountPassword.clear()
        .operation.accessChange      = .Password
        .operation.leavesUnprotected = not .operation.replacement.isProtected()
        .operation.removesPassword   = fields.replacement.isEmpty()
        .setStatus(.ChangingPassword)
        .beginOperation(.ChangeAccess)
    }

    // Changes only the ordered key-file set. The box starts from the files already stated on the
    // unfolded vault, and current access is verified before the replacement slot is published.
    mtd changeVaultKeyFiles()
    {
        if not .canChangeVault()
        {
            return
        }

        with var options: FormDlgOptions
        {
            .title = appStrings().dlg_TitleChangeKeyFiles
            .confirmButtonText = appStrings().dlg_BtnApply
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let files  = buildKeyFileChangeForm(dialog, .unlockKeyFiles.toSlice())
        if dialog.doModal() != Dialog.BtnOk or files.samePaths(.unlockKeyFiles.toSlice())
        {
            return
        }

        .operation.path = .chosenPath
        .operation.access.setInputs(.mountPassword.bytes(), .unlockKeyFiles.toSlice())
        .operation.replacement.setInputs(.mountPassword.bytes(), files.paths.toSlice())
        files.copyPaths(ref .operation.resultKeyFiles)
        .mountPassword.clear()
        .operation.accessChange      = .KeyFiles
        .operation.leavesUnprotected = not .operation.replacement.isProtected()
        .setStatus(.ChangingKeyFiles)
        .beginOperation(.ChangeAccess)
    }

    // Asks only for another capacity, then resizes with the access stated on the unfolded vault.
    mtd resizeVault()
    {
        if not .canChangeVault()
        {
            return
        }

        let path = String.from(.chosenPath)
        if not File.exists(path)
        {
            .showError(ref appStrings().msg_ChooseExisting)
            return
        }

        with var options: FormDlgOptions
        {
            .title = appStrings().dlg_TitleResize
            .confirmButtonText = appStrings().dlg_BtnApply
        }

        let dialog = FormDlg.create(unwrap .surface, options)
        let fields = buildVaultResizeForm(dialog)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        var requestedSize  = 0_u64
        let camouflageOnly = fields.keepCapacity.isChecked()
        if not camouflageOnly
        {
            let size = parseCapacity(fields.capacity.text(), fields.unit.selectedIndex)
            if let error = size.error
            {
                .showError(error)
                return
            }

            requestedSize = size.bytes
        }

        .operation.path = path
        .operation.size = requestedSize
        .operation.camouflageOnly = camouflageOnly
        .operation.access.setInputs(.mountPassword.bytes(), .unlockKeyFiles.toSlice())
        .mountPassword.clear()
        .statusProgress = 0
        .beginOperation(.Resize)
    }

    // The worker side of an operation: derives the credentials it needs, then creates, mounts,
    // unmounts, resizes, or changes access, and leaves any failure in `operation.error`.
    mtd runOperation()
    {
        if .operation.kind == .InstallDriver
        {
            catch installWinFspNative() into .operation.error
            return
        }

        if .operation.kind == .CheckEmptyAccess
        {
            var volume = catch Volume.open(.operation.path, "", readOnly: true) into .operation.error
            {
                return
            }

            volume.close()
            return
        }

        defer
        {
            .operation.access.clear()
            .operation.replacement.clear()
            .operation.hiddenAccess.clear()
        }

        let progress = ref .operation.progress
        var hiddenCredential: VaultCredential
        if .operation.createHidden or .operation.protectHidden
        {
            hiddenCredential = catch .operation.hiddenAccess.derive(progress) into .operation.error
            {
                return
            }
        }

        var current: VaultCredential
        if .operation.kind != .None and .operation.kind != .Unmount
        {
            current = catch .operation.access.derive(progress) into .operation.error
            {
                return
            }
        }

        progress.setTotal(0)
        switch #complete .operation.kind
        {
        case .None, .CheckEmptyAccess, .InstallDriver:
            return

        case .Create:
            if .operation.createHidden
            {
                var volume = catch Volume.createHidden(.operation.path,
                                                       current.toSlice(),
                                                       hiddenCredential.toSlice(),
                                                       .operation.size,
                                                       progress,
                                                       .operation.outerReserve) into .operation.error
                {
                    break
                }

                volume.close()
            }
            else
            {
                var volume = catch Volume.create(.operation.path,
                                                 current.toSlice(),
                                                 .operation.size,
                                                 progress) into .operation.error
                {
                    break
                }

                volume.close()
            }

        case .Mount:
            var mounted = Own!{MountedVault}.create(MountedVault{})
            discard catch mounted.getMutable().open(.operation.path,
                                                    current.toSlice(),
                                                    .operation.mount,
                                                    .operation.readOnly,
                                                    hiddenCredential.toSlice()) into .operation.error
            {
                break
            }

            .operation.mounted = #move mounted

        case .Unmount:
            let mounted = .operation.closing
            if mounted
            {
                discard catch mounted.close(.operation.forceUnmount) into .operation.error
            }

        case .Resize:
            var volume = catch Volume.open(.operation.path, current.toSlice()) into .operation.error { break }
            if .operation.camouflageOnly
            {
                discard catch volume.reapplyCamouflage(progress) into .operation.error
            }
            else
            {
                discard catch volume.resize(.operation.size, progress) into .operation.error
            }

            volume.close()

        case .ChangeAccess:
            var replacement = catch .operation.replacement.derive(progress) into .operation.error { break }
            var volume      = catch Volume.open(.operation.path, current.toSlice()) into .operation.error { break }
            discard catch volume.changePassword(current.toSlice(), replacement.toSlice()) into .operation.error
            volume.close()
        }
    }

    // Describes the work that is currently producing the byte count.
    mtd progressStage(phase: VolumeProgressPhase)->StatusMessage
    {
        if phase == .KeyFile
        {
            return .ReadingKeyFile
        }

        if .operation.kind == .Create
        {
            return .Randomizing
        }

        return .operation.camouflageOnly ? .Camouflaging : .Resizing
    }

    // Says how far the running creation or resize is, on its page and in the status it keeps.
    mtd reportProgress()
    {
        if .operation.kind != .Create and .operation.kind != .Resize
        {
            return
        }

        if .operation.progress.isCanceled()
        {
            .progressPage.setStage(.StopRequested)
            return
        }

        let bytes = .operation.progress.counts()
        let stage = .progressStage(bytes.phase)
        if stage != .statusMessage
        {
            .progressClock.restart()
        }

        .progressPage.setStage(stage)

        let ratio   = bytes.ratio()
        let seconds = bytes.phase == .Volume ? .secondsLeft(ratio) : 0
        .statusProgress = cast(s32, ratio * 100)
        .progressPage.setProgress(ratio, bytes.done, bytes.total, seconds)
        .setStatus(stage)
    }

    // Estimates the seconds left from the time spent on the completed share, or zero while unknown.
    mtd secondsLeft(ratio: f32)->u64
    {
        const MinimumRatio = 0.02_f32
        if ratio < MinimumRatio or ratio >= 1
        {
            return 0
        }

        let elapsed = cast(f64, .progressClock.elapsedMilliseconds()) / 1000
        return Math.max(1, cast(u64, Math.ceil(elapsed * (1 - ratio) / ratio)))
    }

    // Waits for the worker, then hands the outcome to the finish step of the operation kind.
    mtd finishOperation()
    {
        .operation.task.wait()
        var operationErrorOutcome: Swag.Error
        catch .operation.error.raise() into operationErrorOutcome
        let operationError = operationErrorOutcome.value()
        .stopTimer(ref .operation.timer)
        if .operation.kind == .CheckEmptyAccess
        {
            .reportMcpAccessCheck(operationError)
            .finishEmptyAccessCheck(operationError)
            return
        }

        .showBusy(false)
        let resumeMount = .operation.kind == .InstallDriver and
                          operationError == null and
                          not .operation.path.isEmpty() and
                          .operation.path == .chosenPath and
                          .page == .List

        if operationError != null
        {
            .reportMcpOutcome(operationError)
        }

        switch #complete .operation.kind
        {
        case .None, .CheckEmptyAccess: return
        case .Create:        .finishCreate(operationError)
        case .Mount:         .finishMount(operationError)
        case .InstallDriver: .finishDriverInstall(operationError)
        case .Unmount:       .finishUnmount(operationError)
        case .Resize:        .finishResize(operationError)
        case .ChangeAccess:  .finishAccessChange(operationError)
        }

        if operationError == null
        {
            .reportMcpOutcome(null)
        }

        .operation.forgetRequest()
        .showOperation()
        .refreshActions()
        .resident.refreshTray()
        if resumeMount
        {
            .mountContainer()
            return
        }

        if operationError == null and .resident.isHidden() and not .resident.batch
        {
            .resident.notify(.statusText())
        }

        if .resident.batch
        {
            .resident.continueUnmount()
            return
        }

        // A protected startup vault still unfolded for its access holds the queue: a mount of it
        // that failed leaves it there for another try.
        if .startupQueue.count and (.startupWaiting.isEmpty() or .isMounted(.startupWaiting))
        {
            .pumpStartupQueue()
        }
    }

    // Reports how a creation ended. A new vault joins the list, unfolded and ready to mount; a
    // creation that stopped leads back to where it was asked for.
    mtd finishCreate(operationError: maybe any)
    {
        let hidden = .operation.createHidden
        if isCanceledError(operationError)
        {
            // A creation the user stopped is an outcome, not a failure, so it reports on
            // the notice line and never opens a dialog.
            .setStatus(hidden ? .HiddenCreateCanceled : .CreateCanceled)
            .showPage(hidden ? .List : .Create)
        }
        else if operationError != null
        {
            .showError(ref appStrings().msg_CreateFailed, operationError)
            .setStatus(.CreateStopped)
            .showPage(hidden ? .List : .Create)
        }
        else
        {
            .setStatus(.Created)
            let path = String.from(.operation.path)
            .openVault(path)
            if hidden
            {
                .unlockKeyFiles = .operation.resultKeyFiles
            }
            else
            {
                .unlockKeyFiles = .createKeyFiles
            }

            .list.card.setKeyFiles(.unlockKeyFiles.toSlice())
            .showPage(.List)
        }
    }

    // Reports how a mount ended. A mount that finished after a security event is closed at once.
    mtd finishMount(operationError: maybe any)
    {
        if operationError != null
        {
            // A startup mount reports on the notice line alone: a box per vault would meet
            // the reader with a stack of them before the window is even readable.
            if not .operation.fromStartup and not .operation.securityStopped
            {
                .showError(ref appStrings().msg_MountFailed, operationError, shortTitle: true)
            }

            .setStatus(.operation.securityStopped ? .AutoUnmounted : .MountStopped)
        }
        else if .operation.usedProtection and .operation.securityEpoch != .securityEpoch
        {
            if not .operation.mounted.isEmpty()
            {
                let mounted = .operation.mounted.getMutable()
                discard catch mounted.close() { .setStatus(.AutoUnmountStopped) }
                if mounted.handle
                {
                    // A drive opened by the OS between mount publication and the security
                    // event remains visible when ordinary unmount refuses it.
                    .rememberMountedDrive()
                    .statusDrive = "1"
                    .setStatus(.AutoUnmountBusy)
                }
                else
                {
                    .operation.mounted = {}
                }
            }

            if .statusMessage != .AutoUnmountStopped and .statusMessage != .AutoUnmountBusy
            {
                .setStatus(.AutoUnmounted)
            }
        }
        else
        {
            .rememberMountedDrive()
            .statusDrive = .operation.mountLabel
            if .operation.readOnly
            {
                .setStatus(.MountedReadOnly)
            }
            else if .operation.protectHidden
            {
                .setStatus(.MountedProtected)
            }
            else
            {
                .setStatus(.Mounted)
            }
        }

        .fillDriveChoice()
        .refreshVaults()
    }

    // A rejected ordinary unmount retains the row; a detached drive can still report a commit failure.
    mtd finishUnmount(operationError: maybe any)
    {
        let mounted  = .operation.closing
        let retained = mounted and mounted.handle != null
        if retained
        {
            mounted!.setPrivateMode(.privacyMode)
        }

        .operation.closing = null
        if not retained
        {
            let index = .mountedDrives.indexOf(.operation.path)
            if index != Swag.U64.Max
            {
                .mountedDrives.drives.removeAtOrdered(index)
            }
        }

        .pruneVaults()
        if operationError != null
        {
            if .resident.batch
            {
                .resident.recordUnmountFailure(operationError, retained)
            }
            else
            {
                .statusDrive = Format.toString("%", .mountedDrives.drives.count)
                .setStatus(retained ? .UnmountStopped : .UnmountSyncStopped)
                .showError(retained ? ref appStrings().msg_UnmountFailed : ref appStrings().msg_UnmountSyncStopped, operationError)
            }
        }
        else
        {
            .setStatus(.Unmounted)
        }

        .fillDriveChoice()
        .refreshVaults()
    }

    // Reports how a resize or a camouflage refresh ended, back on the list.
    mtd finishResize(operationError: maybe any)
        where ends any Timer
        where ends any Application.timersToDelete
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends any Theme.res.icons.lists
    {
        if isCanceledError(operationError)
        {
            .setStatus(.ResizeCanceled)
        }
        else if operationError != null
        {
            .showError(ref appStrings().msg_ResizeFailed, operationError)
            .setStatus(.ResizeStopped)
        }
        else if .operation.camouflageOnly
        {
            .setStatus(.Camouflaged)
        }
        else
        {
            .statusCapacity = .operation.size
            .setStatus(.Resized)
        }

        .showPage(.List)
    }

    // Reports how a password or key-file change ended.
    mtd finishAccessChange(operationError: maybe any)
    {
        if operationError != null
        {
            let keyFiles = .operation.accessChange == .KeyFiles
            .showError(keyFiles ? ref appStrings().msg_KeyFilesFailed : ref appStrings().msg_PasswordFailed, operationError)
            .setStatus(keyFiles ? .KeyFilesStopped : .PasswordStopped)
        }
        else
        {
            .rememberAccessChange()
            if .operation.accessChange == .KeyFiles
            {
                .unlockKeyFiles = .operation.resultKeyFiles
                .list.card.setKeyFiles(.unlockKeyFiles.toSlice())
                .setStatus(.KeyFilesChanged)
            }
            else
            {
                .setStatus(.operation.removesPassword ? .PasswordRemoved : .PasswordChanged)
            }
        }
    }

    // Adds the drive the mount operation produced to the list, on the row of its vault.
    mtd rememberMountedDrive()
    {
        let known = .startupIndex(.operation.path)

        // The vault keeps the choices of its last mount, so the next one starts from them.
        .addVault(.operation.path)
        if let vault = .findVault(.operation.path)
        {
            vault.drive    = .operation.mount
            vault.readOnly = .operation.readOnly
        }

        with var entry: MountedDrive
        {
            .volume        = #move me.operation.mounted
            .path          = me.operation.path
            .drive         = me.operation.mount
            .mountLabel    = me.operation.mountLabel
            .needsPassword = me.operation.usedProtection
            .readOnly      = me.operation.readOnly
            .protectHidden = me.operation.protectHidden
            .atStartup     = not me.privacyMode and known != Swag.U64.Max
        }

        if not entry.volume.isEmpty()
        {
            // A mount stays private during unlock. Use the current mode, including switches
            // made while the worker was still opening the container.
            let mounted = entry.volume.getMutable()
            mounted.setPrivateMode(.privacyMode)
            let space = mounted.space()
            entry.totalBytes     = space.total
            entry.availableBytes = space.available
        }

        // The letter is remembered as the one actually used, so a startup vault comes back on
        // the drive it was last seen on rather than on the one it was first marked with.
        if not .privacyMode and known != Swag.U64.Max
        {
            .startupVaults[known].drive         = .operation.mount
            .startupVaults[known].protectHidden = .operation.protectHidden
            .startupVaults[known].readOnly      = .operation.readOnly
        }

        .mountedDrives.drives.add(#move entry)
        .refreshVaults()
        catch g_App.saveState()
    }

    // Keeps the startup list truthful after any change to what opens the vault.
    mtd rememberAccessChange()
    {
        if .privacyMode
        {
            return
        }

        let index = .startupIndex(.operation.path)
        if index != Swag.U64.Max
        {
            .startupVaults[index].needsPassword = not .operation.leavesUnprotected
            catch g_App.saveState()
        }
    }

    // Fills the drive picker with the destinations the active filesystem backend still has free.
    //
    // Mounting takes one and unmounting gives it back, so the list is said again after both:
    // a letter that is no longer free must not stay on offer.
    mtd fillDriveChoice()
        where ends any ComboBox.items
        where ends any Application.toolTip
    {
        let previous = .selectedMountPoint()
        .drive.clear()

        .mountDestinations = availableMountDestinations()
        for ref destination in .mountDestinations
        {
            .drive.addItem(destination.label)
        }

        if .drive.items.count and not .selectMountPoint(previous)
        {
            .drive.setSelectedIndex(0, notify: false)
        }
    }

    // Selects `mountPoint` when that backend destination is still available.
    mtd selectMountPoint(mountPoint: string)->bool
    {
        for ref destination, index in .mountDestinations where destination.id == mountPoint
        {
            .drive.setSelectedIndex(cast(u32, index), notify: false)
            return true
        }

        return false
    }

    // Lets the reader pick the container file `target` names, for creating it.
    mtd chooseContainer(target: *EditBox, create: bool)
    {
        // Privacy controls persistence, not the convenience of returning to the last folder
        // during this run. Serialization below remains the only path from this state to disk.
        with var options: FileDlgOptions
        {
            .state             = ref me.fileDlgState
            .mode              = create ? .CreateFile : .SelectFile
            .title             = create ? appStrings().dlg_TitleCreate : appStrings().dlg_TitleOpen
            .confirmButtonText = create ? appStrings().dlg_BtnCreate : appStrings().dlg_BtnOpen
            .initialName       = create ? "volume" : ""
            .shortcuts.add({type: Env.SpecialDirectory.Desktop, name: appStrings().ui_Desktop})
            .shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: Gui.strings().browser_Documents})
        }

        let dialog = FileDlg.create(unwrap .surface, options)
        if dialog.doModal() == Dialog.BtnOk
        {
            target.setText(dialog.selectedPath())
        }
    }

    // Returns the backend identifier of the destination the picker selects, or an empty string.
    mtd selectedMountPoint()->String
    {
        let index = .drive.selectedIndex
        return index < .mountDestinations.count ? .mountDestinations[index].id : ""
    }

    // Returns the host-facing name for a backend destination identifier.
    mtd mountPointLabel(mountPoint: string)->String
    {
        for ref destination in .mountDestinations where destination.id == mountPoint
        {
            return destination.label
        }

        return mountPoint
    }
}
