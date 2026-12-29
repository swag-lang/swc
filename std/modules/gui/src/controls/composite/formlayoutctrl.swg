#global public

using Core, Pixel

// Selects where a form places labels relative to their fields.
enum FormLabelPlacement
{
    Above     // Places each label above its field.
    Left      // Places labels in a shared column to the left of fields.
}

// Configures the geometry and the label presentation shared by every row in a [[Gui.FormLayoutCtrl]].
//
// The form creates its own labels, so `labelFont` and `labelFlags` are how a surface gives them
// its own emphasis instead of restyling them one by one after the fact.
struct FormLayoutOptions
{
    public
    {
        labelPlacement: FormLabelPlacement = Above         // Label placement used by every row.
        labelWidth                         = 112.0_f32     // Minimum width of the label column in `Left` mode.
        labelHeight                        = 22.0_f32      // Height reserved for each label.
        fieldHeight                        = 34.0_f32      // Minimum height reserved for each field.
        helpHeight                         = 20.0_f32      // Minimum height reserved for optional help text.
        labelSpacing                       = 4.0_f32       // Gap between a label and its field.
        controlSpacing                     = 8.0_f32       // Gap between a field and its optional action.
        helpSpacing                        = 4.0_f32       // Gap before optional help text.
        rowSpacing                         = 12.0_f32      // Gap between consecutive rows.
        #[Swag.View]
        labelFont:      maybe *Font        = null          // Font applied to every created label, or the theme font.
        labelFlags:     LabelFlags         = None          // Presentation options applied to every created label.
    }
}

// Describes one field row owned and arranged by a [[Gui.FormLayoutCtrl]].
struct FormLayoutRow
{
    public readonly
    {
        #[Swag.View]
        label:  *Label           // Label created and owned by the form.
        #[Swag.View]
        field:  *Wnd             // Caller-created field owned by the form.
        #[Swag.View]
        action: maybe *Wnd       // Optional trailing action owned by the form.
        #[Swag.View]
        help:   maybe *Label     // Optional explanatory label owned by the form.
    }
}

// Arranges labeled fields from a compact row description instead of fixed coordinates.
//
// The `addTextField`, `addPasswordField`, `addChoiceField`, and `addOptionField` builders
// create a control, append its row, and return the concrete control, so a caller never looks
// a field up by name. Add the optional trailing control of the row that was just appended with
// [[Gui.FormLayoutCtrl.addRowAction]] or [[Gui.FormLayoutCtrl.addRowChoice]]. Use
// [[Gui.FormLayoutCtrl.addField]] directly for a control the builders do not create.
//
// The form owns the labels it creates and the layout of every row; the caller keeps the
// concrete control pointers.
//
// ```swag
// let form = FormLayoutCtrl.create(parent)
// let path = form.addTextField("CONTAINER FILE", placeholder: "C:\\private.vault")
// let browse = form.addRowAction("Browse")
// let password = form.addPasswordField("PASSWORD")
// form.computeLayout()
// ```
struct FormLayoutCtrl
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        options: FormLayoutOptions     // Geometry applied to all rows.

        readonly
        {
            rows: Array!{FormLayoutRow}     // Rows in display order.
            contentHeight: f32     // Height required by the latest layout pass.
        }
    }
}

impl IWnd for FormLayoutCtrl
{
    mtd impl onLayout()
    {
        .computeLayout()
    }

    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .computeLayout()
        .wnd.IWnd.onResizeEvent(evt)
    }

    // Reports the height the filled rows need at `available.x`.
    //
    // A form has no height of its own to author: it is exactly as tall as its rows, and a row
    // carrying a wrapped help paragraph is as tall as that paragraph is at the width it will be
    // drawn at. Answering here is what makes a docked form re-measure itself on every layout pass
    // — after a language switch, and after the window is narrowed — instead of keeping the height
    // it happened to need when it was filled. Until it did, the last help paragraph of a card was
    // simply cut off in a language that says the same thing in more words, and
    // [[Gui.Testing.assertContentFits]] could not see it either, because a window that reports no
    // content size is exempt from that check.
    //
    // The width is left to the caller: a form is a band, and a band takes the width it is docked
    // into.
    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        let width = Math.max(available.x - .padding.x - .padding.z, 0)
        return Math.Point{0, .rowsHeight(width) + .padding.y + .padding.w}
    }
}

