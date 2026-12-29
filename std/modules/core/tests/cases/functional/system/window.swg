#global #[Swag.StrictSafety]
#global private

#test
{
    var window: Env.Window
    requireError(try window.setPosition(10, 20), Errors.BadParameterError)
    requireError(try window.hide(), Errors.BadParameterError)
    requireError(try window.requestFocus(), Errors.BadParameterError)
    Swag.require(not window.isOpen())
}
