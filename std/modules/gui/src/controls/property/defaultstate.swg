using Core, Pixel

// "Reset to default" feature of the property grid, modeled on the inspectors of Unity/Godot/
// Unreal: a field that no longer holds the value declared in its struct is flagged as "modified"
// and shows a revert button that restores it (also available as a "Reset to default" context menu
// action).
//
// The default value a field is compared against is a real, default-constructed instance of the
// edited struct (one per addStruct, owned by the grid, see Properties.defaultRoots). Every row's
// `defaultData` points into it at the field's fixed offset, exactly like `dataInstances` points
// into the edited instances — so the comparison naturally covers scalars, enums, nested structs,
// static arrays, colors and vectors. Rows with no comparable default (under a dynamic array, or a
// non-POD aggregate) keep `defaultData == null` and never show the marker.
//
// The test is customizable: IPropertyNotify.isItemAtDefault can force the answer when a plain
// value comparison is not what the user wants, and IPropertyNotify.resetItemToDefault can take
// over the reset itself.

// Answers [[Gui.IPropertyNotify.isItemAtDefault]].
public enum PropDefaultState
{
    Auto          // Lets the grid compare the value with the declared default.
    AtDefault     // The field holds its default value.
    Modified      // The field differs from its default value.
}

// One default-constructed instance backing a struct added to the grid (owned; freed on destroy).
struct PropDefaultRoot
{
    public
    {
        base: maybe *u8          // Address of the default-constructed instance.
        type: maybe typeinfo     // Type of the instance.
    }
}

// Size of the revert arrow icon inside its (square, editBox-height) button, and the gap kept on
// each side of the button so it reads as an airy action, not packed against the editor.
const PropRevertIconSize = 18_f32
const PropRevertGap      = 4_f32

internal impl Properties
{
    mtd revertButtonSize()->f32 => .kind == .Condensed ? PropCondensedControlHeight : .themeMetrics().editBox_Height

    mtd revertIconSize(buttonSize: f32)->f32 => Math.clamp(PropRevertIconSize, 8.0, buttonSize - 4)

    // Build the default-constructed instance for the struct whose rows start at 'fromIdx', and
    // point every such row's defaultData into it. Called right after assignInstances, so it uses
    // the same fixed-offset trick: a field at offset O from the struct base sits at defBase + O.
    mtd assignDefaults(fromIdx: u64, rootType: typeinfo, base0: [*] u8)
        where .defaultRoots keeps rootType
        where ends .defaultRoots
    {
        if rootType.kind != Swag.TypeInfoKind.Struct
        {
            return
        }

        // A pristine instance with every field at its declared default value.
        let def = Memory.new(rootType)
        .defaultRoots.add(PropDefaultRoot{def, rootType})

        let defBase  = cast([*] u8, def)
        let rootSize = cast(u64, rootType.sizeof)

        for i in fromIdx until .items.count
        {
            let it = unwrap .items[i]
            it.defaultData = null

            if not it.data
            {
                continue
            }

            // Items under a dynamic array live in a heap buffer, not at a fixed offset from the
            // struct base — no meaningful declared default to compare against.
            if .isUnderDynamicArray(it)
            {
                continue
            }

            if not canHaveDefault(it.type)
            {
                continue
            }

            let off = cast(maybe [*] u8, it.data) - base0
            if off < 0 or cast(u64, off) >= rootSize
            {
                continue
            }

            it.defaultData = cast(*u8, (defBase + off))
        }
    }

    // Drop + free the owned default instances (from onDestroyEvent).
    mtd freeDefaultRoots()
    {
        for r in .defaultRoots
        {
            Memory.delete(unwrap r.base, unwrap r.type)
        }

        .defaultRoots.clear()
    }

    // True when the field can be reset to a declared default: the feature is on, the row has a
    // comparable default, is not read-only, and its type is one the grid can copy back safely.
    mtd canReset(item: *PropertiesItem)->bool
    {
        if not .revertButtonsVisible or not item.defaultData or not item.data or not item.type
        {
            return false
        }

        if .isItemReadOnly(item)
        {
            return false
        }

        return canHaveDefault(item.type)
    }

    // Whether the field currently differs from its declared default (drives the marker/revert).
    // IPropertyNotify.isItemAtDefault (first non-Auto along the parent chain) overrides the
    // built-in per-instance comparison.
    mtd computeItemModified(item: *PropertiesItem)->bool
    {
        if not .canReset(item)
        {
            return false
        }

        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf
            {
                let st = scan.ntfyItf.isItemAtDefault(me, item)
                if st != .Auto
                {
                    return st == .Modified
                }
            }

            scan = scan.parent
        }

        // Built-in: modified when any edited instance differs from the default.
        let n = .instanceCount(item)

        if item.type == Core.String
        {
            let d = cast(*String, unwrap item.defaultData)
            for k in n
            {
                if deref cast(*const String, unwrap .instanceAddr(item, k)) != deref d
                {
                    return true
                }
            }

            return false
        }

        let sz = .fieldSize(item)
        if sz == 0
        {
            return false
        }

