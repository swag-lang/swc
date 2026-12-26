#global public

using Core

// Identifies an editor action that can be bound to a keyboard shortcut.
enum RichEditCommand
{
    None                   // Runs no command.
    CursorLeft             // Moves the caret one rune left.
    CursorRight            // Moves the caret one rune right.
    CursorUp               // Moves the caret one display line up.
    CursorDown             // Moves the caret one display line down.
    CursorStartLine        // Moves the caret to the start of its logical line.
    CursorEndLine          // Moves the caret to the end of its logical line.
    CursorStartFile        // Moves the caret to the start of the document.
    CursorEndFile          // Moves the caret to the end of the document.
    CursorWordLeft         // Moves the caret to the previous word boundary.
    CursorWordRight        // Moves the caret to the next word boundary.
    CursorPageUp           // Moves the caret one viewport page up.
    CursorPageDown         // Moves the caret one viewport page down.
    ScrollLineUp           // Scrolls the viewport one display line up.
    ScrollLineDown         // Scrolls the viewport one display line down.
    DeleteLeft             // Deletes the selection or the rune before the caret.
    DeleteRight            // Deletes the selection or the rune after the caret.
    DeleteLine             // Deletes the logical line containing the caret.
    EditTabulation         // Indents the selection or inserts a tabulation.
    EditBackTabulation     // Removes one indentation level from selected lines.
    DeleteWordLeft         // Deletes through the previous word boundary.
    DeleteWordRight        // Deletes through the next word boundary.
    ToggleOverwrite        // Toggles insert and overwrite modes.
    ClipboardCopy          // Copies the selection to the clipboard.
    ClipboardPaste         // Inserts compatible clipboard text.
    ClipboardCut           // Copies then deletes the selection.
    Undo                   // Reverts the most recent undo group.
    Redo                   // Reapplies the next reverted undo group.
    SelectRuneLeft         // Extends the linear selection one rune left.
    SelectRuneRight        // Extends the linear selection one rune right.
    SelectRuneUp           // Extends the linear selection one display line up.
    SelectRuneDown         // Extends the linear selection one display line down.
    SelectRectLeft         // Extends the rectangular selection one rune left.
    SelectRectRight        // Extends the rectangular selection one rune right.
    SelectRectUp           // Extends the rectangular selection one display line up.
    SelectRectDown         // Extends the rectangular selection one display line down.
    SelectStartLine        // Extends the selection to the start of the logical line.
    SelectEndLine          // Extends the selection to the end of the logical line.
    SelectStartFile        // Extends the selection to the start of the document.
    SelectEndFile          // Extends the selection to the end of the document.
    SelectAllFile          // Selects the complete document.
    SelectWordLeft         // Extends the selection to the previous word boundary.
    SelectWordRight        // Extends the selection to the next word boundary.
    SelectPageUp           // Extends the selection one viewport page up.
    SelectPageDown         // Extends the selection one viewport page down.
}

impl RichEditCtrl
{
    // Removes every keyboard shortcut mapping.
    mtd clearMapping()
    {
        .mapping.clear()
    }

    // Binds `key` and `modifiers` to `cmd`; existing entries are retained.
    mtd addMapping(key: Input.Key, modifiers: Input.KeyModifiers, cmd: RichEditCommand)
        where ends .mapping
    {
        var m: RichEditMapping
        m.key       = key
        m.modifiers = modifiers
        m.command   = cmd
        .mapping.add(m)
    }

    // Returns the command bound to a shortcut, or [[Gui.RichEditCommand.None]] when unbound.
    mtd commandForShortcut(key: Input.Key, modifiers: Input.KeyModifiers)->RichEditCommand
    {
        for ref p in .mapping
        {
            if p.key == key and p.modifiers == modifiers
            {
                return p.command
            }
        }

        return RichEditCommand.None
    }