private impl FormLayoutCtrl
{
    // Returns the height the help text of `row` needs at `width`, never below its option.
    //
    // Help text wraps, so its height belongs to the width it will be drawn at: a sentence
    // that fits on two lines in one language takes three in another, and a reserved
    // height would cut the last one off.
    mtd rowHelpHeight(row: *const FormLayoutRow, width: f32)->f32
    {
        if not row.help
        {
            return 0
        }

        return Math.max(.options.helpHeight, row.help.measure(Math.Point{width, 0}).preferred.y)
    }

    // Returns the width of the label column in `Left` mode, never below its option.
    mtd labelColumnWidth()->f32
    {
        var result = .options.labelWidth
        for ref row in .rows
        {
            result = Math.max(result, row.label.measure({}).preferred.x)
        }

        return result
    }

    mtd rowFieldHeight(row: *const FormLayoutRow, available: Math.Point)->f32
    {
        let fieldHint = row.field.measure(available)
        var result    = Math.max(.options.fieldHeight, fieldHint.preferred.y)
        if row.action
        {
            let actionHint = row.action.measure(available)
            result = Math.max(result, actionHint.preferred.y)
        }

        return result
    }

    // Advances the cursor past `row`, arranging its controls when `place` is set.
    //
    // The measure pass and the arrange pass are one walk on purpose: a form sized by one rule and
    // drawn by another is how a wrapped paragraph ends up short of a line that nobody can account
    // for.
    mtd arrangeRowAbove(row: *const FormLayoutRow, client: Math.Rectangle, y: f32, place: bool)->f32
    {
        // A row with no name spends no line on one. An option carries its wording on the control
        // itself, and a blank label above it reserves the height of a name that is not there —
        // which reads as the option having drifted away from the field it qualifies.
        var cursor = y
        if not row.label.name.isEmpty()
        {
            if place
            {
                row.label.arrange(Math.Rectangle{client.x, y, client.width, .options.labelHeight})
            }

            cursor += .options.labelHeight + .options.labelSpacing
        }
        else if place
        {
            row.label.arrange(Math.Rectangle{client.x, y, client.width, 0})
        }

        let height = .rowFieldHeight(row, Math.Point{client.width, client.height})

        var actionWidth = 0_f32
        if row.action
        {
            let action = row.action
            actionWidth = action.measure(Math.Point{client.width, height}).preferred.x
            actionWidth = Math.max(actionWidth, action.minSize.x)
        }

        let actionGap  = row.action ? .options.controlSpacing : 0
        let fieldWidth = Math.max(0, client.width - actionWidth - actionGap)
        if place
        {
            row.field.arrange(Math.Rectangle{client.x, cursor, fieldWidth, height})
            row.action?.arrange(Math.Rectangle{client.x + fieldWidth + actionGap, cursor, actionWidth, height})
        }

        cursor += height

        if row.help
        {
            let helpHeight = .rowHelpHeight(row, client.width)
            cursor += .options.helpSpacing
            if place
            {
                row.help.arrange(Math.Rectangle{client.x, cursor, client.width, helpHeight})
            }

            cursor += helpHeight
        }

        return cursor
    }

    mtd arrangeRowLeft(row: *const FormLayoutRow, client: Math.Rectangle, y: f32, labelWidth: f32, place: bool)->f32
    {
        let fieldX         = client.x + labelWidth + .options.labelSpacing
        let availableWidth = Math.max(0, client.width - labelWidth - .options.labelSpacing)
        let height         = .rowFieldHeight(row, Math.Point{availableWidth, client.height})
        if place
        {
            row.label.arrange(Math.Rectangle{client.x, y, labelWidth, height})
        }

        var actionWidth = 0_f32
        if row.action
        {
            let action = row.action
            actionWidth = action.measure(Math.Point{availableWidth, height}).preferred.x
            actionWidth = Math.max(actionWidth, action.minSize.x)
        }

        let actionGap  = row.action ? .options.controlSpacing : 0
        let fieldWidth = Math.max(0, availableWidth - actionWidth - actionGap)
        if place
        {
            row.field.arrange(Math.Rectangle{fieldX, y, fieldWidth, height})
            row.action?.arrange(Math.Rectangle{fieldX + fieldWidth + actionGap, y, actionWidth, height})
        }

        var cursor = y + height

        if row.help
        {
            let helpHeight = .rowHelpHeight(row, availableWidth)
            cursor += .options.helpSpacing
            if place
            {
                row.help.arrange(Math.Rectangle{fieldX, cursor, availableWidth, helpHeight})
            }

            cursor += helpHeight
        }

        return cursor
    }

