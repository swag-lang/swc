#global internal
#global namespace Viewers.Table

using Core, Gui

// One presentation choice in force, named on a chip whose press lifts it.
struct ViewStripEntry
{
    label:     String
    toolTip:   String
    command:   string = ""
    arguments: Array!{String}
}

// The chips naming what hides or orders the rows on top of the sorted heading: the filters, the
// further sort keys and the hidden columns. Without any of them the strip takes no room.
struct ViewStrip
{
    using wnd: Wnd

    chips:   ArrayPtr!{ExplorerChip}
    entries: Array!{ViewStripEntry}
}

impl ViewStrip
{
    private const ChipGap     = 6.0
    private const LineGap     = 6.0
    private const TableMargin = 12.0     // Air between the last chip and the headings.

    func create(parent: *Wnd)->*ViewStrip
        where ends parent.children
    {
        with let result = Wnd.create!{ViewStrip}(parent, "scope.table.strip")
        {
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
            .hide()
        }

        return result
    }

    // Shows one chip for each of `entries`, whose commands go to the table.
    mtd setEntries(entries: #move Array!{ViewStripEntry})
    {
        .entries = #move entries
        for index in .chips.count until .entries.count
        {
            let chip = ExplorerChip.create(me)
            chip.sigCleared += func|strip = me, index|(_) { strip.lift(index) }
            .chips.add(chip)
        }

        for chip, index in .chips where chip
        {
            chip.show(index < .entries.count)
            if index < .entries.count
            {
                chip.setLabel(.entries[index].label)
                chip.toolTip = .entries[index].toolTip
            }
        }

        .show(not .entries.isEmpty())
    }

    // Breaks the chips into as many lines as `width` needs, so that every one of them is visible,
    // and takes the height of those lines.
    mtd fit(width: f32)
    {
        var x, y: f32
        for index in .entries.count
        {
            let chip   = unwrap .chips[index]
            let wanted = chip.widthFor(width)
            if x > 0 and x + wanted > width
            {
                x = 0
                y += ExplorerChip.Height + LineGap
            }

            chip.place(x, y, wanted)
            x += wanted + ChipGap
        }

        .position.height = y + ExplorerChip.Height + TableMargin
    }

    // The command can replace the entries, so it runs with its own arguments.
    private mtd lift(index: u64)
    {
        if index >= .entries.count
        {
            return
        }

        let entry     = .entries[index]
        let arguments = CommandLine.argumentViews(entry.arguments.toSlice())
        .sendCommandEvent(entry.command, arguments.toSlice())
    }
}
