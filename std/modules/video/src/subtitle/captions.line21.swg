//! Format: Line 21 captions, ANSI/CTA-608-E.
//! Supported: The four caption channels in their pop-on, roll-up and paint-on styles, with the special and extended characters.
//! Not supported: The text channels, extended data services, colors, and the place of the text on screen.
//! Role: This file decodes the byte pairs of one field into the cues of its two channels.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core

const LineRows    = 15_u32
const LineColumns = 32_u32

// How a channel puts text on screen.
private enum LineMode
{
    None        // No style was stated yet, or the text channel took over.
    PopOn       // Text waits on a hidden screen until it replaces the visible one.
    RollUp      // Text enters at the bottom of a window that scrolls.
    PaintOn     // Text goes straight to the visible screen.
}

// The characters of a screen, zero where there is none.
private struct LineScreen
{
    cells: [LineRows, LineColumns] rune
}

// One of the two caption channels of a field.
private struct LineChannel
{
    mode:    LineMode
    screens: [2] LineScreen
    visible: u32     // Which screen is shown.
    row:     u32 = LineRows - 1
    column:  u32
    depth:   u32     // Rows of the roll-up window.
    cues:    CaptionCues
}

// Decodes one field of line 21.
struct LineDecoder
{
    channels: [2] LineChannel
    current:  u32      // The channel that takes the characters.
    last:     u32      // The control pair just read, which comes twice.
    isData:   bool     // The characters belong to extended data services.
}

// The characters that take the place of an ASCII one.
private func basicCharacter(code: u8)->rune
{
    switch code
    {
    case 0x2A: return '\u00E1'
    case 0x5C: return '\u00E9'
    case 0x5E: return '\u00ED'
    case 0x5F: return '\u00F3'
    case 0x60: return '\u00FA'
    case 0x7B: return '\u00E7'
    case 0x7C: return '\u00F7'
    case 0x7D: return '\u00D1'
    case 0x7E: return '\u00F1'
    case 0x7F: return '\u2588'
    default:   return cast(rune, code)
    }
}

// Codes 0x30 to 0x3F after 0x11. The tenth one is a transparent space.
private const SpecialCharacters: [16] rune = [
    '\u00AE', '\u00B0', '\u00BD', '\u00BF', '\u2122', '\u00A2', '\u00A3', '\u266A',
    '\u00E0', ' ', '\u00E8', '\u00E2', '\u00EA', '\u00EE', '\u00F4', '\u00FB']

// Codes 0x20 to 0x3F after 0x12, then after 0x13.
private const ExtendedCharacters: [64] rune = [
    '\u00C1', '\u00C9', '\u00D3', '\u00DA', '\u00DC', '\u00FC', '\u2018', '\u00A1',
    '*', '\'', '\u2014', '\u00A9', '\u2120', '\u2022', '\u201C', '\u201D',
    '\u00C0', '\u00C2', '\u00C7', '\u00C8', '\u00CA', '\u00CB', '\u00EB', '\u00CE',
    '\u00CF', '\u00EF', '\u00D4', '\u00D9', '\u00F9', '\u00DB', '\u00AB', '\u00BB',
    '\u00C3', '\u00E3', '\u00CD', '\u00CC', '\u00EC', '\u00D2', '\u00F2', '\u00D5',
    '\u00F5', '{', '}', '\\', '^', '_', '|', '~',
    '\u00C4', '\u00E4', '\u00D6', '\u00F6', '\u00DF', '\u00A5', '\u00A4', '\u00A6',
    '\u00C5', '\u00E5', '\u00D8', '\u00F8', '\u250C', '\u2510', '\u2514', '\u2518']

// The first of the two rows each preamble code names, from zero.
private const PreambleRows: [8] u32 = [10, 0, 2, 11, 13, 4, 6, 8]

impl LineChannel
{
    private mtd screen(isVisible: bool)->*LineScreen => ref .screens[isVisible ? .visible : 1 - .visible]

    // The rows of the visible screen, from the top.
    private mtd const text()->String
    {
        var result: #returntype
        var line:   String
        for row in LineRows
        {
            line.clear()
            for column in LineColumns
            {
                let character = .screens[.visible].cells[row, column]
                line.append(character ? character : ' '_rune)
            }

            addCaptionLine(ref result, line.toString())
        }

        return result
    }

    private mtd cut(time: f64)
    {
        if .cues.isShown
        {
            .cues.cut(time, .text().toString())
        }
    }

    // Goes on with what is left on screen after a change.
    private mtd restart(time: f64)
    {
        if not .text().isEmpty()
        {
            .cues.touch(time)
        }
    }

    mtd write(time: f64, character: rune)
    {
        if .mode == .None
        {
            return
        }

        let isVisible = .mode != .PopOn
        .screen(isVisible).cells[.row, .column] = character
        .column = Math.min(.column + 1, LineColumns - 1)
        if isVisible and character != ' '
        {
            .cues.touch(time)
        }
    }