    // Walks every row inside `client`, arranging as it goes when `place` is set, and returns the
    // height the rows need.
    mtd walkRows(client: Math.Rectangle, place: bool)->f32
    {
        // In `Left` mode the label column is shared, so it is measured once for the whole
        // form: a column sized row by row would leave the fields on a ragged edge.
        let labelWidth = .options.labelPlacement == .Left ? .labelColumnWidth() : 0

        var cursor = client.y
        for ref row, index in .rows
        {
            cursor = .options.labelPlacement == .Above ? .arrangeRowAbove(row, client, cursor, place) : .arrangeRowLeft(row, client, cursor, labelWidth, place)
            if index + 1 < .rows.count
            {
                cursor += .options.rowSpacing
            }
        }

        return Math.max(0, cursor - client.y)
    }

    // Returns the height the rows need in a client area `width` wide, without moving anything.
    mtd rowsHeight(width: f32)->f32
    {
        var client = .paddedClientRect()
        client.x, client.y = 0
        client.width       = width
        return .walkRows(client, false)
    }

    // Gives the row appended last its single trailing control.
    mtd attachToLastRow(control: *Wnd)
    {
        Swag.assert(not .rows.isEmpty(), "a trailing control needs a field row to extend")
        let row = .rows.backPtr()
        Swag.assert(row.action == null, "a form row holds a single trailing control")
        row.action = control
        .invalidateLayout()
    }
}

