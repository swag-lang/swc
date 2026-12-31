#global #[Swag.StrictSafety]
#global private

using Core

func nest(before, text: string, count: u32)->String
{
    var result: String
    for _ in count
    {
        result += before
    }

    result += text
    return result
}

// Lowers `source` and returns the message of its only error, or an empty text.
func onlyError(source: string)->String
{
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let sources = [LoweringSource{ref file, ref unit}]
    let program = lowerSources(sources)
    if program.errorCount == 0
    {
        Swag.require(verifyModule(ref program.module).isValid())
        return ""
    }

    Swag.require(unit.diagnostics.items.count == 1, unit.diagnostics.items[0].message)
    return unit.diagnostics.items[0].message
}

// The sources see each other whatever their order, and each one gets its own messages.
#test
{
    let first  = SourceFile.fromText("first.swg", "#main { Swag.print(A.f()) }")
    let second = SourceFile.fromText("second.swg", "namespace A { func f()->s32 => 1.5 }")
    var one, two: SyntaxUnit
    one.parse(ref first)
    two.parse(ref second)
    let sources = [LoweringSource{ref first, ref one}, LoweringSource{ref second, ref two}]
    let program = lowerSources(sources)
    Swag.require(program.errorCount == 1)
    Swag.require(one.diagnostics.items.count == 0)
    Swag.require(two.diagnostics.items[0].id == .SemaErrCannotCast)
}

// The functions of a host source become host functions of the module, called by name.
#test
{
    let host   = SourceFile.fromText("host.swg", "namespace Game { func damage(target: s32, amount: f32)->bool }")
    let script = SourceFile.fromText("script.swg", "func hit(x: s32)->bool => Game.damage(x, 2.5)")
    var one, two: SyntaxUnit
    one.parse(ref host)
    two.parse(ref script)
    let sources = [LoweringSource{ref host, ref one, true}, LoweringSource{ref script, ref two}]
    let program = lowerSources(sources)
    Swag.require(program.errorCount == 0)
    Swag.require(program.module.hosts.count == 1 and program.module.hosts[0].name == "Game.damage")

    var interpreter: Interpreter
    Swag.require(interpreter.load(ref program.module).isValid())
    interpreter.bindHost(0, func||(call)
    {
        let amount = cast #bit(f32, cast(u32, call.arguments[1]))
        call.result = call.arguments[0] == 7 and amount == 2.5 ? 1 : 0
    })

    for ref function, i in program.module.functions where function.name == "hit"
    {
        Swag.require(interpreter.call(cast(u32, i), [7]).value == 1)
        Swag.require(interpreter.call(cast(u32, i), [8]).value == 0)
    }
}

// The functions that run by themselves are listed in their order.
#test
{
    let file = SourceFile.fromText("test.swg", "#test {}\n#init {}\n#main {}\n#test {}")
    var unit: SyntaxUnit
    unit.parse(ref file)
    let sources = [LoweringSource{ref file, ref unit}]
    let program = lowerSources(sources)
    Swag.require(program.errorCount == 0 and program.entries.count == 4)
    Swag.require(program.entries[0].kind == .Test and program.entries[1].kind == .Init)
    Swag.require(program.entries[2].kind == .Main and program.entries[3].kind == .Test)
}

// What the parser does not bound is refused with one message instead of using all of the stack.
#test
{
    var sum: String = "func f(x: s32)->s32 => "
    sum += nest("x + ", "x", 6000)
    Swag.require(onlyError(sum).isEmpty())

    // The path of a namespace has no limit, and costs what its length does.
    var path: String = "namespace A"
    path += nest(".A", "", 50_000)
    path += " { }"
    Swag.require(onlyError(path).isEmpty())

    var either: String = "func f(x: bool)->bool => "
    either += nest("x or ", "x", 1500)
    Swag.require(onlyError(either).isEmpty())

    var long: String = "func f(x: bool)->bool => "
    long += nest("x or ", "x", 6000)
    Swag.require(onlyError(long) == "an expression that nests so deeply is not supported yet by this compiler")

    var chain: String
    for i in 700
    {
        chain.appendFormat("struct S%_ { x: S%_ }\n", i, i + 1)
    }

    chain += "struct S700_ { x: s32 }"
    Swag.require(onlyError(chain) == "a declaration that depends on so many others is not supported yet by this compiler")
}
