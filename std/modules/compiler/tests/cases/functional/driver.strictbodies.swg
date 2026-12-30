#global private

using Core

// Each place where a source can write a body has its judge: the module that writes the body, or the one that expands or instantiates it when
// only this makes it exist.

private enum Judge
{
    Owner     // The module that writes the body, alone
    User      // The one that makes the body exist
    Mixed     // The same, and the body has the place of the call: nothing is unsaid
    Alone     // The module that writes it, for a body that has its own objects
    Start     // The same, and it runs with no other
}

private const Library = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#import(\"core\", location: \"swag@std\")\n#import(\"mm\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Head =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      struct Box
      {
          public items: Array!{u64}
          count: u64
      }
      var g_Shared: u64
      tls var g_Sum: u64
      func clears(box: *Box) where ends box.items
      {
          box.items.clear()
      }
      func needs(value: u64)->u64
          when value != 0 => 10 / value

      """

private const Main =
    """
      #global #[Swag.StrictSafety]
      using Core
      #main
      {
          var box: Mm.Box
          %
          discard box.items.count
      }
      """

private func check(code, call, module: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/mm/module.swg", Library)
    work.add("w/modules/mm/src/m.swg", Format.toString("%\n%\n", Head, code))
    work.add("w/modules/use/module.swg", Program)
    work.add("w/modules/use/src/u.swg", Format.toString(Main, call))
    return work.run(Format.toString("sema -w w -m %", module).toString())
}

// What the three checkers refuse, and what they accept.
private const Wrong = "l.items.add(1)\nlet one = ref l.items[0]\nl.items.clear()\ng_Sum = deref one\ng_Shared = l.count\ndiscard needs(l.count)"
private const Right = "discard l.count"

// Asks the three checkers about a body written in one place, wrong and right.
private func judge(form, call: string, by: Judge)
{
    let isMade = by == .User or by == .Mixed
    let module = isMade ? "use" : "mm"
    let wrong  = check(Format.toString(form, Wrong), call, module)
    Swag.require(Utf8.contains(wrong.toSlice(), "error[strict_err_ended_view]: 'one' shows storage that 'clear' ended"), wrong.toString())
    Swag.require(Utf8.contains(wrong.toSlice(), "error[strict_err_unproven_condition]"), wrong.toString())
    Swag.require(Utf8.contains(wrong.toSlice(), "error[strict_err_unguarded_storage]") == (by != .Start), wrong.toString())
    Swag.require(Utf8.contains(wrong.toSlice(), "error[strict_err_missing_clause]") == (by == .Owner or by == .User), wrong.toString())
    let right = check(Format.toString(form, Right), call, module)
    Swag.require(not Utf8.contains(right.toSlice(), "error["), right.toString())
    if isMade
    {
        // The module that only writes the pattern has no body to judge.
        let alone = check(Format.toString(form, Wrong), call, "mm")
        Swag.require(not Utf8.contains(alone.toSlice(), "error["), alone.toString())
    }
}

// A constant.
#test
{
    judge("const Kept: func(*Box) = func(l: *Box) { % }", "Mm.Kept(ref box)", .Owner)
}

// An array of functions in a constant.
#test
{
    judge("const Kept: [1] func(*Box) = [func(l: *Box) { % }]", "Mm.Kept[0](ref box)", .Owner)
}

// The first value of a variable of the program.
#test
{
    judge("var g_Kept: func(*Box) = func(l: *Box) { % }", "Mm.g_Kept(ref box)", .Owner)
}

// The first value of a field.
#test
{
    judge("struct Desk { public run: func(*Box) = func(l: *Box) { % } }", "var desk: Mm.Desk\ndesk.run(ref box)", .Owner)
}

// A default argument.
#test
{
    judge("func act(box: *Box, run: func(*Box) = func(l: *Box) { % }) { run(box) }", "Mm.act(ref box)", .Owner)
}

// A constant of a function.
#test
{
    judge("func act(box: *Box) { const Kept: func(*Box) = func(l: *Box) { % }\n    Kept(box) }", "Mm.act(ref box)", .Owner)
}

// A field of a struct of a function.
#test
{
    judge("func act(box: *Box) { struct Desk { run: func(*Box) = func(l: *Box) { % } }\n    var desk: Desk\n    desk.run(box) }", "Mm.act(ref box)", .Owner)
}

// The body that an interface gives to those that have none.
#test
{
    judge("interface IRun { mtd act(l: *Box) { % } }\nstruct Desk { count: u64 }\nimpl IRun for Desk {}", "var desk: Mm.Desk\nlet run = cast(Mm.IRun, desk)\nrun.act(ref box)", .Owner)
}

// The code given to a mixin.
#test
{
    judge("#[Swag.Mixin] func around(what: #code) { #inject(what) }\nfunc act(l: *Box) { around(#code { % }) }", "Mm.act(ref box)", .Owner)
}

// The default argument of a generic function, which only its instances have.
#test
{
    judge("func act!{T}(value: T, box: *Box, run: func(*Box) = func(l: *Box) { % }) { discard value\n    run(box) }", "Mm.act(1, ref box)", .User)
}

// A field of a generic struct.
#test
{
    judge("struct Desk!{T} { value: T, public run: func(*Box) = func(l: *Box) { % } }", "var desk: Mm.Desk!{u32}\ndesk.run(ref box)", .User)
}

// A function value of a macro, which only its expansions have.
#test
{
    judge("#[Swag.Macro] func act(box: *Box) { let run = func(l: *Box) { % }\n    run(box) }", "Mm.act(ref box)", .User)
}

// A mixin.
#test
{
    judge("#[Swag.Mixin] func act(l: *Box) { % }", "Mm.act(ref box)", .Mixed)
}

// A block that the compiler runs. Its own box can lose its storage.
#test
{
    judge("#run { var kept: Box\n    let l = ref kept\n    % }", "", .Alone)
}

// What a module runs when it starts. No task runs then.
#test
{
    judge("#init { var kept: Box\n    let l = ref kept\n    % }", "", .Start)
}

// A function that a constant names has no body there. What it ends is refused where the constant is written, once.
#test
{
    for form in ["var g_Kept: func(*Box) = ref %", "const Kept: [1] func(*Box) = [ref %]", "struct Desk { public run: func(*Box) = ref % }"]
    {
        for name in ["clears", "leaves"]
        {
            let code   = Format.toString("func leaves(box: *Box)\n{\n    discard box\n}\n%", Format.toString(form, name))
            let result = check(code, "", "mm")
            let isTold = Utf8.contains(result.toSlice(), "error[strict_err_missing_clause]: 'clears' has a clause 'ends'")
            Swag.require(isTold == (name == "clears"), result.toString())
            Swag.require(isTold == Utf8.contains(result.toSlice(), "error["), result.toString())
        }
    }
}