        for k in n
        {
            if Memory.compare(unwrap .instanceAddr(item, k), unwrap item.defaultData, sz) != 0
            {
                return true
            }
        }

        return false
    }

    // Reset 'item' to its default value. IPropertyNotify.resetItemToDefault (along the parent
    // chain) may take over; otherwise the declared default is written into every edited instance.
    mtd resetItemDefault(item: *PropertiesItem)
    {
        let generation = .generation
        var scan       = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf and scan.ntfyItf.resetItemToDefault(me, item)
            {
                if generation == .generation
                {
                    .refreshItem(item)
                    .commitItemChange(item)
                }

                return
            }

            scan = scan.parent
        }

        if not .canReset(item)
        {
            return
        }

        // Write the default into every instance ourselves (composite editors set selfPropagate,
        // so commitItemChange would not propagate a whole-field write for us).
        let n = .instanceCount(item)
        if item.type == Core.String
        {
            for k in n
            {
                deref cast(*String, unwrap .instanceAddr(item, k)) = deref cast(*const String, unwrap item.defaultData)
            }
        }
        else
        {
            let sz = .fieldSize(item)
            for k in n
            {
                Memory.copy(unwrap .instanceAddr(item, k), unwrap item.defaultData, sz)
            }
        }

        .refreshItem(item)
        .commitItemChange(item)
    }

    // Recompute every row's modified state and sync its revert button. Returns true when a
    // button appeared/disappeared, so the caller re-runs the layout.
    #[Swag.Discardable]
    mtd updateDefaults()->bool
    {
        var changed = false
        for it in .items
        {
            if .updateItemDefaultState(unwrap it)
            {
                changed = true
            }
        }

        return changed
    }
}

internal impl Properties
{
    // Types the grid knows how to compare and copy back for the default feature: dynamic strings
    // (compared/assigned by content) and any POD value (native, enum, bool, color, vector, a POD
    // struct, a static array of POD). Non-POD aggregates (dynamic arrays, structs owning heap
    // buffers) are left out — a raw byte copy would corrupt them.
    func canHaveDefault(type: maybe typeinfo)->bool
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

    // Update one row: refresh its cached modified state and sync its marker.
    //  - Grid (like the Godot/Unreal inspectors): a revert arrow lives in a column docked to the
    //    right of the row, reserved on EVERY resettable row so the value editor never resizes when
    //    the arrow toggles. Toggling only swaps the icon in/out, so it needs no relayout.
    //  - List (like the VSCode settings page): a vertical accent bar along the row's left edge
    //    marks the modified field (painted by paintBackItem); the reset stays available through
    //    the context menu. No floating button, whose alignment reads oddly in full-width rows.
    // Never triggers a relayout (the marker has no layout footprint in either mode).
    mtd updateItemDefaultState(item: *PropertiesItem)->bool
    {
        let wasModified = item.isModified
        item.assignModified(.computeItemModified(item))

        if not .isGridLike()
        {
            if item.isModified != wasModified
            {
                item.line.invalidate()
            }

            return false
        }

        if .canReset(item)
        {
            .ensureRevertButton(item)
        }

        if item.revertButton == null
        {
            return false
        }

        let btn = item.revertButton
        if item.isModified
        {
            if not btn.icon.isValid()
            {
                btn.setIcon(.theme().icon(.Undo, .revertIconSize(btn.position.height)))
            }

            btn.enable(true)
        }
        else
        {
            btn.clearIcon()     // hide the arrow; the docked button still holds the column
            btn.enable(false)
        }

        btn.invalidate()
        return false
    }

    // Create the revert arrow in the row's trailing action margin — a square Overlay icon button
    // (translucent hover, no opaque box that would clash with a pastel/selected row). Grid only:
    // docked to the right of the row and started hidden-but-present (empty icon + disabled) so
    // the reserved column keeps the editor from resizing when the arrow toggles. List rows use
    // the painted modified bar instead (see updateItemDefaultState).
    mtd ensureRevertButton(item: *PropertiesItem)
    {
        if item.revertButton != null or not .isGridLike()
        {
            return
        }

        let host = .rowActionArea(item)
        if not host
        {
            return
        }

        let h = .revertButtonSize()
        with item.revertButton = IconButton.create(host, .theme().icon(.Undo, .revertIconSize(h)), Math.Rectangle{0, 0, h, h})
        {
            .setForm(.Circle)
            .updateFlags(.Overlay)     // Elegant translucent hover without an opaque box.
            .style.addStyleSheetColors("btnIcon_Icon $faintText")
            .maxSize     = Math.Point{h, h}     // square: symmetric horizontally and vertically
            .minSize     = Math.Point{h, h}
            .focusPolicy = .None     // stays out of the keyboard nav order
            .dockStyle   = .Right
            .margin.x    = PropRevertGap     // breathing room from the editor / previous action
            .margin.z    = PropRevertGap

            .sigPressed += func|prop = me, item|(_) { prop.resetItemDefault(item) }
        }

        item.revertButton.clearIcon()     // reserved column, arrow hidden until modified
        item.revertButton.enable(false)
    }
}
