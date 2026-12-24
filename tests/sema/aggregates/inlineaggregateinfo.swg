#global private

struct Param
{
    n:    s32
    type: typeinfo
}

#[Swag.Inline]
func readInline(value: Param)->bool => value.n == 1 and value.type == #typeof(0_f32)

#[Swag.NoInline]
func readPlain(value: Param)->bool => value.n == 1 and value.type == #typeof(0_f32)

enum CommandKind
{
    Set
}

union Command(CommandKind)
{
    case .Set: param: Param
}

#[Swag.Inline]
func readCommand(command: Command)->bool
{
    if command is .Set
    {
        return command.param.n == 1 and command.param.type == #typeof(0_f32)
    }

    return false
}

#[Swag.NoInline]
func runtimeNumber()->s32 => 1

#test
{
    Swag.require(readInline(Param{n: 1, type: f32}))
    Swag.require(readInline({n: 1, type: f32}))
    Swag.require(readPlain(Param{n: 1, type: f32}))
    Swag.require(readPlain({n: 1, type: f32}))
    Swag.require(readCommand(.Set{n: 1, type: f32}))
}

#test
{
    let n = runtimeNumber()
    Swag.require(readInline(Param{n, type: f32}))
    Swag.require(readInline({n, type: f32}))
    Swag.require(readPlain(Param{n, type: f32}))
    Swag.require(readPlain({n, type: f32}))
    Swag.require(readCommand(.Set{n, type: f32}))
}
