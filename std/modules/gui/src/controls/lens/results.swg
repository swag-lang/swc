#global #[Swag.StrictSafety]
#global public
#global namespace Lens

using Core, Pixel

// Selects which sources answer a query, from the character the query starts with.
//
// The foot of the lens teaches the prefixes its sources answer: `:` a line, `/` the files,
// `>` the commands.
enum Prefix
{
    None       // No prefix: every source answers.
    Line       // `:` — lines and positions of what the window shows.
    File       // `/` — files to open.
    Action     // `>` — the commands of the application, and nothing else.
}

// Returns the character that selects `prefix`, or an empty string for [[Gui.Lens.Prefix.None]].
func prefixText(prefix: Prefix)->string
{
    switch #complete prefix
    {
    case .None:   return ""
    case .Line:   return ":"
    case .File:   return "/"
    case .Action: return ">"
    }
}

// Returns the prefix `query` starts with, and what the reader typed after it.
func splitPrefix(query: string)->struct {prefix: Prefix, rest: string}
{
    if query.count == 0
    {
        return {.None, query}
    }

    let rest = query[1 to]
    switch query[0]
    {
    case ':': return {.Line, rest}
    case '/': return {.File, rest}
    case '>': return {.Action, rest}
    default:  return {.None, query}
    }
}

// One row of the lens: a command, a file, a line, a symbol.
//
// A row is chosen with the keys or the pointer. Choosing it closes the lens, then runs `run`
// when it is set. Otherwise it sends the command to an explicit target or posts it to the owner.
struct Entry
{
    public
    {
        title:    String     // Words of the row; the characters the query matched are highlighted.
        detail:   String     // Faint reading at the end of the row: a line, a path, a reason.
        shortcut: String     // Keys that run the row, drawn as caps at its trailing edge, after the detail.
        about:    String     // What the command is for, faint after the title when the row has room for it.
        lead:     String     // Mono reading leading the row, such as a line number; shown instead of the glyph.
        glyph:    Icon       // Glyph leading the row when it has no lead reading.
        // Paints alternate title content in place of the words and match marks. The title stays
        // searchable, and the callback receives a borrowed painter, the content rectangle and the ink
        // the words would take.
        paint: maybe func||(*Painter, Math.Rectangle, Color)

        // Width of the alternate painted content in logical units; zero measures `title`.
        paintWidth: f32
        monoTitle:  bool                     // Whether the title is code or a measure, set in the fixed-width face.
        monoDetail: bool                     // Whether the detail is a measure, set in the fixed-width face.
        pathDetail: bool                     // Places the detail in the path column, left-aligned and shortened in the middle when needed.
        disabled:   bool                     // Whether the row is shown faint and cannot be chosen.
        critical:   bool                     // Whether the command removes content and uses the theme critical ink while enabled.
        checked:    bool                     // Whether the row is the choice or the setting in force, marked with a check in Arc.
        checkable:  bool                     // Whether the row is a setting or a choice, which `Ctrl Enter` runs keeping the lens open.
        id:         maybe WndId              // Command identifier, borrowed for the life of the row.
        arguments:  Array!{String}           // Owned argument tokens passed to the command.
        #[Swag.View]
        target:     maybe *Wnd               // Window receiving the command, defaulting to the owner of the lens.
        run:        maybe func||()           // Action run when the row is chosen, once the lens has left the screen.
        openMenu:   maybe func||(*const Entry, Math.Point)     // Opens a menu at a point in surface coordinates. Read the row before entering a modal loop.
        bindId:     String                   // Stable identifier for a bindable action supplied by a lens source.
        defaultKey: KeyShortcut              // Default chord of that action, when it has one.
        alternateDefaultKey: KeyShortcut     // Optional second default chord for the same action.
        spans:      Array!{Span}             // Runs of the title the query matched; the lens fills it when a source leaves it empty.
    }

    answered:        bool             // The row was matched as it was added, and `score` and `spans` hold that answer.
    score:           s32              // How well the query answered the title; the lens ranks the rows by it.
    catalogTarget:   String           // Catalog target that runs the command `bindId` names, for a row of a module command.
    signature:       String           // Arguments the command takes, shown after its name in the console.
    declined:        bool             // The owner of the command refuses to run it now, for the reason in `detail`.
    completesOption: bool             // The row names an option of the typed command line, which it completes rather than runs.
    argument:        ArgumentRole     // Part the row plays in the arguments of the typed command line.
}