    // Replaces all mappings with the editor's conventional shortcut table.
    mtd setDefaultMapping()
        where ends .mapping
    {
        .clearMapping()
        .addMapping(.Left, .None, .CursorLeft)
        .addMapping(.Left, .Shift, .SelectRuneLeft)
        .addMapping(.Left, .Control, .CursorWordLeft)
        .addMapping(.Left, .CtrlShift, .SelectWordLeft)
        .addMapping(.Left, .Alt, .SelectRectLeft)
        .addMapping(.Right, .None, .CursorRight)
        .addMapping(.Right, .Shift, .SelectRuneRight)
        .addMapping(.Right, .Control, .CursorWordRight)
        .addMapping(.Right, .CtrlShift, .SelectWordRight)
        .addMapping(.Right, .Alt, .SelectRectRight)
        .addMapping(.Up, .None, .CursorUp)
        .addMapping(.Up, .Shift, .SelectRuneUp)
        .addMapping(.Up, .Control, .ScrollLineUp)
        .addMapping(.Up, .Alt, .SelectRectUp)
        .addMapping(.Down, .None, .CursorDown)
        .addMapping(.Down, .Shift, .SelectRuneDown)
        .addMapping(.Down, .Control, .ScrollLineDown)
        .addMapping(.Down, .Alt, .SelectRectDown)
        .addMapping(.PageUp, .None, .CursorPageUp)
        .addMapping(.PageUp, .Shift, .SelectPageUp)
        .addMapping(.PageDown, .None, .CursorPageDown)
        .addMapping(.PageDown, .Shift, .SelectPageDown)
        .addMapping(.Home, .None, .CursorStartLine)
        .addMapping(.Home, .Control, .CursorStartFile)
        .addMapping(.Home, .Shift, .SelectStartLine)
        .addMapping(.Home, .CtrlShift, .SelectStartFile)
        .addMapping(.End, .None, .CursorEndLine)
        .addMapping(.End, .Control, .CursorEndFile)
        .addMapping(.End, .Shift, .SelectEndLine)
        .addMapping(.End, .CtrlShift, .SelectEndFile)
        .addMapping(.Back, .None, .DeleteLeft)
        .addMapping(.Back, .Control, .DeleteWordLeft)
        .addMapping(.Delete, .None, .DeleteRight)
        .addMapping(.Delete, .Control, .DeleteWordRight)
        .addMapping(.Tab, .None, .EditTabulation)
        .addMapping(.Tab, .Shift, .EditBackTabulation)
        .addMapping(.Insert, .None, .ToggleOverwrite)
        .addMapping(.Insert, .Control, .ClipboardCopy)
        .addMapping(.Insert, .Shift, .ClipboardPaste)
        .addMapping(.A, .Control, .SelectAllFile)
        .addMapping(.C, .Control, .ClipboardCopy)
        .addMapping(.L, .Control, .DeleteLine)
        .addMapping(.V, .Control, .ClipboardPaste)
        .addMapping(.X, .Control, .ClipboardCut)
        .addMapping(.Y, .Control, .Redo)
        .addMapping(.Z, .Control, .Undo)
    }

    // Runs `cmd` on the editor.
    mtd executeCommand(cmd: RichEditCommand)
    {
        let selectionScope = .selectionScopeFor(cmd)
        .executeCommand(cmd, ref selectionScope)
    }

