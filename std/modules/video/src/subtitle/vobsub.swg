//! Format: Subpicture units of DVD video.
//! Supported: Two-field run-length pictures, the palette and dimensions of a VobSub index, display times, and forced units.
//! Not supported: Color and contrast changes during a display, which keep their first state, and the 8-bit units of HD DVD.
//! Role: This file decodes the self-contained units of one track.
//
#global #[Swag.StrictSafety]
#global internal
#global namespace Subtitle

using Core, Core.Errors, Pixel

private const CommandForcedStart = 0x00_u8
private const CommandStart       = 0x01_u8
private const CommandStop        = 0x02_u8
private const CommandColors      = 0x03_u8
private const CommandContrast    = 0x04_u8
private const CommandArea        = 0x05_u8
private const CommandFields      = 0x06_u8
private const CommandEnd         = 0xFF_u8

// A control sequence states its delay in units of 1024 ticks of the 90 kHz clock.
private const DelayUnitSeconds = 1024.0 / 90_000.0

// Dimensions of the canvas when the index does not state them.
private const DefaultWidth  = 720_u32
private const DefaultHeight = 576_u32
private const MaxDimension  = 4096_u32

// The state the control sequences of a unit set up for its display.
private struct Control
{
    isShown:     bool
    isForced:    bool
    startDelay:  f64
    stopDelay:   f64
    colors:      [4] u8     // Palette entry of each pixel value.
    contrast:    [4] u8     // Opacity of each pixel value, from 0 to 15.
    left:        u32
    right:       u32
    top:         u32
    bottom:      u32
    hasArea:     bool
    fieldOffset: [2] u64
    hasFields:   bool
}

// What each pixel value looks like without a palette: discs keep the letters in the second value, their
// outline in the third, and what smooths them in the last.
private const PlainColors: [4] u32 = [0x000000, 0xFFFFFF, 0x000000, 0x808080]

struct VobSubDecoder
{
    width  = DefaultWidth
    height = DefaultHeight
    palette:    [16] u32     // Red, green, and blue, from the highest byte.
    hasPalette: bool
    control:    Control
    unit:       Array!{u8}
}

private func word(bytes: [..] const u8, offset: u64)->u64 => Math.make16(bytes[offset], bytes[offset + 1])

// Reads the control sequences of a unit up to the one that ends its display.
private func readControl(unit: [..] const u8)->Control fail
{
    if unit.count < 4
    {
        fail InvalidFormatError{"DVD subtitle unit is truncated"}
    }

    var result: #returntype
    let size     = Math.min(word(unit, 0), unit.count)
    var sequence = word(unit, 2)
    while true
    {
        if sequence < 4 or sequence > size or size - sequence < 4
        {
            fail InvalidFormatError{"DVD subtitle unit has no control sequence"}
        }

        let delay  = cast(f64, word(unit, sequence)) * DelayUnitSeconds
        let next   = word(unit, sequence + 2)
        let isLate = result.isShown
        var at     = sequence + 4
        while at < size
        {
            let command = unit[at]
            at += 1
            if command == CommandEnd
            {
                break
            }

            var length: u64
            switch command
            {
            case CommandForcedStart, CommandStart, CommandStop: length = 0
            case CommandColors, CommandContrast: length = 2
            case CommandArea:   length = 6
            case CommandFields: length = 4

            // The commands of HD DVD and of changes during the display state their own size.
            default: length = size - at < 2 ? size : Math.max(word(unit, at), 2_u64)
            }

            if length > size - at
            {
                fail InvalidFormatError{"DVD subtitle control sequence is truncated"}
            }

            let value = unit[at until at + length]
            at += length
            switch command
            {
            case CommandForcedStart, CommandStart where not isLate:
                result.isShown    = true
                result.isForced   = command == CommandForcedStart
                result.startDelay = delay

            case CommandStop where result.isShown:
                result.stopDelay = delay
                return result

            // The highest nibble belongs to the highest pixel value.
            case CommandColors where not isLate:
                result.colors = [value[1] & 15, value[1] >> 4, value[0] & 15, value[0] >> 4]

            case CommandContrast where not isLate:
                result.contrast = [value[1] & 15, value[1] >> 4, value[0] & 15, value[0] >> 4]

            case CommandArea where not isLate:
                result.left    = (cast(u32, value[0]) << 4) | (value[1] >> 4)
                result.right   = ((cast(u32, value[1]) & 15) << 8) | value[2]
                result.top     = (cast(u32, value[3]) << 4) | (value[4] >> 4)
                result.bottom  = ((cast(u32, value[4]) & 15) << 8) | value[5]
                result.hasArea = true

            case CommandFields where not isLate:
                result.fieldOffset = [word(value, 0), word(value, 2)]
                result.hasFields   = true
            }
        }

        // The last sequence points to itself.
        if next <= sequence
        {
            return result
        }

        sequence = next
    }
}

