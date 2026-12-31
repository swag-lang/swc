#global #[Swag.StrictSafety]
#global private

using Core

// The first output is long enough to reuse its capacity when formatting the next source.
#test
{
    const Markers = """
        // KEEP RESUME
        // The two markers are part of the output that the formatter lends to its caller.
        // The next input is shorter than this output so the intermediate rendering fits here.
        // No growth of the allocation is needed to overwrite both marker views.
        """
    const Input = """
        impl A
        {
            mtd count()->u64 => 5

            mtd drop()
            {
                .free()
            }

            mtd size()->u64
            {
                return 4
            }
        }
        // KEEP
        const   Frozen=1
        // RESUME
        const   Normal=2
        """
    let source = SourceFile.fromText("source.swg", Input)
    let marker = SourceFile.fromText("marker.swg", Markers)
    var options = Formatting.Options{
        uniformFunctionBodies: .AcrossBlanks,
        formatOffComment: "KEEP",
        formatOnComment: "RESUME",
    }

    var reference: Formatting.Formatter
    let expected = reference.format(ref source, ref options) orelse ""
    Swag.require(Utf8.contains(expected, "mtd size()->u64 => 4"), expected)
    Swag.require(Utf8.contains(expected, "const   Frozen=1"), expected)
    Swag.require(Utf8.contains(expected, "const Normal = 2"), expected)

    var formatter: Formatting.Formatter
    let previous = formatter.format(ref marker, ref options) orelse ""
    Swag.require(previous.count > source.count())
    options.formatOffComment = previous[3 until 7]
    options.formatOnComment = previous[8 until 14]
    let result = formatter.format(ref source, ref options) orelse ""
    Swag.require(result == expected, result)
}
