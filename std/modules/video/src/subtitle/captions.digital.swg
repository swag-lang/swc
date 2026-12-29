//! Format: Digital television captions, ANSI/CTA-708-E.
//! Supported: Every service of the caption channel, its eight windows, and the text of the G0, G1, and G2 sets.
//! Not supported: Colors, fonts, the place of windows on screen, scrolling in another direction than up, and delays.
//! Role: This file assembles caption packets and decodes their services into cues.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core

private const MaxPacketSize    = 128_u32
private const ServiceCount     = 63_u32
private const WindowCount      = 8_u32
private const MaxWindowRows    = 16_u64
private const MaxWindowColumns = 64_u64

private struct CaptionWindow
{
    isDefined: bool
    isVisible: bool
    anchor:    u32     // Where it stands from the top, in the order of the screen.
    rows:      Array!{String}     // As many as the window has.
    row:       u64
    column:    u64
}

// One caption service of the channel.
private struct CaptionService
{
    number:  u32
    windows: [WindowCount] CaptionWindow
    current: u32
    cues:    CaptionCues
}

// Assembles the packets of the caption channel and decodes their services.
struct ServiceDecoder
{
    packet:   [MaxPacketSize] u8
    size:     u32     // Size of the packet in progress, or zero outside of one.
    count:    u32
    services: Array!{CaptionService}     // In order of appearance.
}

// The characters of the G2 set that this file knows, and zero for the others.
private func extendedCharacter(code: u8)->rune
{
    switch code
    {
    case 0x20, 0x21: return ' '
    case 0x25:       return '\u2026'
    case 0x2A:       return '\u0160'
    case 0x2C:       return '\u0152'
    case 0x30:       return '\u2588'
    case 0x31:       return '\u2018'
    case 0x32:       return '\u2019'
    case 0x33:       return '\u201C'
    case 0x34:       return '\u201D'
    case 0x35:       return '\u2022'
    case 0x39:       return '\u2122'
    case 0x3A:       return '\u0161'
    case 0x3C:       return '\u0153'
    case 0x3D:       return '\u2120'
    case 0x3F:       return '\u0178'
    case 0x76:       return '\u215B'
    case 0x77:       return '\u215C'
    case 0x78:       return '\u215D'
    case 0x79:       return '\u215E'
    case 0x7A:       return '\u2502'
    case 0x7B:       return '\u2510'
    case 0x7C:       return '\u2514'
    case 0x7D:       return '\u2500'
    case 0x7E:       return '\u2518'
    case 0x7F:       return '\u250C'
    default:         return 0
    }
}

// Returns the bytes a command takes after its code.
private func commandParameters(code: u8)->u64
{
    switch code
    {
    case 0x11 to 0x17: return 1
    case 0x18 to 0x1F: return 2
    case 0x88 to 0x8D: return 1
    case 0x90, 0x92:   return 2
    case 0x91:         return 3
    case 0x97:         return 4
    case 0x98 to 0x9F: return 6
    default:           return 0
    }
}

// Returns the bytes a code of the extended sets takes after itself.
private func extendedParameters(bytes: [..] const u8)->u64
{
    let code = bytes[0]
    if code < 0x20
    {
        return code >> 3
    }

    if code < 0x80 or code >= 0xA0
    {
        return 0
    }

    // The longest ones state their size.
    return code < 0x88 ? 4 : code < 0x90 ? 5 : bytes.count > 1 ? 1 + cast(u64, bytes[1] & 0x3F) : 1
}

impl CaptionWindow
{
    mtd clear()
    {
        for ref row in .rows
        {
            row.clear()
        }

        .row    = 0
        .column = 0
    }

    mtd write(character: rune)
    {
        if .row >= .rows.count or .column >= MaxWindowColumns
        {
            return
        }

        // The pen can go back over a row, or leave a gap in it.
        var runes: Array!{rune}
        for value in .rows[.row]
        {
            runes.add(value)
        }

        while runes.count <= .column
        {
            runes.add(' ')
        }

        runes[.column] = character
        .column        += 1
        .rows[.row].clear()
        for value in runes
        {
            .rows[.row].append(value)
        }
    }

    mtd erasePrevious()
    {
        if .column and .row < .rows.count
        {
            .column -= 1
            .write(' ')
            .column -= 1
        }
    }

    mtd const setText(text: *String)
    {
        for ref row in .rows
        {
            addCaptionLine(text, row.toString())
        }
    }
}

impl CaptionService
{
    private mtd const text()->String
    {
        var result: #returntype
        var order:  Array!{struct { anchor, index: u32 }}
        for ref window, index in .windows where window.isDefined and window.isVisible
        {
            order.add({window.anchor, cast(u32, index)})
        }

        order.sort(func(a, b)->s32 { return a.anchor != b.anchor ? a.anchor <=> b.anchor : a.index <=> b.index })
        for entry in order
        {
            .windows[entry.index].setText(ref result)
        }

        return result
    }

    private mtd cut(time: f64)
        where ends .cues
    {
        if .cues.isShown
        {
            .cues.cut(time, .text().toString())
        }
    }

    private mtd restart(time: f64)
    {
        if not .text().isEmpty()
        {
            .cues.touch(time)
        }
    }

    private mtd write(time: f64, character: rune)
    {
        let window = ref .windows[.current]
        if not window.isDefined or not character
        {
            return
        }

        window.write(character)
        if window.isVisible and character != ' '
        {
            .cues.touch(time)
        }
    }