    internal mtd executeCommand(cmd: RichEditCommand, selectionScope: *const RichEditSelectionScope)
    {
        defer .reportCaretMove()
        switch cmd
        {
        case .CursorLeft:
            if .isSelectionEmpty()
            {
                .moveCursorLeft(ref .cursorPos)
            }
            else
            {
                .cursorPos = .selectionStart()
            }

            .clearSelection()

        case .CursorRight:
            if .isSelectionEmpty()
            {
                .moveCursorRight(ref .cursorPos)
            }
            else
            {
                .cursorPos = .selectionEnd()
            }

            .clearSelection()

        case .CursorUp:
            if not .isSelectionEmpty()
            {
                let pt = .cursorDisplayPosition(.cursorPos)
                .cursorPos = .selectionStart()
                .moveCursorUp(ref .cursorPos, pt)
            }
            else
            {
                .moveCursorUp(ref .cursorPos)
            }

            .clearSelection()

        case .CursorDown:
            if not .isSelectionEmpty()
            {
                let pt = .cursorDisplayPosition(.cursorPos)
                .cursorPos = .selectionEnd()
                .moveCursorDown(ref .cursorPos, pt)
            }
            else
            {
                .moveCursorDown(ref .cursorPos)
            }

            .clearSelection()

        case .CursorStartLine:
            .moveCursorStartLine(ref .cursorPos)
            .clearSelection()

        case .CursorEndLine:
            .moveCursorEndLine(ref .cursorPos)
            .clearSelection()

        case .CursorStartFile:
            .moveCursorStartFile(ref .cursorPos)
            .clearSelection()

        case .CursorEndFile:
            .moveCursorEndFile(ref .cursorPos)
            .clearSelection()

        case .CursorWordLeft:
            .moveCursorWordLeft(ref .cursorPos)
            .clearSelection()

        case .CursorWordRight:
            .moveCursorWordRight(ref .cursorPos, true)
            .clearSelection()

        case .CursorPageUp:
            .moveCursorPageUp(ref .cursorPos)
            .clearSelection()

        case .CursorPageDown:
            .moveCursorPageDown(ref .cursorPos)
            .clearSelection()

        case .ScrollLineUp:
            .scrollLineUp()

        case .ScrollLineDown:
            .scrollLineDown()

        case .SelectRuneLeft:
            .moveCursorLeft(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectRuneRight:
            .moveCursorRight(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectRuneUp:
            .moveCursorUp(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectRuneDown:
            .moveCursorDown(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectStartLine:
            .moveCursorStartLine(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectEndLine:
            .moveCursorEndLine(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectStartFile:
            .moveCursorStartFile(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectEndFile:
            .moveCursorEndFile(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectAllFile:
            .moveCursorStartFile(ref .selBeg)
            .moveCursorEndFile(ref .cursorPos)
            .setRectangularSelection(false)
            .showSelectionScope(strings().edit_SelectedLoadedText, selectionScope)

        case .SelectWordLeft:
            .moveCursorWordLeft(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectWordRight:
            .moveCursorWordRight(ref .cursorPos, false)
            .setRectangularSelection(false)

        case .SelectPageUp:
            .moveCursorPageUp(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectPageDown:
            .moveCursorPageDown(ref .cursorPos)
            .setRectangularSelection(false)

        case .SelectRectLeft:
            var cp = .cursorPos
            .moveCursorLeft(ref cp)
            if cp.lineIndex == .cursorPos.lineIndex
            {
                .cursorPos = cp
                .setRectangularSelection(true)
            }

        case .SelectRectRight:
            var cp = .cursorPos
            .moveCursorRight(ref cp)
            if cp.lineIndex == .cursorPos.lineIndex
            {
                .cursorPos = cp
                .setRectangularSelection(true)
            }

        case .SelectRectUp:
            var cp = .cursorPos
            .moveCursorUp(ref cp)
            if cp.charPosInLine == .cursorPos.charPosInLine
            {
                .cursorPos = cp
                .setRectangularSelection(true)
            }

        case .SelectRectDown:
            var cp = .cursorPos
            .moveCursorDown(ref cp)
            if cp.charPosInLine == .cursorPos.charPosInLine
            {
                .cursorPos = cp
                .setRectangularSelection(true)
            }

        case .DeleteLeft:
            if .isReadOnly()
            {
                return
            }

            .deleteLeft()

        case .DeleteRight:
            if .isReadOnly()
            {
                return
            }

            .deleteRight()

        case .DeleteWordLeft:
            if .isReadOnly()
            {
                return
            }

            .deleteWordLeft()

        case .DeleteWordRight:
            if .isReadOnly()
            {
                return
            }

            .deleteWordRight()

        case .DeleteLine:
            if .isReadOnly()
            {
                return
            }

            .deleteLine()

        case .EditTabulation:
            if .isReadOnly()
            {
                return
            }

            if .selectionStart().lineIndex == .selectionEnd().lineIndex
            {
                .pushUndo()
                .deleteSelection()
                .insertText("\t")
                .popUndo()
            }
            else
            {
                .insertBegLine("\t")
            }

        case .EditBackTabulation:
            if .isReadOnly()
            {
                return
            }

            .deleteBegLine("\t", false)

        case .Undo:
            if .isReadOnly()
            {
                return
            }

            .undo()

        case .Redo:
            if .isReadOnly()
            {
                return
            }

            .redo()

        case .ToggleOverwrite:
            .overwriteMode = not .overwriteMode
            .invalidate()

        case .ClipboardCopy:
            .showSelectionScope(strings().edit_CopyingLoadedText, selectionScope)
            .copyToClipboard()

        case .ClipboardPaste:
            if .isReadOnly()
            {
                return
            }

            .pasteFromClipboard()

        case .ClipboardCut:
            if .isReadOnly()
            {
                return
            }

            .copyToClipboard()
            .deleteSelection()

        case .None:
            break
        }
    }

    internal mtd selectionScopeFor(cmd: RichEditCommand)->RichEditSelectionScope
    {
        if .querySelectionScope and (cmd == .SelectAllFile or (cmd == .ClipboardCopy and .isWholeSelection()))
        {
            return .querySelectionScope()
        }

        return {}
    }

    private mtd showSelectionScope(message: string, selectionScope: *const RichEditSelectionScope)
    {
        if not selectionScope.limited or .isSelectionEmpty()
        {
            if let toast = .selectionToast where toast.isLocallyVisible()
            {
                toast.dismiss()
            }

            return
        }

        if not .selectionToast
        {
            .selectionToast = Toast.create(me, "RichEdit.SelectionScopeNotice")
        }

        .selectionToast.showWrapped(message, selectionScope.detail)
    }

    // Returns the current menu label for Select All or Copy, and an empty string for other commands.
    mtd selectionCommandLabel(cmd: RichEditCommand)->string
    {
        let selectionScope = .selectionScopeFor(cmd)
        switch cmd
        {
        case .SelectAllFile: return selectionScope.limited ? strings().edit_SelectLoadedText : strings().edit_SelectAll
        case .ClipboardCopy: return selectionScope.limited ? strings().edit_CopyLoadedText : strings().edit_Copy
        default: return ""
        }
    }

    internal const CtxCut       = "RichEdit.CtxCut"
    internal const CtxCopy      = "RichEdit.CtxCopy"
    internal const CtxPaste     = "RichEdit.CtxPaste"
    internal const CtxSelectAll = "RichEdit.CtxSelectAll"

    // Shows the clipboard context menu at `surfacePos`; a read-only editor offers copy and select all only.
    //
    // The labels come from the module's string table, so the menu follows a language switch,
    // and every entry routes through [[Gui.RichEditCtrl.executeCommand]], which keeps the menu and the shortcut
    // table two spellings of the same operations.
    mtd showContextMenu(surfacePos: Math.Point)
        where ends any SurfaceWnd.children
        where ends any Wnd.children
    {
        let readOnly = .isReadOnly()
        let hasSel   = not .isSelectionEmpty()

        let menu = MenuCtrl.createPopup(me, owner: me)
        if not readOnly
        {
            menu.addItem(strings().edit_Cut, CtxCut, shortcut: "Ctrl X", disabled: not hasSel)
        }

        menu.addItem(.selectionCommandLabel(.ClipboardCopy), CtxCopy, shortcut: "Ctrl C", disabled: not hasSel)
        if not readOnly
        {
            menu.addItem(strings().edit_Paste, CtxPaste, shortcut: "Ctrl V", disabled: not Clipboard.hasString())
        }

        menu.addSeparator()
        menu.addItem(.selectionCommandLabel(.SelectAllFile), CtxSelectAll, shortcut: "Ctrl A")

        let picked = menu.doModal(surfacePos, .TopLeft, autoDestroy: true) orelse ""
        switch picked
        {
        case CtxCut:       .executeCommand(.ClipboardCut)
        case CtxCopy:      .executeCommand(.ClipboardCopy)
        case CtxPaste:     .executeCommand(.ClipboardPaste)
        case CtxSelectAll: .executeCommand(.SelectAllFile)
        }
    }
}