// What a row stands for among the arguments of the command line typed in the console.
internal enum ArgumentRole
{
    None        // The row is not one of them.
    Offered     // An option the line can still be given; `detail` says what it takes.
    Given       // An option the line gives; `detail` is its value.
    Value       // A value the option being typed can take.
}

impl Entry
{
    // Returns the identifier of the command this row presents, if it has one.
    mtd const commandId()->maybe WndId
    {
        if .id
        {
            return .id
        }

        return .target and not .bindId.isEmpty() ? .bindId.toString() : null
    }
}

// A picture in the strip of a section: a recent document, a page.
//
// Choosing it closes the lens and posts its command or runs its callback.
struct Picture
{
    public
    {
        title:     String             // What the picture shows, said when the pointer rests on it.
        paint:     maybe func||(*Painter, Math.Rectangle)     // Paints the picture into its cell, in local coordinates.
        id:        maybe WndId        // Command sent to the owner of the lens.
        arguments: Array!{String}     // Owned argument tokens passed to the command.
        run:       maybe func||()     // Action run when the picture is chosen, once the lens has left the screen.
    }
}

// A group of rows under one section label.
//
// A group can also hold a strip of pictures after its rows, such as the recent documents of an
// application, ended by a link to where every one of them is, such as "Library →".
//
// An exclusive choice, such as a view, a theme or a language, reads better as one segmented
// control than as a column of rows. The keys reach the control with `↑↓`, move along it with `←→`,
// and `Enter` runs the segment they chose.
struct Section
{
    public
    {
        label:        String              // Words of the section label, written in small spaced capitals.
        count:        u32                 // Number written after the label, as in "In this file · 5"; zero writes none.
        entries:      Array!{Entry}       // Rows of the group, in the order their source gave them.
        pictures:     Array!{Picture}     // Pictures of the strip after the rows, in reading order.
        link:         String              // Words of the link ending the strip; empty for none.
        linkRun:      maybe func||()      // Action run when the link is chosen, once the lens has left the screen.
        inline:       bool                // Whether the rows show side by side as the segments of one row, for an exclusive choice.
        inlineGlyphs: bool                // Whether inline segments with a glyph display it in place of their text. The title still names the choice.
        note:         String              // Faint sentences under the label, wrapped to the lens, such as the arguments a command takes; empty for none.
        reason:       String              // Why the command of a help page cannot run, as its lines show it.
    }

    order:      Array!{u64}     // Rows the lens shows, by index into `entries`, in the order it shows them.
    best:       s32             // Score of the best row shown.
    ranked:     bool            // Whether the lens ranks the rows, as it does the commands of a family.
    invocation: bool            // Whether the rows are command lines, run by name and kept in the history of the lens.
    page:       bool            // Whether the section opens the help page of the typed command: its line, then what it is for.
    table:      bool            // Whether the rows are the arguments of the typed command, set in columns under a rule.
}

impl Section
{
    // Appends a row titled `title` and returns it, to be filled further.
    //
    // The pointer stays valid until the next row is added to this section.
    #[Swag.Discardable]
    mtd addEntry(title: string)->*Entry
        where result from .entries
        where ends .entries
    {
        var text  = String.from(title)
        let entry = ref .entries.emplaceInitSlice(1)[0]
        // A newly initialized row has no title storage to release.
        entry.title = #nodrop #move text
        return entry
    }