    private mtd startLine(time: f64)
    {
        var window = ref .windows[.current]
        if not window.isDefined
        {
            return
        }

        window.column = 0
        if window.row + 1 < window.rows.count
        {
            window.row += 1
            return
        }

        if window.isVisible
        {
            .cut(time)
        }

        window = ref .windows[.current]
        window.rows.removeAtOrdered(0)
        window.rows.add({})
        if window.isVisible
        {
            .restart(time)
        }
    }

    // Applies `change` to the windows that `selected` has a bit for.
    private mtd changeWindows(time: f64, code, selected: u8)
    {
        .cut(time)
        for ref window, index in .windows where window.isDefined and selected & (1_u32 << cast(u32, index))
        {
            switch code
            {
            case 0x88: window.clear()
            case 0x89: window.isVisible = true
            case 0x8A: window.isVisible = false
            case 0x8B: window.isVisible = not window.isVisible
            default:   deref window = {}
            }
        }

        .restart(time)
    }

    private mtd define(time: f64, index: u32, fields: [..] const u8)
    {
        var window    = ref .windows[index]
        let isVisible = (fields[0] & 0x20) != 0
        let rows      = Math.min(cast(u64, fields[3] & 15) + 1, MaxWindowRows)
        .current = index
        if window.isDefined and window.isVisible != isVisible or rows < window.rows.count
        {
            .cut(time)
        }

        window = ref .windows[index]
        if not window.isDefined
        {
            deref window = {isDefined: true}
        }

        // The vertical place counts percents, or the 75 lines of the safe area.
        let vertical = cast(u32, fields[1] & 0x7F)
        window.isVisible = isVisible
        window.anchor    = fields[1] & 0x80 ? vertical * 3 : vertical * 4
        window.rows.resize(rows)
        window.row = Math.min(window.row, rows - 1)
        .restart(time)
    }

    private mtd command(time: f64, code: u8, parameters: [..] const u8)
    {
        let window = ref .windows[.current]
        switch code
        {
        case 0x08:
            window.erasePrevious()

        case 0x0C:
            .changeWindows(time, 0x88, cast(u8, 1_u32 << .current))

        case 0x0D:
            .startLine(time)

        case 0x0E:
            if window.isDefined
            {
                window.rows[window.row].clear()
                window.column = 0
            }

        case 0x80 to 0x87:
            .current = code & 7

        case 0x88 to 0x8C:
            .changeWindows(time, code, parameters[0])

        case 0x8F:
            .changeWindows(time, 0x8C, 0xFF)

        case 0x92:
            if window.isDefined
            {
                window.row    = Math.min(cast(u64, parameters[0] & 15), window.rows.count - 1)
                window.column = parameters[1] & 0x3F
            }

        case 0x98 to 0x9F:
            .define(time, code & 7, parameters)

        default:
            break
        }
    }

    // Takes one block of the service. A command never spans two of them.
    mtd accept(time: f64, block: [..] const u8)
        where ends me
        where me apart from block
    {
        const Extension = 0x10_u8
        var at = 0_u64
        while at < block.count
        {
            let code = block[at]
            at += 1
            if code == Extension
            {
                if at == block.count
                {
                    return
                }

                .write(time, extendedCharacter(block[at]))
                at += 1 + extendedParameters(block[at until block.count])
                continue
            }

            if (code & 0x7F) >= 0x20
            {
                .write(time, code == 0x7F ? '\u266A' : cast(rune, code))
                continue
            }

            let size = commandParameters(code)
            if size > block.count - at
            {
                return
            }

            .command(time, code, block[at until at + size])
            at += size
        }
    }

    mtd finish(end: f64) { .cut(end) }
}

impl ServiceDecoder
{
    mtd startPacket(time: f64, first, second: u8)
        where ends .services
    {
        // The low bits of the header count pairs, and zero stands for the largest packet.
        let pairs = cast(u32, first & 0x3F)
        .size  = pairs ? pairs * 2 : MaxPacketSize
        .count = 0
        .addToPacket(time, first, second)
    }

    mtd addToPacket(time: f64, first, second: u8)
        where ends .services
    {
        if not .size
        {
            return
        }

        .packet[.count]     = first
        .packet[.count + 1] = second
        .count += 2
        if .count == .size
        {
            .readPacket(time)
            .size = 0
        }
    }

    private mtd service(number: u32)->*CaptionService
        where ends .services
        where result from .services
    {
        for ref service in .services where service.number == number
        {
            return service
        }

        .services.add({number: number})
        return .services.backPtr()
    }

    private mtd readPacket(time: f64)
    {
        // The services change while a block of the packet is read.
        let packet = .packet
        let bytes: [..] const u8 = packet
        let end    = cast(u64, .size)
        var at     = 1_u64
        while at < end
        {
            var number = cast(u32, bytes[at] >> 5)
            let size   = cast(u64, bytes[at] & 31)
            at += 1
            if number == 7 and size and at < end
            {
                number = bytes[at] & 0x3F
                at     += 1
            }

            // A block of no service fills the rest of the packet.
            if not number or size > end - at
            {
                return
            }

            if size
            {
                .service(number).accept(time, bytes[at until at + size])
            }

            at += size
        }
    }

    mtd finish(end: f64)
        where ends .services
    {
        for ref service in .services
        {
            service.finish(end)
        }

        .services.sort(func(a, b) => a.number <=> b.number)
    }
}
