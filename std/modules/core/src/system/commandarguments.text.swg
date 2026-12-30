#global internal
#global namespace Commands
#global namespace ArgumentText
#global #[Swag.StrictSafety]

// Writes list elements as the scalar parser reads them, quoting strings when needed.
func encodeList(values: [..] const string, isText: bool)->String
{
    var text: #returntype
    for value in values
    {
        // Quote and escape text elements so spaces and path separators remain literal.
        if isText
        {
            var escaped = String.from(value)
            escaped.replace('\\'_rune, "\\\\")
            escaped.replace('"'_rune, "\\\"")
            text.appendFormat("\"%\" ", escaped)
        }
        else
        {
            text.append(value)
            text.append(' '_u8)
        }
    }

    return text
}

// Writes the number `value` with the fewest digits that read back as the same value, in the plain
// spelling [[Core.Commands.parse]] reads whatever the culture. `single` compares them as f32.
func shortNumber(value: f64, single: bool)->String
{
    for precision in 6 to 9 where single
    {
        var short: ConcatBuffer
        StrConv.Dtoa.appendInvariant(ref short, value, 'g', precision, false)
        let text = short.moveToString()
        let read = catch StrConv.toF32(text) { continue }
        if read == cast(f32, value)
        {
            return text
        }
    }

    var exact: ConcatBuffer
    StrConv.Dtoa.appendInvariant(ref exact, value, 'g', -1, false)
    return exact.moveToString()
}
