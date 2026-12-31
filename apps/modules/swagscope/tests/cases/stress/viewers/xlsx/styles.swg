#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// Unused metadata still has a fixed allocation bound before any worksheet can be painted.
#test
{
    let theme = Package.OfficeTheme.defaults()
    for table in ["fonts", "fills", "borders"]
    {
        var source = Format.toString("<styleSheet><%>", table)
        let item   = table == "fonts" ? "<font/>" : table == "fills" ? "<fill/>" : "<border/>"
        for _ in 4097
        {
            source += item
        }

        source += Format.toString("</%></styleSheet>", table)
        var error: Swag.Error
        discard catch Xlsx.CellStyles.parse(source, ref theme) into error
        Swag.require(error.value() is Errors.UnsupportedFormatError)
    }
}
