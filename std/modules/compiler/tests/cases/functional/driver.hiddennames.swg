#global private

using Core

private const Library = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Generics =
    """
      #global #[Swag.StrictSafety]
      #global public
      func named!{T}(value: *T)
      {
          value.wipe()
      }
      func unnamed!{T}(value: *T)
      {
          discard value
      }
      """

private const Owner =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      struct Page
      {
          internal texts: Array!{String}
      }
      impl Page
      {
          mtd wipe()
          {
              .texts.clear()
          }
          internal mtd hide() => .wipe()
          mtd firstLength()->u64
          {
              if .texts.isEmpty()
              {
                  return 0
              }
              let text = .texts[0].toString()
              Lib.%(me)
              return text.count
          }
      }
      """

private const Generic =
    """
      #global #[Swag.StrictSafety]
      func mine!{T}(value: *T)
      {
          value.%()
      }
      #main
      {
          var page: Mm.Page
          mine(ref page)
          Lib.named(ref page)
          discard page.firstLength()
      }
      """

private func check(called, method, module: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    let core = "#import(\"core\", location: \"swag@std\")\n"
    work.add("w/modules/lib/module.swg", Library)
    work.add("w/modules/lib/src/l.swg", Generics)
    work.add("w/modules/mm/module.swg", Format.toString("%\n%#import(\"lib\")\n", Library, core))
    work.add("w/modules/mm/src/m.swg", Format.toString(Owner, called))
    work.add("w/modules/use/module.swg", Format.toString("%\n%#import(\"lib\")\n#import(\"mm\")\n", Program, core))
    work.add("w/modules/use/src/u.swg", Format.toString(Generic, method))
    return work.run(Format.toString("sema -w w -m %", module).toString())
}

// A generic of another module that names a public method can end what the type hides: the module that has the type is told, and the answer
// is the same when it is checked alone and when another module that calls more generics needs it.
#test
{
    for module in ["mm", "use"]
    {
        let wrong = check("named", "wipe", module)
        Swag.require(Utf8.contains(cast([..] const u8, wrong), "error[strict_err_ended_view]: 'text' shows storage that 'named' ended"), wrong.toString())
        let right = check("unnamed", "wipe", module)
        Swag.require(not Utf8.contains(cast([..] const u8, right), "error["), right.toString())
    }
}

// The generic of a consumer cannot name what is not public.
#test
{
    let result = check("unnamed", "hide", "use")
    Swag.require(Utf8.contains(cast([..] const u8, result), "error[sema_err_unknown_public_member]"), result.toString())
}

// The view of the storage leaves the module by `first`, so that the module has to say what `wipe` ends.
private const Giver =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      struct Page
      {
          internal texts: Array!{String}
      }
      impl Page
      {
          mtd wipe()%
          {
              .texts.clear()
          }
          mtd first()->*const String
              where result from .texts
          {
              return ref .texts[0]
          }
      }
      """

// Holds a view that the other module gave, and ends it.
private const Taker =
    """
      #global #[Swag.StrictSafety]
      using Core
      func mine!{T}(value: *T)
          where ends value
      {
          value.wipe()
      }
      func direct()->u64
      {
          var page: %Page
          let direct = page.first()
          page.wipe()
          return direct.length
      }
      func byGeneric()->u64
      {
          var page: %Page
          let inner = page.first()
          mine(ref page)
          return inner.length
      }
      func right()->u64
      {
          var page: %Page
          mine(ref page)
          let after = page.first()
          return after.length
      }
      #main
      {
          discard direct() + byGeneric() + right()
      }
      """

private func give(clause: string, isAlone: bool)->String
{
    var work  = DriverWorkspace{root: rootOfSources()}
    let core  = "#import(\"core\", location: \"swag@std\")\n"
    let owner = isAlone ? "" : "Mm."
    work.add(isAlone ? "w/modules/use/src/m.swg" : "w/modules/mm/src/m.swg", Format.toString(Giver, clause))
    work.add("w/modules/use/module.swg", Format.toString("%\n% %", Program, core, isAlone ? "" : "#import(\"mm\")\n"))
    work.add("w/modules/use/src/u.swg", Format.toString(Taker, owner, owner, owner))
    if not isAlone
    {
        work.add("w/modules/mm/module.swg", Format.toString("%\n%", Library, core))
    }

    return work.run("sema -w w -m use")
}

// A consumer that has a view of the storage is told what ends it, by a direct call and by its own generic, and the module cannot leave
// this unsaid. The answer is the same when all is in one module.
#test
{
    for isAlone in [true, false]
    {
        let silent = give("", isAlone)
        Swag.require(Utf8.contains(cast([..] const u8, silent), "error[strict_err_missing_clause]"), silent.toString())
        let told = give(" where ends .texts", isAlone)
        let text = cast([..] const u8, told)
        Swag.require(not Utf8.contains(text, "error[strict_err_missing_clause]: "), told.toString())
        Swag.require(Utf8.contains(text, "error[strict_err_ended_view]: 'direct' shows storage that 'wipe' ended"), told.toString())
        Swag.require(Utf8.contains(text, "error[strict_err_ended_view]: 'inner' shows storage that 'mine' ended"), told.toString())
        Swag.require(not Utf8.contains(text, "'after' shows"), told.toString())
    }
}
