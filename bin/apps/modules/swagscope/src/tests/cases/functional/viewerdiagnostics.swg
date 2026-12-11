#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    let strings = appStrings()
    Swag.require(Viewer.failureText(Errors.InvalidFormatError{"Broken record"}) ==
                 failureShape(strings.ui_FailureFormat, "Broken record"))
    Swag.require(Viewer.failureText(Errors.ParseIncompleteError{}) == strings.ui_FailureFormat)
    Swag.require(Viewer.failureText(Errors.UnsupportedFormatError{"Compression method 99"}) ==
                 failureShape(strings.ui_FailureUnsupported, "Compression method 99"))
    Swag.require(Viewer.failureText(Errors.InvalidVersion{}) == strings.ui_FailureUnsupported)
    Swag.require(Viewer.failureText(Errors.OverflowError{"More than 200 pages"}) ==
                 failureShape(strings.ui_FailureLimit, "More than 200 pages"))
    Swag.require(Viewer.failureText(null).isEmpty())
}
