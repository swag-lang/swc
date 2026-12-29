#global public

using Core, Pixel

// Selects the standard labels created by [[Gui.Properties.addItem]].
#[Swag.EnumFlags]
enum PropertiesAddItemFlags
{
    None = 0        // Creates no standard label.
    Name            // Creates the field-name label.
    Description     // Creates the description label when reflection metadata supplies one.
}

// Controls the presentation and interaction of a [[Gui.PropertiesItem]].
#[Swag.EnumFlags]
enum PropertiesItemFlags
{
    None = 0        // Uses the default row behavior.
    NoSeparator     // Suppresses the row separator.
    NoFocus         // Excludes the row from keyboard navigation.
    Section         // Marks a top-level section row.
    Category        // Marks a category row.
    Expanded        // Shows the row's descendants.

    // Decorator rows injected from field attributes (properties.build.swg): a non-collapsible
    // divider label (Header), a blank vertical gap (Spacer) and an informational bar (Note).
    Header     // Marks a non-collapsible heading row.
    Spacer     // Marks a vertical spacing row.
    Note       // Marks an informational note row.

    // A nested structure shown as a group: a chevron and its name over its indented fields, in
    // every presentation. GroupSwitch marks the `enabled` field of a group, built but hidden,
    // whose check box the group header carries.
    Group           // Marks the header row of a nested structure.
    GroupSwitch     // Marks the `enabled` field hoisted into its group header.
}

// Stores one row of a [[Gui.Properties]] grid: its window, its bound field, its editors, and its validation state.
//
// The bound field is a type and an address, plus one address per instance for multi-selection.
// Rows are created by [[Gui.Properties.addItem]] and stored flat in [[Gui.Properties.items]], with
// the hierarchy tracked through the `parent` pointer.
struct PropertiesItem
{
    filter: String

    // Names an array element by its number. The name of a field belongs to its type instead.
    elementName: String

    public
    {
        #[Swag.View]
        late line: *Wnd          // Window hosting this row's editor.
        #[Swag.View]
        data:      maybe *u8     // Address of the bound field.
    }

    // Field address in every edited instance (multi-selection). [0] aliases `data`.
    // Empty or a single entry means a plain single-instance edit. Items under a dynamic
    // array are left single (their element addresses are not at a fixed struct offset).
    dataInstances: Array!{*u8}

    // When set, the editor writes each instance itself (e.g. a vector component or an
    // enum-flags bit), so commitItemChange must not blindly copy the whole field over the
    // others — that would clobber the components/bits the user did not touch.
    selfPropagate: bool

    // "Reset to default" tracking (defaultstate.swg). defaultData points into the default-
    // constructed root instance at this field's fixed offset, i.e. the value the field is
    // initialized to in the struct declaration; it is null when there is no comparable default
    // (rows under a dynamic array, non-POD aggregates, ...). isModified caches whether the
    // current value differs from that default (recomputed on build and after every change);
    // revertButton is the lazily-created revert affordance shown while the row is modified.
    #[Swag.View]
    defaultData: maybe *u8

    isModified: bool

    #[Swag.View]
    late revertButton: *IconButton

    #[Swag.View]
    late arrayAddButton: *IconButton

    // Undo/redo snapshot (propertiesundo.swg): the last value the grid committed for this
    // field, kept per row so commitItemChange can diff the new value against it and record one undo
    // command. Captured at build for every snapshot-able row (POD or String); left invalid for
    // rows that cannot be safely byte-copied (dynamic arrays, non-POD aggregates).
    undoValue: PropFieldValue

    public
    {
        type:      maybe typeinfo            // Bound field type.
        typeValue: Swag.TypeValue            // Reflection metadata of the bound field.
        #[Swag.View]
        parent:    maybe *PropertiesItem     // Parent row, or null for a root.
        flags:     PropertiesItemFlags       // Presentation and interaction flags.
        userData0: maybe *void               // First application-defined pointer payload.
        userData1: maybe *void               // Second application-defined pointer payload.

        #[Swag.View]
        late label:     *Label     // Primary row label.
        description:    String     // Displayed field description.
        #[Swag.View]
        late labelDesc: *Label     // Description label.
    }

