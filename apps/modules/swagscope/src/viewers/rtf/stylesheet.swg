#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Rtf

using Core

private struct StyleEntry
{
    name:    String
    based:   u32 = Swag.U32.Max
    outline: s32 = -1
}

// The paragraph styles that a document names. RTF repeats the formatting of a style in every paragraph that uses it, and
// Writer trusts those direct values alone, so a style only tells what a paragraph is.
struct StyleSheet
{
    private entries: HashTable!{u32, StyleEntry}
    end:             u64
    limited:         bool
}

impl StyleSheet
{
    func parse(source: [..] const u8, start, parentDepth: u64, page: u32)->StyleSheet fail
    {
        var result:  #returntype
        var scan   = Scanner.create(source, start, parentDepth)
        var token:   Token
        var decoder: Decoder
        var entry:   StyleEntry
        var id     = 0_u32
        var styled = true     // Whether the entry is a paragraph style.
        while try scan.next(ref token)
        {
            // Groups nested in an entry hold shortcuts and other data that say nothing of the paragraph.
            if scan.depth > 1
            {
                continue
            }

            switch #complete token.kind
            {
            case .Open:
                entry  = {}
                id     = 0
                styled = true

            case .Close:
                if scan.depth or not styled
                {
                    continue
                }

                entry.name.trim()
                if Utf8.endsWith(entry.name, ";")
                {
                    entry.name.removeBack(1)
                }

                if result.entries.count >= 4096
                {
                    result.limited = true
                    continue
                }

                result.entries.add(id, entry)

            case .Bytes:
                if entry.name.count < 256
                {
                    decoder.append(ref entry.name, token.bytes, page)
                }

            case .Control:
                let control = token.control
                switch control.word
                {
                case "s":
                    id = cast(u32, Math.max(control.number, 0))

                case "cs", "ds", "ts", "tsrowd":
                    styled = false

                case "sbasedon":
                    entry.based = cast(u32, Math.max(control.number, 0))

                case "outlinelevel":
                    entry.outline = control.number

                case "u":
                    entry.name.append(cast(rune, cast(u32, control.number & 0xFFFF)))
                    scan.skipFallback(1)
                }
            }
        }

        result.end = scan.at
        return result
    }

    mtd const contains(id: u32)->bool => .entries.tryFind(id) != null

    // The heading level of a paragraph style, from 1, or 0: its outline level, else the built-in name of the style, else
    // what the style it is based on says.
    mtd const heading(id: u32)->u32
    {
        var current = id
        for _ in 16
        {
            let found = .entries.tryFind(current)
            if not found
            {
                return 0
            }

            let entry = ref found.value
            if entry.outline >= 0
            {
                return entry.outline < 9 ? cast(u32, entry.outline) + 1 : 0
            }

            let name = entry.name.toString()
            if name.count == 9 and
               Utf8.compare(name[0 until 8], "heading ", .Latin1NoCase) == 0 and
               name[8] >= '1'_u8 and
               name[8] <= '9'_u8
            {
                return cast(u32, name[8] - '0'_u8)
            }

            if entry.based == current
            {
                return 0
            }

            current = entry.based
        }

        return 0
    }
}
