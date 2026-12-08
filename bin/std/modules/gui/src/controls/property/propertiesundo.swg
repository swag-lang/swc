#global #[Swag.Proven(.BoundCheck)]
#global public

using Core, Pixel

// Undo/redo for the property grid, built on the generic gui UndoManager (undomgr.swg).
//
// Every field edit funnels through Properties.commitItemChange. There, the new value is diffed
// against a per-row snapshot (PropertiesItem.undoValue) captured at build; when it differs a
// PropUndoCommand holding the old and new value (across all edited instances) is pushed. undo
// and redo restore the recorded value with the same content-aware copy the "reset to default"
// feature uses (String by content, everything else by raw bytes), then re-run the grid's
// refresh/notify tail so editors, validation, revert markers and IPropertyNotify all update.
//
// Only rows the grid can byte-copy safely are recorded (POD values and dynamic String, i.e.
// the same set as canHaveDefault). Structural array edits (add/remove/move) are not covered.

// A captured copy of one field's value across every edited instance.
//
// Strings are copied by content, since they own a heap buffer; every other supported type is
// copied as raw bytes. The per-instance addresses are captured too, so a value can be restored without the row
// it was recorded against: undo commands stay valid across a grid rebuild (clear +
// addStruct), as long as the edited instances themselves are still alive.
internal struct PropFieldValue
{
    public
    {
        valid:    bool                  // Whether a value was captured.
        isString: bool                  // Whether the value is a String copied by content.
        n:        u64                   // Number of captured instances.
        sz:       u64                   // Per-instance byte size, for raw bytes only.
        addrs:    Array!{maybe *u8}     // Field address in each captured instance.
        bytes:    Array!{u8}            // `n * sz` contiguous raw bytes, for raw bytes only.
        strings:  Array!{String}        // `n` strings, for a String only.
    }
}

internal impl PropFieldValue
{
    // True for the types the grid can snapshot/restore safely: dynamic String (by content) or
    // any POD value (native/enum/bool/color/vector/POD struct/static array of POD).
    func canSnapshot(type: maybe typeinfo)->bool
    {
        if not type
        {
            return false
        }

        if type == Core.String
        {
            return true
        }

        return Reflection.isPod(type)
    }

    // Snapshot the current value of 'item' across all its edited instances. Leaves the value
    // invalid for rows that cannot be snapshotted.
    mtd capture(prop: *Properties, item: *PropertiesItem)
    {
        .valid    = false
        .isString = false
        .n        = 0
        .sz       = 0
        .addrs.clear()
        .bytes.clear()
        .strings.clear()

        if not item.data or not item.type
        {
            return
        }

        if not canSnapshot(item.type)
        {
            return
        }

        // Rows inside a dynamic array live in a heap buffer that array add/remove/resize can
        // move or free (taking the row with it). Recording their raw address would dangle, so —
        // like the reset-to-default feature — they are left out of the undo history.
        if prop.isUnderDynamicArray(item)
        {
            return
        }

        .n = prop.instanceCount(item)
        .addrs.reserve(.n)
        for k in .n
        {
            .addrs.add(prop.instanceAddr(item, k))
        }

        if item.type == Core.String
        {
            .isString = true
            .strings.reserve(.n)
            for k in .n
            {
                .strings.add(deref cast(*const String, unwrap .addrs[k]))
            }
        }
        else
        {
            .sz = item.type.sizeof
            if .sz == 0
            {
                return
            }

            .bytes.resize(.n * .sz)
            for k in .n
            {
                Memory.copy(.bytes.storage() + k * .sz, unwrap .addrs[k], .sz)
            }
        }

        .valid = true
    }

    // Write the captured value back into every captured instance address. Self-contained on
    // purpose: the row the value was recorded against may be gone (grid rebuilt), only the
    // edited instances need to be alive.
    mtd restore()
    {
        if not .valid
        {
            return
        }

        if .isString
        {
            for k in .n
            {
                deref cast(*String, unwrap .addrs[k]) = .strings[k]
            }
        }
        else
        {
            for k in .n
            {
                Memory.copy(unwrap .addrs[k], .bytes.storage() + k * .sz, .sz)
            }
        }
    }

    // Value equality (used to skip recording a no-op change).
    mtd isEqual(o: *PropFieldValue)->bool
    {
        if .isString != o.isString
        {
            return false
        }

        if .n != o.n
        {
            return false
        }

        if .isString
        {
            for k in .n
            {
                if .strings[k] != o.strings[k]
                {
                    return false
                }
            }

            return true
        }

        if .sz != o.sz
        {
            return false
        }

        if .bytes.count != o.bytes.count
        {
            return false
        }

        for i in .bytes.count
        {
            if .bytes[i] != o.bytes[i]
            {
                return false
            }
        }

        return true
    }
}

// One undoable property edit, restoring the old or the new value at the instance addresses it was captured on.
//
// The command does not reference the row it came from: `generation` records the grid content it was built against, so a command replayed after a rebuild silently
// skips the row refresh (the values still land at the right addresses).
internal struct PropUndoCommand
{
    public
    {
        late prop:  *Properties        // Grid the edit was made in.
        generation: u64                // Grid content the command was recorded against.
        oldVal:     PropFieldValue     // Value before the edit.
        newVal:     PropFieldValue     // Value after the edit.
    }
}