    // Per-item validation (info/warning/error) shown as an inline colored message bar
    // stacked under the row.
    validation: PropValidation

    validationMsg: String

    #[Swag.View]
    late validationLabel: *Label

    public
    {
        late
        {
            #[Swag.View]
            editBox:   *EditBox         // Text editor of the row, when its field uses one.
            #[Swag.View]
            checkBox:  *CheckButton     // Check box of the row, when its field uses one.
            #[Swag.View]
            comboBox:  *ComboBox        // Combo box of the row, when its field uses one.
            #[Swag.View]
            sliderBox: *SliderCtrl      // Slider of the row, when its field uses one.
        }

        sigResize:  SigArray!{func||(*PropertiesItem)}     // Emitted after the view resized the row.
        sigRefresh: SigArray!{func||(*PropertiesItem)}     // Emitted when the grid reloads the row; an editor pushes the value back into its widgets.
    }

    ntfyItf: maybe IPropertyNotify

    aniFocusBk: BlendColor

    level: u32

    numChilds: u32

    section: u32

    // Grid only: height of the value cell (label + editor) on its own. The row grows below
    // it to host the validation message bar, so we keep the base height to restore/recompute.
    valueCellHeight: f32

    // Group rows (properties.groups.swg): the hoisted `enabled` field and the check box the
    // header shows for it, and the last visible descendant the guide under the chevron reaches.
    #[Swag.View]
    groupSwitch:      maybe *PropertiesItem
    #[Swag.View]
    late switchCheck: *CheckButton
    #[Swag.View]
    guideEnd:         maybe *PropertiesItem
    faded:            bool     // Whether the row's words are faint under a group switched off.

    // Dynamic-array editor cache. Keep it separate from the public application payloads.
    arrayElementCount: u64
}

// Keeps public row state read-only while allowing the property-grid implementation to update it.
internal impl PropertiesItem
{
    mtd initialize(line: *Wnd, type: maybe typeinfo, typeValue: Swag.TypeValue, data: maybe *u8, parent: maybe *PropertiesItem)
        where .data keeps data
        where .line keeps line
        where .parent keeps parent
        where .type keeps type
        where .typeValue.name keeps typeValue
        where .typeValue.pointedType keeps typeValue
    {
        .line      = line
        .type      = type
        .typeValue = typeValue
        .data      = data
        .parent    = parent
        if parent and (Reflection.isStaticArray(parent.type) or Reflection.dynamicArrayElementType(parent.type) != null)
        {
            .elementName    = String.from(typeValue.name)
            .typeValue.name = .elementName.toString()
        }
    }

    mtd assignModified(modified: bool)
    {
        .isModified = modified
    }

    mtd assignLabel(label: *Label)
        where .label keeps label
    {
        .label = label
    }

    mtd assignDescription(description: String)
    {
        .description = description
    }

    mtd assignDescriptionLabel(label: *Label)
        where .labelDesc keeps label
    {
        .labelDesc = label
    }

    mtd assignValidation(state: PropValidation, message: String)
    {
        .validation    = state
        .validationMsg = message
    }

    mtd assignValidationLabel(label: *Label)
        where .validationLabel keeps label
    {
        .validationLabel = label
    }

    mtd assignEditBox(edit: *EditBox)
        where .editBox keeps edit
    {
        .editBox = edit
    }

    mtd assignCheckBox(check: *CheckButton)
        where .checkBox keeps check
    {
        .checkBox = check
    }

    mtd assignComboBox(combo: *ComboBox)
        where .comboBox keeps combo
    {
        .comboBox = combo
    }

    mtd assignSliderBox(slider: *SliderCtrl)
        where .sliderBox keeps slider
    {
        .sliderBox = slider
    }
}
