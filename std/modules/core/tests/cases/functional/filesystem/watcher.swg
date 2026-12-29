#global #[Swag.StrictSafety]
#global private

#test
{
    var options: Directory.WatchOptions
    options.filter = cast(Directory.WatchFilter, 0)

    requireError(try Directory.watch(".", options), Errors.BadParameterError)
}

#test
{
    var options: Directory.WatchOptions
    options.filter = cast(Directory.WatchFilter, 0x80000000_u32)

    requireError(try Directory.watch(".", options), Errors.BadParameterError)
}