    // Appends a row titled `title` that the query answered as `found`, and returns it, to be
    // filled further.
    //
    // `found` is what [[Gui.Lens.match]] answered for the folded query of the results and
    // `title`. A source that matches the title to decide whether to add the row hands that answer
    // over, and the lens ranks and marks the row from it instead of matching the title again. The
    // pointer stays valid until the next row is added to this section.
    #[Swag.Discardable]
    mtd addEntry(title: string, found: #move Match)->*Entry
        where result from .entries
        where ends .entries
    {
        let entry = .addEntry(title)
        entry.answered = true
        if found.matched
        {
            entry.score = Math.max(found.score, 0)
            // addEntry initially leaves the spans empty.
            entry.spans = #nodrop #move found.spans
        }

        return entry
    }

    // Appends a picture to the strip of the section and returns it, to be filled further.
    //
    // The pointer stays valid until the next picture is added to this section.
    #[Swag.Discardable]
    mtd addPicture(title: string)->*Picture
        where ends .pictures.buffer
    {
        var text    = String.from(title)
        let picture = ref .pictures.emplaceInitSlice(1)[0]
        picture.title = #move text
        return picture
    }

    // Ends the strip of pictures with a link: `text`, such as "Library →", runs `run` when chosen.
    mtd setLink(text: string, run: func||())
        where .linkRun keeps run
        where ends .link
    {
        .link    = text
        .linkRun = run
    }

    // Reports whether the section shows anything: a row or a picture.
    mtd const isEmpty()->bool => .entries.isEmpty() and .pictures.isEmpty()
}

// Collects the answers of every source to one query.
//
// The lens builds one for each query, hands it to every source that answers the prefix, then
// shows its sections in the order they were added.
struct Results
{
    public
    {
        readonly
        {
            query:               String     // What the reader typed, without its prefix.
            folded:              Query      // The query folded once, for [[Gui.Lens.match]] against each row.
            prefix:              Prefix     // Prefix the reader typed, or [[Gui.Lens.Prefix.None]].
            sections:            ArrayPtr!{Section}     // Groups of rows, in the order they show.
            collectingShortcuts: bool       // The editor is asking for bindable commands, including choices normally shown only after a query.
            collectingCommands:  bool       // An automation client is discovering commands with arguments.
        }
    }

    internal pending: bool
    internal paging:  ResultPaging
    internal notice:  Notice
}

internal struct Notice
{
    text:    String
    action:  String
    command: String
}

internal struct ResultPaging
{
    offset, size, total: u64
    show: maybe func||(u64)
}

impl Results
{
    // Gives the collected rows a position in a larger result set.
    //
    // `offset` is the index of the first row, `size` is the page capacity, and `total` is
    // the number of matching rows. One provider may supply paging for the collection.
    // On navigation, `show` receives the new page offset to store before the Lens collects
    // rows again. The provider can read that page from its existing results.
    mtd setPaging(offset, size, total: u64, show: func||(u64))
        where .paging.show keeps show
    {
        Swag.assert(size and offset < total and offset % size == 0)
        .paging = {offset, size, total, show}
    }

    // Shows a caution between the query and its results. The separate button runs the
    // named command through [[Gui.Lens.View.runCommand]] without changing the chosen result.
    // The notice belongs to this query. The next collection starts without one.
    mtd setNotice(text, action, command: string)
        where ends .notice
    {
        .notice = {text, action, command}
    }

    // Marks the current answer as incomplete, so an empty list does not report that nothing matches.
    //
    // A provider with work still running calls this while collecting results. When the work
    // finishes, call [[Gui.Lens.View.refresh]] to collect the new answer.
    mtd markPending()
    {
        .pending = true
    }

    // Appends a section labelled `label` and returns it, to be filled with rows.
    //
    // The pointer stays valid until its section is removed or these results are reset or released.
    // `count` is written after the label when it is nonzero.
    #[Swag.Discardable]
    mtd addSection(label: string, count: u32 = 0)->*Section
        where ends .sections.buffer
    {
        let section = .sections.allocate()
        section.label = label
        section.count = count
        .sections.add(section)
        return section
    }

    // Returns the number of rows of every section.
    mtd const entryCount()->u64
    {
        var result = 0_u64
        for section in .sections
        {
            result += section!.entries.count
        }

        return result
    }

    // Removes the first `count` sections, which those added after them replace.
    internal mtd dropSections(count: u64)
        where ends .sections
        where drops Section
    {
        for _ in count
        {
            .sections.deleteAt(0)
        }
    }

    internal mtd reset(query: string, prefix: Prefix, collectingShortcuts = false, collectingCommands = false)
        where ends .query
        where ends .folded
        where ends .paging
        where ends .notice
        where ends .sections
        where drops Section
    {
        var folded           = Query.create(query)
        .query               = query
        .folded              = #move folded
        .prefix              = prefix
        .collectingShortcuts = collectingShortcuts
        .collectingCommands  = collectingCommands
        .pending             = false
        .paging              = {}
        .notice              = {}
        .sections.clear()
    }
}

// A source of rows: answers the query `results` holds by adding sections to it.
alias Provider = func||(*Results)
