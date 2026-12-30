#global public

using Core

// Selects what a [[Gui.RichEditUndo]] record reverts.
enum RichEditUndoType
{
    Delete     // Text was deleted; undoing inserts it back.
    Insert     // Text was inserted; undoing deletes it.
}

// Stores one reversible rich-edit text operation.
//
// It covers one run of text. An edit of several lines at once, such as one of a rectangular
// selection, is a group of these records with the same `serial`.
struct RichEditUndo
{
    public
    {
        type:        RichEditUndoType     // What the record reverts.
        concatChars: bool                 // Whether typed runes may still be appended to this record.
        start:       RichEditCursor       // Where the inserted or deleted text begins.
        end:         RichEditCursor       // Where it ends, in the document that holds it.
        runes:       Array!{rune}         // Runes inserted or deleted.
        styles:      Array!{u8}           // Style index of each rune in `runes`.
        serial:      u64                  // Group number; records sharing it undo and redo together.

        begSelectionBefore: RichEditCursor     // Selection anchor before the edit.
        endSelectionBefore: RichEditCursor     // Caret before the edit.
        begSelectionAfter:  RichEditCursor     // Selection anchor after the edit.
        endSelectionAfter:  RichEditCursor     // Caret after the edit.
        columnsBefore:      bool               // Whether the selection before the edit was rectangular.
        columnsAfter:       bool               // Whether the selection after the edit was rectangular.
    }
}

private impl RichEditCtrl
{
    mtd resetUndo()
    {
        // Its impossible to restore an unmodified state in that case
        if .modifiedUndoMarker > .currentUndo
        {
            .modifiedUndoMarker = Swag.U64.Max
        }

        while .undoMgr.count > .currentUndo
        {
            let back = .undoMgr.popBack()
            Memory.delete(back)
        }
    }
}

impl RichEditCtrl
{
    // Clears both undo and redo history.
    mtd clearUndo()
        where drops RichEditUndo
    {
        .undoMgr.clear()
        .toUndo.clear()
        .currentUndo        = 0
        .serialUndo         = 0
        .modifiedUndoMarker = Swag.U64.Max
    }

    // Opens an undo group: the edits made until the matching [[Gui.RichEditCtrl.popUndo]] undo and redo as one step.
    //
    // Groups nest; only the outermost one starts a new step and captures the selection.
    mtd pushUndo()
    {
        // A nested group joins the step its outermost group started.
        if .undoCounter == 0
        {
            .serialUndo    += 1
            .selBegUndo    = .selBeg
            .cursorPosUndo = .cursorPos
            .columnsUndo   = .hasSelRect
        }

        .undoCounter += 1
    }

    // Closes the undo group [[Gui.RichEditCtrl.pushUndo]] opened and commits the edits recorded in it.
    mtd popUndo()
        where ends .undoMgr
    {
        Swag.assert(.undoCounter != 0)
        .undoCounter -= 1

        for i in .toUndo.count
        {
            let undo = unwrap .toUndo[i]
            undo.serial             = .serialUndo
            undo.begSelectionBefore = .selBegUndo
            undo.endSelectionBefore = .cursorPosUndo
            undo.begSelectionAfter  = .selBeg
            undo.endSelectionAfter  = .cursorPos
            undo.columnsBefore      = .columnsUndo
            undo.columnsAfter       = .hasSelRect
            .undoMgr.add(undo)
            .currentUndo += 1
        }

        .toUndo.detachAll()
    }

    // Opens a record of the current group for the text that starts at `start`, and drops what could be redone.
    private mtd recordEdit(type: RichEditUndoType, start: RichEditCursor)->*RichEditUndo
    {
        let undo = Memory.new!{RichEditUndo}()
        undo.type  = type
        undo.start = start
        .resetUndo()
        .toUndo.add(undo)
        return undo
    }

    // Inserts styled runes at `cp`, moves it after them, and records the insertion in the current group.
    private mtd recordInsertion(cp: *RichEditCursor, runes: Array!{rune}, runeStyles: Array!{u8})
    {
        let undo = .recordEdit(.Insert, deref cp)
        undo.runes  = runes
        undo.styles = runeStyles
        .insertTextPrivate(cp, undo.runes, undo.styles)
        undo.end = deref cp
    }

    // Deletes the text between two positions and records the deletion in the current group.
    private mtd recordDeletion(start, end: RichEditCursor)
    {
        if start.lineIndex == end.lineIndex and start.charPosInLine == end.charPosInLine
        {
            return
        }

        let undo  = .recordEdit(.Delete, start)
        var range = .textRangeData(start, end)
        undo.runes  = #move range.text
        undo.styles = #move range.styles
        undo.end    = end
        .deleteTextPrivate(start, end)
    }

    // Returns whether an edit can be undone.
    mtd canUndo()->bool => not .undoMgr.isEmpty() and .currentUndo != 0

    // Reverts the newest recorded edit.
    mtd undo()
    {
        if not .canUndo()
        {
            return
        }

        .currentUndo -= 1
        var undo   = unwrap .undoMgr[.currentUndo]
        let serial = undo.serial

        for
        {
            switch undo.type
            {
            case .Delete:
                var cp = undo.start
                .insertTextPrivate(ref cp, undo.runes, undo.styles)

            case .Insert:
                .deleteTextPrivate(undo.start, undo.end)
            }

            .selBeg    = undo.begSelectionBefore
            .cursorPos = undo.endSelectionBefore
            .setRectangularSelection(undo.columnsBefore)
            if not .currentUndo
            {
                break
            }

            undo = unwrap .undoMgr[.currentUndo - 1]
            if undo.serial != serial
            {
                break
            }

            .currentUndo -= 1
        }

        .setModified(.currentUndo != .modifiedUndoMarker)
        .computeScrollY()
        .reportCaretMove()
    }

    // Returns whether an undone edit can be redone.
    mtd canRedo()->bool => not .undoMgr.isEmpty() and .currentUndo != .undoMgr.count

    // Reapplies the newest reverted edit.
    mtd redo()
    {
        if not .canRedo()
        {
            return
        }

        var undo   = unwrap .undoMgr[.currentUndo]
        let serial = undo.serial
        .currentUndo += 1

        for
        {
            switch undo.type
            {
            case .Delete:
                .deleteTextPrivate(undo.start, undo.end)

            case .Insert:
                var cp = undo.start
                .insertTextPrivate(ref cp, undo.runes, undo.styles)
            }

            .selBeg    = undo.begSelectionAfter
            .cursorPos = undo.endSelectionAfter
            .setRectangularSelection(undo.columnsAfter)

            if .currentUndo == .undoMgr.count
            {
                break
            }

            undo = unwrap .undoMgr[.currentUndo]
            if undo.serial != serial
            {
                break
            }

            .currentUndo += 1
        }

        .setModified(.currentUndo != .modifiedUndoMarker)
        .computeScrollY()
        .reportCaretMove()
    }
}
