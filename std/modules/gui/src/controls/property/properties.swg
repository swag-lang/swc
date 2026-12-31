#global public

using Core, Pixel

// The property control. This file holds the Properties struct and its lifecycle/state API. Its
// pure theme-split extensions (only `impl Properties`, no new type) use the dotted form
// `properties.<subpart>.swg`, the same way the compiler names `Pass.<subpart>.cpp`:
//   properties.build       — reflection -> rows (addItem/addValue/addStructInternal)
//   properties.layout      — grid/condensed modes + resizable label column
//   properties.paint       — row background/border/separator/disclosure rendering
//   properties.input       — hit-testing, mouse hook, per-row events
//   properties.menu        — the right-click context menu
//   properties.attributes / properties.keyboard / properties.multi
// Files that declare their own type keep a concatenated name after that type: propertiesitem
// (PropertiesItem), actionproperties (ActionProperties), propertiesctrl, propertiesview,
// propertieseditors (IPropertyEditor), validation (PropValidation), + values/.

// Lets a displayed structure, or the host of a [[Gui.Properties]] grid, observe and steer its rows.
//
// Every method has a default, so an implementation overrides only what it needs. The grid asks
// the host implementation installed with [[Gui.Properties.setNotify]], then the implementation of
// every structure along the row's parent chain.
interface IPropertyNotify
{
    // Reacts to a committed change of `item`.
    //
    // `item` is null when the change is no longer tied to a live row: an undo or redo restore
    // recorded against a previous grid content, whose values are already back in the instances.
    mtd itemHasChanged(list: *Properties, item: maybe *PropertiesItem) {}

    // Returns whether `item` is shown; any false answer hides it.
    mtd isItemVisible(list: *Properties, item: *PropertiesItem)->bool => true

    // Returns whether `item` accepts input; any false answer grays the whole row.
    mtd isItemEnabled(list: *Properties, item: *PropertiesItem)->bool => true

    // Returns whether `enumValue` is offered for the enum field of `item`.
    //
    // Answer false to hide a value that makes no sense for the host, such as a `None` entry: the
    // combo box omits it, and an enum-flags block skips its row. The answer is read when the row
    // is built, so rebuild the grid content to evaluate it again.
    mtd isEnumValueVisible(list: *Properties, item: *PropertiesItem, enumValue: Swag.TypeValue)->bool => true

    // Returns whether `item` is read-only at runtime: shown but not editable, and closed to paste.
    //
    // Unlike [[Gui.IPropertyNotify.isItemEnabled]], which grays the whole row, this only locks the
    // editor. The static equivalent is the `Properties.ReadOnly` attribute.
    mtd isItemReadOnly(list: *Properties, item: *PropertiesItem)->bool => false

    // Adds custom entries to the context menu of `item`, before the built-in ones.
    //
    // Give each entry a unique command identifier, and add a separator to set them apart.
    mtd fillPopupMenu(list: *Properties, item: *PropertiesItem, menu: *MenuCtrl) {}

    // Runs a context-menu command that is not a built-in one, and returns whether it was handled.
    //
    // This is how the entries added by [[Gui.IPropertyNotify.fillPopupMenu]] are executed.
    mtd onPopupCommand(list: *Properties, item: *PropertiesItem, cmdId: string)->bool => false

    // Returns the validation state and message of `item`.
    //
    // It is called when the row is built and after every change. The row shows an accent bar and
    // a badge in the state color, with the message as a tooltip. The most severe result along the
    // parent chain wins.
    mtd validateItem(list: *Properties, item: *PropertiesItem)->PropValidationResult => {}

    // Returns whether `item` still holds its default value, which decides whether its row shows the revert marker.
    //
    // Answer `.Auto` to let the grid compare the value with the one the structure declaration
    // initializes the field to, or `.AtDefault` and `.Modified` to force the answer when the test
    // is more involved than a plain comparison. The first answer other than `.Auto` along the
    // parent chain wins.
    mtd isItemAtDefault(list: *Properties, item: *PropertiesItem)->PropDefaultState => .Auto

    // Resets `item` to its default value, and returns whether it did.
    //
    // Answer false to let the grid restore the value declared in the structure. The reset action
    // and the revert marker call it along the parent chain.
    mtd resetItemToDefault(list: *Properties, item: *PropertiesItem)->bool => false
}

// Selects the layout density and presentation of a property editor.
enum PropertiesKind
{
    List          // Uses vertically stacked names, descriptions, and editors.
    Grid          // Uses separate name and value columns.
    Condensed     // Uses a compact classic grid with thin rows and controls.
    Panel         // Uses full-width self-labelled controls and separator categories.
}

internal const PropertiesKindValues: [4] PropertiesKind = [.List, .Grid, .Condensed, .Panel]

// Height of the inner value editors in condensed mode, so they fit the thin rows.
internal const PropCondensedControlHeight = 20_f32

// Air between a condensed enum-flag marker and the wording in the adjacent cell.
internal const PropCondensedCheckTextGap = 6_f32

