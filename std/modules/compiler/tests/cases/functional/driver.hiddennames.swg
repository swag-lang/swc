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
          value.empty()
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
          mtd empty()
          {
              .texts.clear()
          }
          internal mtd hide() => .empty()
          mtd size()->u64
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
          discard page.size()
      }
      """

private func check(called, method, module: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    let core = "#import(\"core\", location: \"swag@std\")\n"
    work.add("w/modules/lib/module.swg", Library)
    work.add("w/modules/lib/src/l.swg", Generics)
    work.add("w/modules/mm/module.swg", Format.toString("%%#import(\"lib\")\n", Library, core))
    work.add("w/modules/mm/src/m.swg", Format.toString(Owner, called))
    work.add("w/modules/use/module.swg", Format.toString("%%#import(\"lib\")\n#import(\"mm\")\n", Program, core))
    work.add("w/modules/use/src/u.swg", Format.toString(Generic, method))
    return work.run(Format.toString("sema -w w -m %", module).toString())
}

// A generic of another module that names a public method can end what the type hides: the module that has the type is told, and the answer
// is the same when it is checked alone and when another module that calls more generics needs it.
#test
{
    for module in ["mm", "use"]
    {
        let wrong = check("named", "empty", module)
        Swag.require(Utf8.contains(cast([..] const u8, wrong), "error[strict_err_ended_view]: 'text' shows storage that 'named' ended"), wrong.toString())
        let right = check("unnamed", "empty", module)
        Swag.require(not Utf8.contains(cast([..] const u8, right), "error["), right.toString())
    }
}

// The generic of a consumer cannot name what is not public.
#test
{
    let result = check("unnamed", "hide", "use")
    Swag.require(Utf8.contains(cast([..] const u8, result), "error[sema_err_unknown_public_member]"), result.toString())
}
