#global internal

namespace InlineCodePayloadDebug
{
    // The shape of 'Debug.safetyBoundCheck': a generic macro whose '#code' argument is written in
    // an inline body of ANOTHER file and names that body's parameter and its elided receiver
    // member. Three files, as with 'core': the macro, the container, and the caller.
    #[Swag.Macro]
    func guard!{what: Swag.SafetyWhat}(expr: #code->bool, message: maybe string = null, loc = #callerlocation)
    {
        #static if #safety(what)
        {
            if not #inject(expr)
            {
                Swag.panic(message, loc)
            }
        }
    }

    #[Swag.Macro]
    func bound(expr50: #code->bool, message: maybe string = null, loc = #callerlocation)
    {
        guard!{Swag.SafetyWhat.BoundCheck}(expr50, message, loc)
    }
}