// Builds and edits reflected structure fields with validation, filtering, defaults, and undo support.
#[Swag.ReflectPublic]
struct Properties
{
    public
    {
        using frameWnd: FrameWnd     // Embedded frame behavior and presentation.

        // Construction options are read-only to callers. Use the setters below when a value has to
        // change so cached layout state remains synchronized.

        readonly
        {
            kind = PropertiesKind.List     // Presentation in force; [[Gui.Properties.setKind]] changes it.
            editorWidth: s32 = 200         // Preferred maximum width of value editors.

            // Affects rows added after the option changes.
            usingFieldsLast: bool

            // Whether modified fields expose the reset-to-default affordance.
            revertButtonsVisible: bool = true

            // Whether the view is restricted to fields that differ from their defaults.
            modifiedOnly: bool
        }
    }

    // Theme-derived implementation metrics. They remain private to the control so callers do not
    // have to coordinate dependent geometry manually.
    // Grid and condensed presentation metrics.
    gridLineHeight:    f32 = 32
    gridLineMargin:    s32 = 4
    gridColumnSize:    s32 = 150
    gridColumnSizeReq: s32     // Explicit width, or zero to fit the captions.
    gridMarginColumn:  s32 = 16
    gridIndentSize:    s32 = 14

    // List and panel presentation metrics.
    listNameMarginBefore:     s32 = 12
    listNameMarginAfter:      s32 = 0
    listContentPaddingBottom: s32 = 12
    listDescMarginAfter:      s32 = 5

    // Inline validation message-bar metrics.
    valBarGlyphWidth: f32 = 32
    valBarIconSize:   f32 = 18
    valBarPaddingX:   f32 = 12
    valBarPaddingY:   f32 = 7
    valBarGap:        f32 = 7
    valBarRadius:     f32

    leftMargin:  s32 = 15
    rightMargin: s32 = 15

    fontSection:  FontFamily
    fontCategory: FontFamily
    fontName:     FontFamily

    public
    {
        sigValueChanged:    SigArray!{func||(*Wnd, maybe *PropertiesItem)}     // Emitted after an edited value changes; item is null for detached undo/redo.
        sigExpandedChanged: SigArray!{func||(*Properties)}     // Emitted after rows were opened or folded.
        groupsStartFolded:  bool                               // Whether a group with no remembered state is built folded.

        // What the grid currently shows. Rows are produced by 'addStruct' and friends and the
        // selection moves with the keyboard and the mouse; a host reads both to follow the grid.

        readonly
        {
            items:   ArrayPtr!{PropertiesItem}     // Rows of the grid, in display order.
            #[Swag.View]
            selItem: maybe *PropertiesItem         // Selected row, or 'null'.
        }

        #[Swag.View]
        late readonly scrollWnd: *ScrollWnd     // Borrowed scrolling viewport, available after the grid is created.
    }

    // View the rows are painted in, established when the grid is created.
    #[Swag.View]
    late edView: *PropertiesView

    // Grid state rebuilt from the rows: section index, hover and selection, and the transient
    // state of one gesture. The grid maintains all of it.
    sections:     Array!{struct { item: maybe *PropertiesItem, lvl: s32 }}     // Section rows and their depth.
    #[Swag.View]
    lastCategory: maybe *PropertiesItem     // The top-level category opened last, which a category of the same name goes on.
    buildHolds:   u32             // Pending [[Gui.Properties.beginBuild]] calls; no layout while any.
    sectionRules: bool = true     // Whether a section label of a panel is followed by a hairline.
    rowGrounds:   bool = true     // Whether the focused and the hovered rows stand on a ground.

    // Per data-column depth: does any row at that depth show a disclosure triangle? Drives the
    // reclaimed triangle gutter for all-leaf depths (see computeLevelMarks / itemLabelGutter).
    gridLevelHasMark:    Array!{bool}                 // Whether any row at that depth shows a triangle.
    groupExpansion:      HashTable!{String, bool}     // Open state of each group by its path, kept across rebuilds.
    #[Swag.View]
    hotItem:             maybe *PropertiesItem        // Row under the mouse.
    currentSectionIndex: u32 = Swag.U32.Max           // Section the viewport is scrolled to.
    stringFilter:        String                       // Active row filter.
    stringFilterMatcher: Text.NameFilter              // Prepared filter reused while filtering and painting.
    cursorSet:           bool                         // Whether the grid set the cursor this frame.
    resizingColumn:      bool                         // Whether a column-resize drag is in progress.
    aniBar:              BlendColor                   // Animation of the live column-resize rule.
    #[Swag.View]
    editPopup:           maybe *Wnd                   // Popup owned by the row being edited.

    // "Reset to default" feature (defaultstate.swg). defaultRoots owns one default-constructed
    // instance per added struct, freed on destroy; every row's defaultData points into it.
    defaultRoots: Array!{PropDefaultRoot}     // One default-constructed instance per added struct.

    // Row the context menu currently operates on. Read by the ActionProperties commands (and
    // any keyboard/toolbar trigger of the same commands); kept set across the async command
    // dispatch that follows doModal.
    #[Swag.View]
    menuItem: maybe *PropertiesItem

    // Undo/redo (propertiesundo.swg). Every field edit committed through commitItemChange records
    // command into undoMgr (unless undoEnabled is off). applyingUndo guards against re-recording
    // while a command is restoring a value. externUndoMgr, when set, receives the commands
    // instead, so the grid shares the host's undo timeline. dragItem/dragCmd coalesce the moves
    // of one slider drag into a single command. generation stamps the grid content: it bumps on
    // clear so commands recorded against dropped rows skip their row refresh.
    #[Swag.View]
    externUndoMgr: maybe *UndoManager     // Undo timeline of the host, when it shares one.