    mtd erasePrevious()
    {
        if .mode != .None and .column
        {
            .column -= 1
            .screen(.mode != .PopOn).cells[.row, .column] = 0
        }
    }

    private mtd clear(time: f64, isVisible: bool)
    {
        if isVisible
        {
            .cut(time)
        }

        deref .screen(isVisible) = {}
    }

    private mtd startRollUp(time: f64, depth: u32)
    {
        if .mode != .RollUp
        {
            .clear(time, true)
            .clear(time, false)
            .mode   = .RollUp
            .row    = LineRows - 1
            .column = 0
        }

        .depth = depth
        .row   = Math.max(.row, depth - 1)
    }

    // Moves the window up one row, and leaves out what goes past its top.
    private mtd scroll(time: f64)
    {
        .column = 0
        if .mode != .RollUp
        {
            return
        }

        .cut(time)
        let screen = .screen(true)
        for row in LineRows
        {
            let inside = row + .depth > .row and row < .row
            for column in LineColumns
            {
                screen.cells[row, column] = inside ? screen.cells[row + 1, column] : 0
            }
        }

        .restart(time)
    }

    // Moves the cursor, and the roll-up window with it.
    mtd place(row, column: u32)
    {
        .column = column
        if .mode != .RollUp
        {
            .row = row
            return
        }

        let base = Math.max(row, .depth - 1)
        if base == .row
        {
            return
        }

        let screen   = .screen(true)
        let previous = deref screen
        deref screen = {}
        for step in Math.min(.depth, .row + 1)
        {
            for cell in LineColumns
            {
                screen.cells[base - step, cell] = previous.cells[.row - step, cell]
            }
        }

        .row = base
    }

    mtd moveRight(count: u32) { .column = Math.min(.column + count, LineColumns - 1) }

    // Takes a miscellaneous control code, whose second byte is `code`.
    mtd control(time: f64, code: u8)
    {
        switch code
        {
        case 0x20:
            .mode = .PopOn

        case 0x21:
            .erasePrevious()

        case 0x24:
            if .mode != .None
            {
                let screen = .screen(.mode != .PopOn)
                for column in .column until LineColumns
                {
                    screen.cells[.row, column] = 0
                }
            }

        case 0x25, 0x26, 0x27:
            .startRollUp(time, cast(u32, code) - 0x23)

        case 0x29:
            .cut(time)
            .restart(time)
            .mode = .PaintOn

        case 0x2A, 0x2B:
            .mode = .None

        case 0x2C:
            .clear(time, true)

        case 0x2D:
            .scroll(time)

        case 0x2E:
            .clear(time, false)

        case 0x2F:
            .cut(time)
            .mode    = .PopOn
            .visible = 1 - .visible
            .restart(time)

        default:
            break
        }
    }

    mtd finish(end: f64)
        where ends .cues
    {
        .cut(end)
    }
}

impl LineDecoder
{
    // Takes the two bytes of a frame, each with its parity bit.
    mtd accept(time: f64, first, second: u8)
        where ends me
    {
        if not isOdd(first)
        {
            .last = 0
            return
        }

        let code  = first & 0x7F
        let value = isOdd(second) ? second & 0x7F : 0
        if code >= 0x10 and code < 0x20
        {
            // Control pairs come twice in a row, and count once.
            let pair = Math.make16(code, value)
            .isData = false
            if pair == .last
            {
                .last = 0
                return
            }

            .last = pair
            .control(time, code, value)
            return
        }

        .last = 0
        if code and code < 0x10
        {
            .isData = true
            return
        }

        if not .isData
        {
            .write(time, code)
            .write(time, value)
        }
    }

    private func isOdd(value: u8)->bool => (Math.countOnes(value) & 1) != 0

    private mtd write(time: f64, code: u8)
    {
        if code >= 0x20
        {
            .channels[.current].write(time, basicCharacter(code))
        }
    }

    private mtd control(time: f64, first, second: u8)
    {
        .current = (first >> 3) & 1
        let channel = ref .channels[.current]
        let code    = first & 0x17
        if second >= 0x40
        {
            let rows   = PreambleRows[first & 7]
            let row    = code == 0x10 ? rows : rows + ((second >> 5) & 1)
            let indent = second & 0x10 ? ((second >> 1) & 7) * 4 : 0
            channel.place(row, indent)
            return
        }

        switch code
        {
        // A change of style takes the place of a space.
        case 0x11 where second >= 0x20 and second < 0x30:
            channel.write(time, ' ')

        case 0x11 where second >= 0x30:
            channel.write(time, SpecialCharacters[second - 0x30])

        // A plain character comes first, for the decoders that do not know these.
        case 0x12, 0x13 where second >= 0x20:
            channel.erasePrevious()
            channel.write(time, ExtendedCharacters[(cast(u32, code) - 0x12) * 32 + second - 0x20])

        case 0x14, 0x15 where second >= 0x20 and second < 0x30:
            channel.control(time, second)

        case 0x17 where second > 0x20 and second < 0x24:
            channel.moveRight(cast(u32, second) - 0x20)

        default:
            break
        }
    }
}