// Returns whether a unit has all the bytes it announces.
func isWholeUnit(unit: [..] const u8)->bool => unit.count >= 2 and unit.count >= word(unit, 0)

// Reads what a unit states without decoding its pixels. Every unit stands alone, and one cut into
// several packets counts from its last one.
func summarizeVobSub(payload: [..] const u8)->PacketSummary
{
    if not isWholeUnit(payload)
    {
        return {}
    }

    let control = catch readControl(payload) orelse {}
    let isShown = control.isShown and control.hasArea and control.hasFields
    return {
        beginsSet: true,
        isShown: isShown,
        isRestart: true,
        isForced: control.isForced,
        delay: control.startDelay,
        duration: Math.max(control.stopDelay - control.startDelay, 0)}
}

impl VobSubDecoder
{
    // Takes the dimensions and the palette from the text of a VobSub index.
    mtd configure(setup: [..] const u8)
    {
        let text = Text.decode(setup, .Utf8)
        for line in Tokenize.split(text.toString(), '\n'_u8)
        {
            let content = Latin1.trim(line)
            if Utf8.startsWith(content, "size:")
            {
                .readSize(content[5 until content.count])
            }
            else if Utf8.startsWith(content, "palette:")
            {
                .readPalette(content[8 until content.count])
            }
        }
    }

    private mtd readSize(text: string)
    {
        let sides = Tokenize.split(Latin1.trim(text), 'x'_u8)
        if sides.count != 2
        {
            return
        }

        let width  = catch StrConv.toU32(Latin1.trim(sides[0])) orelse 0
        let height = catch StrConv.toU32(Latin1.trim(sides[1])) orelse 0
        if width and height and width <= MaxDimension and height <= MaxDimension
        {
            .width  = width
            .height = height
        }
    }

    private mtd readPalette(text: string)
    {
        for part, index in Tokenize.split(text, ','_u8)
        {
            if index == .palette.count
            {
                break
            }

            let color = catch StrConv.parseX64(Latin1.trim(part)) { continue }
            .palette[index] = cast(u32, color.value & 0xFF_FFFF)
            .hasPalette     = true
        }
    }

    // Expands one field, whose lines alternate with the ones of the other field.
    private mtd const expandField(field: u32, output: *Array!{u8}) fail
    {
        let width  = .control.right - .control.left + 1
        let height = .control.bottom - .control.top + 1
        let end    = Math.min(word(.unit.toSlice(), 0), .unit.count) * 2
        var nibble = .control.fieldOffset[field] * 2
        var row    = field
        while row < height
        {
            var at = 0_u32
            while at < width
            {
                // A code takes one to four nibbles: the smaller its first ones, the longer it is.
                var code  = 0_u32
                var limit = 1_u32
                while code < limit and limit <= 0x40
                {
                    if nibble >= end
                    {
                        fail InvalidFormatError{"DVD subtitle picture is truncated"}
                    }

                    let byte = .unit[nibble / 2]
                    code   = (code << 4) | (nibble & 1 ? byte & 15 : byte >> 4)
                    nibble += 1
                    limit  <<= 2
                }

                // A run of zero goes on to the end of the line.
                let stated = code >> 2
                let run    = stated ? Math.min(stated, width - at) : width - at
                let start  = cast(u64, row) * width + at
                Slice.fill(output.toSlice()[start until start + run], cast(u8, code & 3))
                at += run
            }

            nibble = (nibble + 1) & ~1_u64
            row    += 2
        }
    }
}

impl IPictureDecoder for VobSubDecoder
{
    mtd impl decode(packet: [..] const u8) fail
        where ends .unit
    {
        .unit.add(packet)
        if isWholeUnit(.unit.toSlice())
        {
            .control = try readControl(.unit.toSlice())
        }
    }

    mtd const impl picture()->Picture fail
    {
        var result: #returntype
        result.canvasWidth  = cast(s32, .width)
        result.canvasHeight = cast(s32, .height)
        let control = ref .control
        if not control.isShown or not control.hasArea or not control.hasFields
        {
            return result
        }

        if control.right < control.left or control.bottom < control.top
        {
            fail InvalidFormatError{"DVD subtitle area is empty"}
        }

        let width  = control.right - control.left + 1
        let height = control.bottom - control.top + 1
        var values: Array!{u8}
        values.resize(cast(u64, width) * height)
        try .expandField(0, ref values)
        try .expandField(1, ref values)

        var colors: [4] u32
        for ref color, value in colors
        {
            let entry = .hasPalette ? .palette[control.colors[value]] : PlainColors[value]
            deref color = packColor((entry >> 16) & 255, (entry >> 8) & 255, entry & 255, control.contrast[value] * 17_u32)
        }

        var output: Array!{u32}
        output.reserve(values.count)
        for value in values
        {
            output.add(colors[value])
        }

        result.parts.add({cast(s32, control.left), cast(s32, control.top), imageOfColors(output.toSlice(), width, height)})
        return result
    }
}