    undoEnabled: bool = true     // Whether edits record undo commands.

    // Recording state of the undo timeline the grid owns.
    undoMgr:      UndoManager                // Commands recorded by this grid.
    applyingUndo: bool                       // Whether a command is restoring a value right now.
    generation:   u64                        // Content stamp, bumped by 'clear'.
    #[Swag.View]
    dragItem:     maybe *PropertiesItem      // Row of the slider drag being coalesced.
    #[Swag.View]
    dragCmd:      maybe *PropUndoCommand     // Command the drag accumulates into.

    // Host-level notify interface (setNotify): consulted for every row, in addition to the
    // per-struct IPropertyNotify implementations bound at build time. This is how a host that
    // does not own the displayed structs (an editor panel showing a document's objects) plugs
    // dynamic visibility, validation and change reactions.
    hostNtfy: maybe IPropertyNotify

    // Build-time state of the opt-in mode (addStructMulti 'onlyNamed'): only fields carrying an
    // explicit Properties.Name attribute get a row.
    buildOnlyNamed: bool

    // What 'addStructMulti' was given, in order, so a change of presentation builds the same
    // rows again.
    added: Array!{PropAddedStruct}
}

// One structure a [[Gui.Properties]] shows, as it was added.
internal struct PropAddedStruct
{
    typeof:     maybe typeinfo
    bases:      Array!{*u8}
    section:    String
    hasSection: bool
    onlyNamed:  bool
}

// The control's own IWnd events. Swag does not allow a split interface impl, so both entry points
// live here; the heavy logic they reach into is in the concern files (paintBackItem in
// properties.paint, the notify dispatch below refreshes via refreshItem).
impl IWnd for Properties
{
    mtd impl onPaint(_: *PaintEvent)
    {
        let colorBar = .cursorSet ? .themeColors().splitView_BarHot : .themeColors().prop_GridColumn
        .aniBar.apply(me, colorBar)
    }

    // Free the default-constructed instances backing the "reset to default" feature. They are
    // heap-allocated per added struct (assignDefaults), so their drop+free is not covered by the
    // struct's automatic field drop.
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .freeDefaultRoots()
    }

    // The validation bar's icon + colors are manually-set Label fields (not theme styles), so they
    // do not follow a theme switch on their own. Re-apply them from the current theme here (exactly
    // like InfoBar reapplies colors on ThemeChanged) — otherwise a bar built under one theme
    // keeps stale colors under the next (e.g. dark-theme light text nearly invisible on the light
    // pastel background).
    mtd impl onThemeEvent(_: *ThemeEvent)
    {
        for itIt in .items
        {
            let it = unwrap itIt
            if it.validationLabel != null and it.validation != .None
            {
                .applyValidationVisual(it)
            }

            if it.flags.has(.Note)
            {
                .applyNoteVisual(it)
            }
        }
    }

    // Built-in commands are handled by ActionProperties (registered in create). A command id
    // that no action claims comes from a custom fillPopupMenu item: dispatch it to the notify
    // interface(s) along the clicked row's parent chain, then refresh — the same contract the
    // old inline `default:` switch case had.
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = false

        let item = .menuItem
        if not item
        {
            return
        }

        let generation = .generation
        var scan       = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf and scan.ntfyItf.onPopupCommand(me, item, evt.id)
            {
                // The command can also fill the grid again
                if generation == .generation
                {
                    .refreshItem(item)
                    .commitItemChange(item)
                }

                evt.accepted = true
                return
            }

            scan = scan.parent
        }
    }
}

// Internal helpers shared across the control's files. Sibling concern files and
// value editors can call them, but they are not part of the public API.
internal impl Properties
{
    // Sets the fonts and the margins of the presentation in force.
    mtd applyKindMetrics(theme: *Theme)
        where .fontCategory.bold keeps theme
        where .fontCategory.boldItalic keeps theme
        where .fontCategory.italic keeps theme
        where .fontCategory.light keeps theme
        where .fontCategory.regular keeps theme
        where .fontCategory.semiBold keeps theme
        where .fontName.bold keeps theme
        where .fontName.regular keeps theme
        where .fontSection.bold keeps theme
        where .fontSection.boldItalic keeps theme
        where .fontSection.italic keeps theme
        where .fontSection.light keeps theme
        where .fontSection.regular keeps theme
        where .fontSection.semiBold keeps theme
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        // Every kind titles a structure in bold one step above the body, and labels its
        // sections in the small spaced semibold capitals of a section label.
        .fontSection          = theme.createDefaultFontFamily(theme.metrics.defaultFontSize + 2)
        .fontCategory         = theme.createDefaultFontFamily(theme.metrics.sectionLabel_FontSize)
        .fontSection.regular  = .fontSection.bold
        .fontCategory.regular = .fontCategory.semiBold
        .fontName             = theme.res.fontDefault
        .gridLineHeight       = 32
        .gridLineMargin       = 4
        if .kind == .List
        {
            .fontName.regular         = .fontName.semiBold
            .leftMargin               = 15
            .rightMargin              = 15
            .listContentPaddingBottom = cast(s32, theme.metrics.property_FieldGap)
        }
        else
        {
            .leftMargin  = 20
            .rightMargin = 8
        }

        // Condensed keeps the two columns and uses compact rows with flat value editors.
        if .kind == .Condensed
        {
            .gridLineHeight = theme.metrics.property_CondensedRowHeight
            .gridLineMargin = 0
            .leftMargin     = 16
        }