internal impl IUndoCommand for PropUndoCommand
{
    // Restores the edited value and refreshes its property grid.
    mtd impl redo()
    {
        .newVal.restore()
        .prop.postUndoRefresh(.generation)
    }

    // Restores the previous value and refreshes its property grid.
    mtd impl undo()
    {
        .oldVal.restore()
        .prop.postUndoRefresh(.generation)
    }
}

internal impl Properties
{
    // Capture the undo snapshot of every row created since 'fromIdx' (called at build time,
    // after the instance addresses are assigned).
    mtd assignUndoSnapshots(fromIdx: u64)
    {
        for i in fromIdx until .items.count
        {
            let it = unwrap .items[i]
            it.undoValue.capture(me, it)
        }
    }

    // Diff the row's current value against its snapshot; on a real change, push one undo
    // command holding the before/after value, then resync the snapshot. Called from hasChanged.
    // While a slider drag is active on the row (beginItemDrag), every move after the first is
    // folded into the command recorded at the first move, so the whole drag is one undo step.
    mtd recordUndo(item: *PropertiesItem)
    {
        if not .undoEnabled
        {
            return
        }

        var cur: PropFieldValue
        cur.capture(me, item)
        if not cur.valid
        {
            return
        }

        if item.undoValue.valid and not item.undoValue.isEqual(ref cur)
        {
            if .dragItem == item and .dragCmd
            {
                .dragCmd.newVal = cur
            }
            else
            {
                let cmd = Memory.new!{PropUndoCommand}()
                cmd.prop       = me
                cmd.generation = .generation
                cmd.oldVal     = item.undoValue
                cmd.newVal     = cur
                .activeUndoMgr().pushCmd(cmd, 0, false)
                if .dragItem == item
                {
                    .dragCmd = cmd
                }
            }
        }

        item.undoValue = cur
    }

    // Refresh/notify tail of an undo/redo restore. When the command predates the current grid
    // content (generation mismatch), the rows it knew are gone: the values are already restored
    // at their addresses, there is nothing to refresh here.
    mtd postUndoRefresh(generation: u64)
    {
        if generation != .generation
        {
            // The old rows are gone, but their document still changed. Let the host
            // invalidate retained content and update its dirty state without a row.
            .sigValueChanged.call(me, null)
            .hostNtfy?.itemHasChanged(me, null)
            return
        }

        .applyingUndo = true
        .refresh()

        // Resync every row snapshot with the restored values, so the next edit diffs against
        // the timeline position we just moved to.
        for it in .items
        {
            let itn = unwrap it
            itn.undoValue.capture(me, itn)
        }

        var relayout = .updateValidation()
        if .updateDefaults()
        {
            relayout = true
        }

        if relayout
        {
            .applyLayout()
            .scrollWnd.view.sendResizeEvent()
        }

        // Item-agnostic notification: the restored command may span rows that no longer exist,
        // so the signal and the host notify are called without a row.
        .sigValueChanged.call(me, null)
        .hostNtfy?.itemHasChanged(me, null)

        .applyingUndo = false
        .invalidate()
    }

    // A slider drag started on 'item': coalesce the undo commands of the drag into one.
    mtd beginItemDrag(item: *PropertiesItem)
    {
        .dragItem = item
        .dragCmd  = null
    }

    mtd endItemDrag()
    {
        .dragItem = null
        .dragCmd  = null
    }
}

// Public undo/redo entry points for hosts (menus, toolbars, shortcuts).
impl Properties
{
    // Records the grid's undo commands into `mgr` instead of the grid's own manager, or into its own again when `mgr` is null.
    //
    // Property edits and the host's other commands then share a single undo timeline. The grid
    // must stay alive as long as the external manager holds commands recorded by it.
    mtd setExternalUndoMgr(mgr: maybe *UndoManager)
    {
        .externUndoMgr = mgr
    }

    // Returns whether an edit can be undone on the active undo timeline.
    mtd canUndo()->bool => .activeUndoMgr().canUndo()

    // Returns whether an undone edit can be redone on the active undo timeline.
    mtd canRedo()->bool => .activeUndoMgr().canRedo()

    // Reverts the latest recorded property edit when possible.
    mtd undo()
    {
        .activeUndoMgr().undo()
    }

    // Reapplies the latest reverted property edit when possible.
    mtd redo()
    {
        .activeUndoMgr().redo()
    }

    // Drops the whole undo history, for example after loading a fresh object into the grid.
    //
    // Every row captures its current value again, so the next edit is diffed against it.
    mtd clearUndo()
    {
        .activeUndoMgr().clear()
        for it in .items
        {
            let itn = unwrap it
            itn.undoValue.capture(me, itn)
        }
    }

    // Turns undo recording on or off, for example to batch programmatic changes without polluting the history.
    mtd setUndoEnabled(on: bool)
    {
        .undoEnabled = on
    }
}

internal impl Properties
{
    mtd activeUndoMgr()->*UndoManager => .externUndoMgr orelse ref .undoMgr
}