impl FormLayoutCtrl
{
    // Creates an empty form layout inside `parent`.
    #[Swag.Discardable]
    func create(parent: *Wnd, options: FormLayoutOptions = {}, position: Math.Rectangle = {})->*FormLayoutCtrl
        where result keeps options.labelFont
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = Wnd.create!{FormLayoutCtrl}(parent, null, position)
        result.options         = options
        result.backgroundStyle = .Transparent
        return result
    }

    // Appends a labeled field and returns its row index.
    //
    // `field` and `action` must already be children of this form. The form creates
    // and owns the label and optional help label. The concrete field remains
    // directly available to the caller through the pointer passed here.
    #[Swag.Discardable]
    mtd addField(label: string, field: *Wnd, action: maybe *Wnd = null, help: maybe string = null)->u64
        where ends .children
        where ends .rows
    {
        Swag.assert(field.parent == me, "form field needs the form as its parent")
        Swag.assert(not action or action.parent == me, "form action needs the form as its parent")

        var row = FormLayoutRow{label: Label.create(me, label, flags: .options.labelFlags), field: field, action: action}
        row.label.setTextAlignment(.Left, .Center)
        if .options.labelFont
        {
            row.label.style.setFont(.options.labelFont, .Regular)
        }

        if help
        {
            row.help = Label.create(me, help, flags: .WordWrap | .SecondaryText | .AutoHeight)
            row.help.setTextAlignment(.Left, .Top)
            row.help.style.addStyleSheetColors("label_TextLight $label_TextFaint")
        }

        let result = .rows.count
        .rows.add(#move row)
        .invalidateLayout()
        return result
    }

    // Creates an editable text field, appends its labeled row, and returns the editor.
    //
    // `icon` is displayed inside the editor when it refers to a valid atlas frame.
    mtd addTextField(label: string, text: string = "", placeholder: maybe string = null, help: maybe string = null, icon: Icon = {}, id: maybe WndId = null)->*EditBox
        where result keeps icon.imageList
        where .rows keeps icon.imageList
        where me keeps icon.imageList
        where ends .children
        where ends .rows
        where ends me
    {
        let result = EditBox.create(me, text, id: id)
        result.setPlaceholder(placeholder)
        if icon.isValid()
        {
            result.setIcon(icon)
        }

        discard .addField(label, result, null, help)
        return result
    }

    // Creates a masked password field, appends its labeled row, and returns the editor.
    //
    // `flags` defaults to [[Gui.PasswordEditFlags.RevealButton]]; pass
    // [[Gui.PasswordEditFlags.None]] for a permanently masked field.
    mtd addPasswordField(label: string, placeholder: maybe string = null, help: maybe string = null, icon: Icon = {}, id: maybe WndId = null, flags: PasswordEditFlags = .RevealButton)->*PasswordEdit
        where ends .children
        where ends .rows
    {
        let result = PasswordEdit.create(me, id: id, flags: flags)
        result.setPlaceholder(placeholder)
        if icon.isValid()
        {
            result.setIcon(icon)
        }

        discard .addField(label, result, null, help)
        return result
    }

    // Creates a selection-only field, appends its labeled row, and returns the combo box.
    //
    // The combo box starts empty and without a selection. Fill it with
    // [[Gui.ComboBox.addItem]], then select the entry the form should open on.
    mtd addChoiceField(label: string, help: maybe string = null, id: maybe WndId = null)->*ComboBox
        where ends .children
        where ends .rows
    {
        let result = ComboBox.create(me, id: id)
        discard .addField(label, result, null, help)
        return result
    }

    // Creates an option the reader turns on or off, appends its row, and returns the check box.
    //
    // The wording belongs to the box and the label column is left empty on purpose: an option
    // already says what checking it does, and a name beside it would only say the same thing
    // twice. The box therefore lines up under the fields rather than under their names, which is
    // where the reader is already looking.
    mtd addOptionField(text: string, help: maybe string = null, id: maybe WndId = null)->*CheckButton
        where ends .children
        where ends .rows
    {
        let result = CheckButton.create(me, text, id: id)
        discard .addField("", result, null, help)
        return result
    }

    // Adds the trailing button of the row appended last and returns it.
    //
    // The button shares the height of its field and keeps its preferred width. A row holds a
    // single trailing control, so this cannot follow [[Gui.FormLayoutCtrl.addRowChoice]] on
    // the same row.
    mtd addRowAction(text: string, icon: Icon = {}, id: maybe WndId = null)->*PushButton
        where result keeps icon.imageList
        where .rows keeps icon.imageList
        where me keeps icon.imageList
        where ends .children
    {
        let result = PushButton.create(me, text, {}, id)
        if icon.isValid()
        {
            result.setIcon(icon)
        }

        .attachToLastRow(result)
        return result
    }

    // Adds the trailing selector of the row appended last and returns it.
    //
    // Use it for the unit or qualifier of a value the field itself holds, such as the size
    // unit beside a capacity. A row holds a single trailing control.
    mtd addRowChoice(id: maybe WndId = null)->*ComboBox
        where ends .children
    {
        let result = ComboBox.create(me, id: id)
        .attachToLastRow(result)
        return result
    }

    // Replaces the label of row `index`.
    //
    // The form owns its labels, so this is how a surface says a field name again after a
    // language switch without rebuilding the form and losing what the fields hold.
    mtd setRowLabel(index: u64, label: string)
        where ends any Label.name
    {
        Swag.assert(index < .rows.count, "no such form row")
        .rows[index].label.setText(label)
        .invalidateLayout()
    }

    // Replaces the help text of row `index`, which must already have one.
    mtd setRowHelp(index: u64, help: string)
        where ends any Label.name
    {
        Swag.assert(index < .rows.count, "no such form row")
        let row = ref .rows[index]
        Swag.assert(row.help != null, "this form row carries no help text")
        row.help.setText(help)
        .invalidateLayout()
    }

    // Removes every row and destroys its controls.
    mtd clear()
        where ends .rows
    {
        for ref row in .rows
        {
            row.label.destroy()
            row.field.destroy()
            row.action?.destroy()
            row.help?.destroy()
        }

        .rows.clear()
        .contentHeight = 0
        .invalidateLayout()
    }

    // Arranges every row inside the padded client rectangle.
    mtd computeLayout()
    {
        .contentHeight = .walkRows(.paddedClientRect(), true)
    }
}
