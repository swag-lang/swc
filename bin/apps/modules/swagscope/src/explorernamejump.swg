#global internal

using Core, Gui

// The start of a name typed over the listing. Letters typed close together make one word; a pause
// starts another.
struct ExplorerNameJump
{
    const PauseMicroseconds = 1_000_000_u64

    text:    String
    typedAt: u64     // When the last letter came, in monotonic microseconds.
}

struct JumpToNameOptions
{
    #[CommandLine.ArgParams(help: "Start of the name of a file or folder.")]
    name: String
}

impl ExplorerNameJump
{
    mtd const isLive(now: u64)->bool => not .text.isEmpty() and now < .typedAt + PauseMicroseconds

    // Reports whether the word is `character` repeated, which steps through the names it starts.
    mtd const repeats(character: string)->bool
    {
        for var at = 0_u64; at < .text.count; at += character.count
        {
            if not Utf8.startsWith(.text.toString()[at to], character)
            {
                return false
            }
        }

        return true
    }
}

impl Explorer
{
    // Returns the first row at or after `start` whose name begins with `prefix`, ignoring case,
    // going back to the first row past the last one.
    mtd const rowOfName(prefix: string, start = 0_u64)->u64
    {
        for step in .shown.count
        {
            let row = (start + step) % .shown.count
            if Utf8.startsWith(.entries[.shown[row]].name, prefix, .UnicodeNoCase)
            {
                return row
            }
        }

        return Swag.U64.Max
    }

    // Chooses the first item whose name begins with `prefix`. Returns whether there is one.
    #[Swag.Discardable]
    mtd jumpToName(prefix: string)->bool
    {
        let row = prefix.count ? .rowOfName(prefix) : Swag.U64.Max
        .revealRow(row)
        return row != Swag.U64.Max
    }

    // Adds `character` to the word being typed and goes to the name it starts. A letter no name
    // continues with is left out, so the choice stays on the last match; the same letter typed
    // again steps to the next name.
    mtd typeName(character: rune, now: u64)
    {
        let jump = ref .jump
        var letter: String
        letter += character
        if not jump.isLive(now)
        {
            jump.text.clear()
        }

        jump.typedAt = now
        var word = jump.text
        word += letter
        if .jumpToName(word)
        {
            jump.text = word
            return
        }

        if jump.text.isEmpty() or not jump.repeats(letter)
        {
            return
        }

        for index, row in .shown where index == .selected
        {
            .revealRow(.rowOfName(letter, row + 1))
            return
        }
    }
}

// Builds the command that goes to an item of `explorer` by the start of its name.
func explorerJumpCommand(explorer: *Explorer)->Commands.Binding
{
    return {spec: {name: ViewerCommands.JumpToName, title: appStrings().explore_JumpToName,
                   description: appStrings().help_JumpToName,
                   argumentHelp: "Use --name with the start of a file or folder name.",
                   argumentType: JumpToNameOptions},
            disabled: not explorer.listingMatchesRequest or explorer.treeMode or explorer.showingPlaces(),
            invoke: func|explorer|(_, arguments, _) fail
            {
                var options: JumpToNameOptions
                discard try CommandLine.parse(ref options, arguments)
                if options.name.isEmpty()
                {
                    fail Errors.BadParameterError{"Jumping needs the start of a name"}
                }

                if not explorer.jumpToName(options.name)
                {
                    fail Errors.BadParameterError{"No item has a name that starts with this text"}
                }
            }}
}