        // Panel: full-width self-labeled rows, tight side margins. The line margin
        // is the vertical breathing room between two rows (half above, half below).
        if .kind == .Panel
        {
            .leftMargin     = 8
            .rightMargin    = 8
            .gridLineMargin = 8
        }
    }

    mtd hasActiveFilter()->bool => .modifiedOnly or not .stringFilter.isEmpty()

    mtd itemState(item: *PropertiesItem)->struct { visible, enable: bool }
    {
        var result: #returntype = {visible: true, enable: true}

        if .hostNtfy
        {
            if not .hostNtfy.isItemVisible(me, item)
            {
                result.visible = false
            }

            if not .hostNtfy.isItemEnabled(me, item)
            {
                result.enable = false
            }
        }

        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf
            {
                if not scan.ntfyItf.isItemVisible(me, item)
                {
                    result.visible = false
                }

                if not scan.ntfyItf.isItemEnabled(me, item)
                {
                    result.enable = false
                }
            }

            if not result.visible and not result.enable
            {
                return result
            }

            scan = scan.parent

            // A filter is a request to find a field, so a collapsed ancestor must not hide a
            // match. Keep its expansion bit untouched and reveal the matching branch only for
            // as long as the filter is active.
            if scan and
               not .hasActiveFilter() and
               .canCollapse(scan) and
               not scan.flags.has(.Expanded)
            {
                result.visible = false
            }
        }

        return result
    }

    mtd refreshItem(item: *PropertiesItem)
    {
        if not item.sigRefresh.isEmpty()
        {
            item.sigRefresh.call(item)
            return
        }

        let pointed = item.type orelse item.typeValue.pointedType
        if pointed
        {
            if Reflection.isEnum(pointed) and Reflection.hasAttribute(pointed, Swag.EnumFlags)
            {
                .refreshEnumFlags(item)
            }
            else if Reflection.isEnum(pointed)
            {
                .refreshEnum(item)
            }
            else if Reflection.isBool(pointed)
            {
                .refreshBool(item)
            }
            else if Reflection.isInteger(pointed) or Reflection.isFloat(pointed)
            {
                .refreshNative(item)
            }
            else if Reflection.isString(pointed) and (item.editBox != null)
            {
                item.editBox.setText(deref cast(*const string, unwrap item.data))
                .setEditMixed(item, item.editBox)
            }
            else if pointed == Core.String and (item.editBox != null)
            {
                item.editBox.setText(deref cast(*const String, unwrap item.data))
                .setEditMixed(item, item.editBox)
            }
            else if pointed == Core.String and (item.comboBox != null)
            {
                .refreshFontName(item)
            }
            else if pointed is Swag.TypeInfoStruct as typeStruct
            {
                if typeStruct.fromGeneric == Array
                {
                    .refreshArray(item)
                }
            }
        }
    }
}

impl Properties
{
    // Creates an empty property grid with the `kind` presentation.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, kind = PropertiesKind.List, id: maybe WndId = null)->*Properties
        where result keeps parent
        where ends any Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends parent
    {
        with let ed = Wnd.create!{Properties}(parent, "", position, id)
        {
            .kind = kind

            // The grid is one stop of the keyboard traversal. Its rows and their editors are
            // parts of it, not controls of the surface, and it moves between them itself: see
            // the navigation and edition modes of properties.keyboard.swg.
            .focusPolicy         = .Tab
            .wndFlags            |= .NoFocusRing
            .scrollWnd           = .createView!{ScrollWnd}()
            .scrollWnd.dockStyle = .Center

            // Property editors keep a fixed trailing safe edge beside the
            // overlaid bar, so their width never follows scroll visibility.
            .scrollWnd.updateFlags(.TransparentBars)

            .edView             = .scrollWnd.createView!{PropertiesView}()
            .edView.ed          = ed
            .edView.mode        = .Top
            .edView.spacing     = 0
            .edView.focusPolicy = .Inner
            .edView.wndFlags    |= .NoScroll
            .focusDelegate      = .edView
            .applyKindMetrics(parent.theme())

            .hookOnChildEvent = func(wnd, evt) => onHookChildEvent(wnd, evt)

            // Built-in context-menu commands (Copy/Paste/array ops) go through the shared gui
            // action system instead of a hardcoded id switch. See actionproperties.swg.
            .registerAction!{ActionProperties}()
        }

        return ed
    }

    // Shows the same structures in the `kind` presentation.
    //
    // The rows are built again from the structures added so far, which keeps their values, the
    // filters and the undo history; the selection, the expansion and the scroll position start
    // over. A host that keeps its own rows beside the
    // generated ones adds them again.
    mtd setKind(kind: PropertiesKind)
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        if .kind == kind
        {
            return
        }

        let added = #move .added
        .clearRows()
        .kind = kind
        .applyKindMetrics(.theme())
        for one in added
        {
            .addStructMulti(unwrap one.typeof, one.bases.toSlice(), one.hasSection ? one.section.toString() : null, one.onlyNamed)
        }

