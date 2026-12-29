#global #[Swag.StrictSafety]
#global if WINDOWS
#global private

using Swag

#test
{
    requireError(try Env.createWindow({identifier: "bad\0id", title: "valid", width: 80, height: 60}), Errors.BadParameterError)

    requireError(try Env.createWindow({identifier: "valid", title: "bad\0title", width: 80, height: 60}), Errors.BadParameterError)
}
