#global #[Swag.StrictSafety]

#global private

using Core, Gui

#test
{
    let modified = Time.DateTime{year: 1975, month: 8, day: 9, hour: 5, minute: 6, second: 7, millisecond: 8}
    let facts    = ViewerFileFacts{available: true, size: 1537, modified}
    let texts    = appStrings()
    let expected = Format.toString("%\t1537 B\n%\t1975-08-09T05:06:07.008Z", texts.explore_Size, texts.explore_Modified)
    Swag.require(facts.clipboardText() == expected)
}