        .updateStates()
    }

    // Installs the host notify interface, consulted for every row before the per-structure ones.
    //
    // It lets a host that does not own the displayed structures plug in dynamic visibility and
    // enabling, read-only state, and change reactions. Null removes it.
    mtd setNotify(itf: maybe IPropertyNotify)
        where .hostNtfy keeps itf
    {
        .hostNtfy = itf
    }

    // Sets the preferred maximum width of value editors and refreshes the current layout.
    mtd setEditorWidth(width: s32)
    {
        Swag.assert(width > 0)
        if .editorWidth == width
        {
            return
        }

        .editorWidth = width
        .updateStates()
    }

    // Sets the inner left and right insets of list and panel rows.
    //
    // A host can align the row editors with adjacent content while keeping a separate
    // outer gutter for its scrollbar. The insets apply to the current presentation.
    mtd setRowInsets(left, right: s32)
    {
        Swag.assert(left >= 0 and right >= 0)
        if .leftMargin == left and .rightMargin == right
        {
            return
        }

        .leftMargin  = left
        .rightMargin = right
        .updateStates()
    }

    // Controls whether reflected `using` fields are appended after the struct's own fields.
    //
    // The option applies to structures added after this call.
    mtd setUsingFieldsLast(enabled: bool)
    {
        .usingFieldsLast = enabled
    }

    // Shows `header` above the rows, scrolling with them: settings the host builds by hand before
    // the generated ones, such as the colours and the choices at the head of an inspector.
    //
    // Set it before the first row is added, so it stays the first child of the rows. The grid
    // owns it from then on; call [[Gui.Properties.layoutHeader]] after its height changed.
    mtd setHeader(header: *Wnd)
        where header.parent keeps me
        where me keeps header
        where ends any PropertiesView.children
    {
        header.setParent(.edView)
        .layoutHeader()
    }

    // Lays the rows out again under the header, after its height changed.
    mtd layoutHeader()
    {
        .edView.sendResizeEvent()
    }

    // Puts the top-level categories of the rows in the order `names` gives, each with the rows it
    // holds; the rows before the first category stay first, and a category `names` leaves out
    // keeps its place after those it orders.
    //
    // A structure files its settings under categories of its own and of the structure it uses,
    // walked one after the other: this is how a host reads them as one column in the order it
    // wants, such as STROKE before the ENDS a line adds to it.
    mtd orderCategories(names: [..] const string)
    {
        // The rows in blocks: those before any category, then one block per top-level category.
        var head:   Array!{*PropertiesItem}
        var starts: Array!{u64}
        for item, i in .items
        {
            let it = unwrap item
            if it.flags.has(.Category) and it.level == 0
            {
                starts.add(i)
            }
            else if starts.isEmpty()
            {
                head.add(it)
            }
        }

        if starts.count < 2
        {
            return
        }

        var order: Array!{*PropertiesItem}
        for it in head
        {
            order.add(it)
        }

        var taken: Array!{bool}
        taken.resize(starts.count)

        // Each top-level category with the rows after it, up to the next one.
        var blocks: Array!{struct {first: u64, last: u64}}
        for start, b in starts
        {
            blocks.add({start, b + 1 < starts.count ? starts[b + 1] : .items.count})
        }

        for name in names
        {
            for block, b in blocks where not taken[b] and .items[block.first]!.typeValue.name == name
            {
                for i in block.first until block.last
                {
                    order.add(unwrap .items[i])
                }

                taken[b] = true
            }
        }

        for block, b in blocks where not taken[b]
        {
            for i in block.first until block.last
            {
                order.add(unwrap .items[i])
            }
        }

        // The rows and their lines follow the new order; a header the host set stays first.
        Swag.assert(order.count == .items.count)
        for it, i in order
        {
            .items[i] = it
        }

        var lines: Array!{*Wnd}
        for c in .edView.children
        {
            var isLine = false
            for it in order where it.line == c
            {
                isLine = true
            }

            if not isLine
            {
                lines.add(c)
            }
        }

        for it in order
        {
            lines.add(it.line)
        }

        Swag.assert(lines.count == .edView.children.count)
        for c, i in lines
        {
            .edView.children.buffer![i] = c
        }

        .edView.sendResizeEvent()
    }

    // Sets the row height and gap for a grid denser or looser than its kind.
    //
    // Set these metrics before adding the first row.
    mtd setRowMetrics(height: f32, gap: f32)
    {
        .gridLineHeight = height
        .gridLineMargin = cast(s32, gap)
    }

    // Shows or hides the rule after a section label in a panel.
    //
    // This is useful when the panel's other sections are labels alone, such as in an inspector.
    mtd setSectionRules(visible: bool)
    {
        .sectionRules = visible
        .invalidate()
    }

    // Shows or hides the ground behind focused and hovered rows.
    //
    // An inspector whose rows are controls may leave it out; the ground would only show behind
    // the labels.
    mtd setRowGrounds(visible: bool)
    {
        .rowGrounds = visible
        .invalidate()
    }

    // Shows or hides reset-to-default affordances for modified values.
    mtd setRevertButtonsVisible(visible: bool)
    {
        if .revertButtonsVisible == visible
        {
            return
        }

        .revertButtonsVisible = visible
        discard .updateDefaults()
        .invalidate()
    }

    // Removes every displayed structure and row, keeping the widget alive for new content.
    //
    // Bind the new content with [[Gui.Properties.addStruct]] or [[Gui.Properties.addStructMulti]],
    // as an editor panel does when it follows the current selection. The undo history recorded so
    // far survives on an external manager, detached from the rows; the internal one is cleared
    // with the content it refers to.
    mtd clear()
        where ends .added
    {
        if not .externUndoMgr
        {
            .undoMgr.clear()
        }

        .added.clear()
        .clearRows()
    }

    // Removes every row, leaving the undo history and the record of the added structures alone.
    internal mtd clearRows()
    {
        .generation   += 1
        .dragItem     = null
        .dragCmd      = null
        .hotItem, .selItem, .menuItem = null
        .lastCategory = null

        .rememberGroups()
        .freeDefaultRoots()

        for it in .items
        {
            it!.line.destroyNow()
        }

        .items.clear()
        .sections.clear()
        .gridLevelHasMark.clear()
        .currentSectionIndex = Swag.U32.Max
        .updateStates()
    }

    // Holds the layout back while several structures are added, so that the rows are laid out once.
    //
    // Each call must be matched by one [[Gui.Properties.endBuild]].
    mtd beginBuild()
    {
        .buildHolds += 1
    }

    // Lays out the rows added since [[Gui.Properties.beginBuild]].
    mtd endBuild()
    {
        Swag.assert(.buildHolds > 0)
        .buildHolds -= 1
        if not .buildHolds
        {
            .updateStates()
            .edView.sendResizeEvent()
        }
    }

    // Appends a row for each field of the structure `val` holds, under an optional `section` heading.
    //
    // The grid edits the structure in place, so it must outlive the rows.
    mtd addStruct(val: any, section: maybe string = null)
    {
        let typeof = Swag.kindOf(val)
        Swag.assert(typeof.kind == .Struct)

        var bases: Array!{*u8}
        bases.add(cast(*u8, val.buffer))
        .addStructMulti(typeof, bases.toSlice(), section)
    }

    // Appends rows that edit several instances of the structure type `typeof` together.
    //
    // `bases` holds the base address of each instance, at least one. Editing a field writes it
    // into every instance, and a field whose value differs across the instances is shown as
    // mixed. With a single base this behaves like [[Gui.Properties.addStruct]]. With `onlyNamed`,
    // only the fields carrying an explicit `Properties.Name` attribute get a row, which suits a
    // structure whose fields are mostly internal state.
    mtd addStructMulti(typeof: typeinfo, bases: [..] const (*u8), section: maybe string = null, onlyNamed = false)
    {
        Swag.assert(typeof.kind == .Struct)
        Swag.assert(bases.count >= 1)

        .buildOnlyNamed = onlyNamed
        defer .buildOnlyNamed = false

        with let record = .added.emplaceInitAddress()
        {
            .typeof     = typeof
            .hasSection = section != null
            .onlyNamed  = onlyNamed
            if section
            {
                .section = section
            }

            for b in bases
            {
                .bases.add(b)
            }
        }

        let firstItemIdx   = .items.count
        var item: maybe *PropertiesItem
        let numItemsBefore = .items.count

        // Section
        if section != null
        {
            let v = Swag.TypeValue{name: section}
            item = .addItem(v, null, null)
            item.flags.add(.Section | .NoSeparator | .Expanded | .NoFocus)
            item.label.style.setFont(ref .fontSection)
            item.section = cast(u32, .sections.count)
            .sections.add({item, lvl: 0})
        }
        // Creates an empty parent item. The placeholder row is invisible: it must not
        // consume any vertical room (addItem turns a zero height into gridLineHeight,
        // and gives Panel rows their inter-row margins).
        else
        {
            let v: Swag.TypeValue
            item = .addItem(v, null, null, 0, .None)
            item.flags.add(.Section | .NoSeparator | .Expanded | .NoFocus)
            item.valueCellHeight      = 0
            item.line.position.height = 0
            item.line.preferredSize.y = 0
            item.line.margin.y, item.line.margin.w = 0
        }

        let typeStruct = assume cast(*const Swag.TypeInfoStruct, typeof)
        .addStructInternal(typeStruct, cast([*] u8, bases[0]), item)

        item.numChilds = cast(u32, (.items.count - numItemsBefore))

        .assignInstances(firstItemIdx, bases)
        .assignDefaults(firstItemIdx, typeof, cast([*] u8, bases[0]))
        .assignUndoSnapshots(firstItemIdx)

        // Editors were first filled from instance 0 before the instance addresses existed;
        // refresh so any field that differs across instances now shows as "mixed".
        if bases.count > 1
        {
            .refresh()
        }

        .updateStates()
        if not .buildHolds
        {
            .edView.sendResizeEvent()
        }
    }

    // Fill in the per-instance field addresses of every item created since 'fromIdx'.
    // Each field sits at a fixed offset from its struct base, so its address in instance
    // k is `base[k] + (item.data - base[0])`. Items under a dynamic array keep a single
    // address (their element storage is not at a fixed struct offset).
    internal mtd assignInstances(fromIdx: u64, bases: [..] const (*u8))
        where me keeps bases
    {
        if bases.count <= 1
        {
            return
        }

        let base0 = cast([*] u8, bases[0])
        for i in fromIdx until .items.count
        {
            let it = unwrap .items[i]
            it.dataInstances.clear()
            if not it.data
            {
                continue
            }

            if .isUnderDynamicArray(it)
            {
                it.dataInstances.add(it.data)
                continue
            }

            let off = cast(maybe [*] u8, it.data) - base0
            for b in bases
            {
                it.dataInstances.add(cast(*u8, (cast([*] u8, b) + off)))
            }
        }
    }

    // Reloads every editor from the data it is bound to.
    //
    // The values found then are those that the next edits are undone to.
    mtd refresh()
    {
        .refreshRows()
        .assignUndoSnapshots(0)
    }

    // Reloads every row. The rows of a dynamic array are made again when its count changed.
    internal mtd refreshRows()
    {
        var index = 0_u64
        while index < .items.count
        {
            .refreshItem(unwrap .items[index])
            index += 1
        }
    }

    // Commits a value an editor wrote, with propagation, undo, refresh, validation, layout, and notifications.
    //
    // Custom [[Gui.IPropertyEditor]] implementations call it once per logical edit, after updating
    // the bound data.
    mtd commitItemChange(item: *PropertiesItem)
    {
        // Multi-selection: the editor wrote the new value into instance 0; mirror it into
        // the other edited instances so they all change together. Composite editors that
        // touch only part of the field (vector component, enum-flags bit) write every
        // instance themselves and opt out, so we don't overwrite the untouched parts.
        if not item.selfPropagate
        {
            .propagateField(item)
        }

        .recordItemChange(item)
    }

    // Records a change that every edited instance already has, and tells it.
    internal mtd recordItemChange(item: *PropertiesItem)
    {
        // Record the edit for undo/redo (diff against the row's snapshot). Skipped while a
        // command is itself restoring a value (applyingUndo), so undo/redo don't re-record.
        if not .applyingUndo
        {
            .recordUndo(item)
        }

        .finishItemChange(item)
    }

    // The refresh/relayout/notify tail shared by a user edit and by an undo/redo
    // restore (applyUndoValue) — everything except propagation and undo recording.
    //
    // The one who listens can fill the grid again, which ends the row: nobody is told after that.
    internal mtd finishItemChange(item: *PropertiesItem)
    {
        .refreshRows()

        // A change can add/remove a validation bar (row height) or flip a row's revert marker
        // (row layout): relay out the grid so the rows below shift and the scroll size stays
        // correct.
        var relayout        = .updateValidation()
        let defaultsChanged = .updateDefaults()
        .updateGroups()
        if defaultsChanged
        {
            relayout = true
        }

        if .modifiedOnly
        {
            // The edited row may have entered or left the modified-only result set.
            .updateStates()
            relayout = false
        }
        else if relayout
        {
            .applyLayout()
            .scrollWnd.view.sendResizeEvent()
        }

        let generation = .generation
        .sigValueChanged.call(me, item)
        if generation != .generation
        {
            return
        }

        // Notify the host, then all the hierarchy
        .hostNtfy?.itemHasChanged(me, item)

        var scan = cast(maybe *PropertiesItem, item)
        while scan and generation == .generation
        {
            scan.ntfyItf?.itemHasChanged(me, item)
            if generation == .generation
            {
                scan = scan.parent
            }
        }

        if generation != .generation
        {
            return
        }

        if Reflection.hasAttribute(item.typeValue, .RecalcLayout)
        {
            .updateStates()
        }
    }

    // Shows only the rows whose text matches `filter`, ignoring Latin-1 case; an empty filter shows every row.
    //
    // Words can match in any order; see [[Core.Text.NameFilter]] for the syntax.
    mtd setFilter(filter: string)
    {
        if .stringFilter == filter
        {
            return
        }

        .stringFilter        = filter
        .stringFilterMatcher = assume Text.NameFilter.create(filter)
        .updateStates()
    }

    // Counts visible rows whose value name or description matches the text filter.
    //
    // Returns zero when no text filter is set.
    mtd matchCount()->u32
    {
        if .stringFilter.isEmpty()
        {
            return 0
        }

        var result = 0_u32
        for it in .items
        {
            let item = unwrap it
            if item.data != null and item.line.isLocallyVisible() and .matchesName(item)
            {
                result += 1
            }
        }

        return result
    }

    // Counts the fields of the section `index` of the section index, its subsections included,
    // that the filters in force let through: every field without a filter, the ones the search
    // found or that differ from their defaults with one.
    internal mtd sectionFieldCount(index: u64)->u32
    {
        let section = .sections[index].item
        var result  = 0_u32
        for it in .items
        {
            let item = unwrap it
            if item.data == null or (item.parent != null and item.parent.data != null)
            {
                continue
            }

            var scan = item.parent
            while scan and scan != section
            {
                scan = scan.parent
            }

            if not scan
            {
                continue
            }

            if not .stringFilter.isEmpty() and not .matchesName(item)
            {
                continue
            }

            if .modifiedOnly and not item.isModified
            {
                continue
            }

            result += 1
        }

        return result
    }

    // Restricts the view to fields that differ from their declared defaults.
    //
    // Text filtering and the modified-only filter compose, and matching descendants remain
    // visible through collapsed categories while either filter is active.
    mtd setModifiedOnly(enabled: bool)
    {
        if .modifiedOnly == enabled
        {
            return
        }

        .modifiedOnly = enabled
        .updateStates()
    }

    // Expands every collapsible row: sections, categories and groups in grid presentations,
    // the groups of nested structures in the others.
    mtd expandAll()
    {
        for item in .items where .canCollapse(unwrap item)
        {
            item.flags.add(.Expanded)
        }

        .updateStates()
        .sigExpandedChanged.call(me)
    }

    // Collapses every visible collapsible row: sections, categories and groups in grid
    // presentations, the groups of nested structures in the others.
    //
    // The invisible root used when [[Gui.Properties.addStruct]] has no section label remains
    // expanded so collapsing the view never hides the complete editor behind a row the user
    // cannot reopen.
    mtd collapseAll()
    {
        for item in .items where .canCollapse(unwrap item) and item.line.position.height > 0
        {
            item.flags.remove(.Expanded)
        }

        .updateStates()
        .sigExpandedChanged.call(me)
    }

    // Expands only the branches containing fields that differ from their declared defaults.
    //
    // Other visible branches are collapsed; the current text and modified-only filters remain
    // unchanged.
    mtd expandModified()
    {
        for item in .items where .canCollapse(unwrap item) and item.line.position.height > 0
        {
            item.flags.remove(.Expanded)
        }

        for item in .items where item!.isModified
        {
            var parent = item.parent
            while parent
            {
                if .canCollapse(parent)
                {
                    parent.flags.add(.Expanded)
                }

                parent = parent.parent
            }
        }

        .updateStates()
        .sigExpandedChanged.call(me)
    }

    // Shows only the section at `sectionIndex`; an index past the last section shows every section.
    mtd setCurrentSection(sectionIndex: u32)
    {
        .currentSectionIndex = sectionIndex
        .updateStates()
    }

    // Returns whether `item` is read-only: shown, but closed to editing and paste.
    //
    // A static string, a field tagged with the `ReadOnly` attribute, and a row a notify interface
    // along the parent chain declares read-only are all read-only.
    mtd isItemReadOnly(item: *PropertiesItem)->bool
    {
        if not item.type
        {
            return false
        }

        // Static strings are inherently read-only (shown with a read-only editor).
        if item.type == maybe string
        {
            return true
        }

        if Reflection.hasAttribute(item.typeValue, .ReadOnly)
        {
            return true
        }

        if .hostNtfy and .hostNtfy.isItemReadOnly(me, item)
        {
            return true
        }

        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf and scan.ntfyItf.isItemReadOnly(me, item)
            {
                return true
            }

            scan = scan.parent
        }

        return false
    }

    // Returns true if the given item can be changed (edited / pasted into)
    internal mtd canChangeItem(item: *PropertiesItem)->bool
    {
        if not item.data or not item.type
        {
            return false
        }

        if .isItemReadOnly(item)
        {
            return false
        }

        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.line != null and scan.line.isDisabled()
            {
                return false
            }

            scan = scan.parent
        }

        return true
    }

    // Update the state of the given item
    internal mtd updateItemState(item: *PropertiesItem)
    {
        var mustShow   = false
        var mustEnable = false

        // The `enabled` field of a group shows as the box of the group header, never as a row.
        // Hidden, it still takes the edits of the header box, so it keeps its enabled state.
        let inSection = item.section == .currentSectionIndex or .currentSectionIndex >= .sections.count
        if item.flags.has(.GroupSwitch)
        {
            mustEnable = .itemState(item).enable
        }
        else if inSection
        {
            mustShow = not .modifiedOnly or (item.data != null and item.isModified)
            if mustShow and not .stringFilter.isEmpty()
            {
                mustShow = .stringFilterMatcher.isMatch(item.filter.toString())
            }

            if mustShow
            {
                destructure {
                    visible: mustShow, enable: mustEnable
                } = .itemState(item)
            }
        }

        item.line.show(mustShow)
        item.line.enable(mustEnable)

        // Read-only items stay visible and selectable (so they can still be copied and the
        // context menu opened). An edit box becomes read-only — focusable but not editable,
        // exactly like a static string; any other editor (slider, combo, checkbox, ...) is
        // grayed instead, since those have no read-only mode.
        let readOnly = .isItemReadOnly(item)
        if item.editBox != null
        {
            if readOnly
            {
                item.editBox.updateFlags(.ReadOnly)
            }
            else
            {
                item.editBox.updateFlags(remove: .ReadOnly)
            }
        }

        for c in item.line.children
        {
            if item.label != null and c == item.label
            {
                continue
            }

            if item.labelDesc != null and c == item.labelDesc
            {
                continue
            }

            if item.validationLabel != null and c == item.validationLabel
            {
                continue
            }

            if item.editBox != null and c == cast(maybe *Wnd, item.editBox)
            {
                continue
            }

            // The revert arrow manages its own enabled state (enabled only while modified), so it
            // must not be swept along with the row's read-only state here.
            if item.revertButton != null and c == cast(maybe *Wnd, item.revertButton)
            {
                continue
            }

            c.enable(not readOnly)
        }

        // If an item is visible, then we show also all of its parents, in order
        // to put the item in context
        if mustShow
        {
            var scan = item.parent
            while scan and not scan.line.isVisible()
            {
                scan.line.show()

                destructure {visible: _, enable: mustEnable} = .itemState(scan)
                scan.line.enable(mustEnable)

                scan = scan.parent
            }
        }
    }

    // Update the show/hide state of all content
    internal mtd updateStates()
    {
        if .buildHolds
        {
            return
        }

        // Refresh which depths reserve a triangle slot before the layout below re-syncs the label
        // paddings (syncColumnLabels, via applyLayout -> resize) that depend on it.
        .computeLevelMarks()

        .updateValidation()
        .updateDefaults()
        for it in .items
        {
            .updateItemState(unwrap it)
        }

        .updateGroups()
        .applyLayout()
        .scrollWnd.view.sendResizeEvent()
    }
}
