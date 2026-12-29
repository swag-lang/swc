#global private

using Core

// A generic of a strict module is judged by its instances. One for a type of a source that is not strict says nothing: its fields have no mark, and
// the module of the generic cannot answer for them. The others name the types of the instance.

private const Library = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#import(\"core\", location: \"swag@std\")\n#import(\"mm\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Alone   = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Generic =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      func releaseBytes(buffer: *void)
          where ends buffer
      {
          discard buffer
      }
      func releases!{T}(ptr: *T)
          where ends ptr
          where drops T
      {
          Swag.drop(ptr)
          releaseBytes(ptr)
      }
      struct Holder!{T}
      {
          count: u64
      }
      impl Holder
      {
          mtd ends(ptr: *T)
              where ends ptr
              where drops T
          {
              Swag.drop(ptr)
              releaseBytes(ptr)
          }
      }

      """

private const Main =
    """
      %
      #global public
      using Core
      struct Node
      {
          % other: maybe *Node
          count: u32
      }
      func usesIt(node: *Node)
          where ends node
          where drops Node
      {
          %
      }
      #main {}
      """

private func check(head, mark, call: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/mm/module.swg", Library)
    work.add("w/modules/mm/src/m.swg", Generic)
    work.add("w/modules/use/module.swg", Program)
    work.add("w/modules/use/src/u.swg", Format.toString(Main, head, mark, call))
    return work.run("sema -w w -m use")
}

private func holds(result, text: string)->bool => Utf8.contains(cast([..] const u8, result), text)

private const Strict = "#global #[Swag.StrictSafety]"
private const Calls  = ["Mm.releases(node)", "var holder: Mm.Holder!{Node}\nholder.ends(node)"]

#test
{
    for call in Calls
    {
        let plain = check("", "", call)
        Swag.require(not holds(plain, "error["), plain.toString())

        // The field of a strict source says that it is a view, and the error says for which type.
        let strict = check(Strict, "#[Swag.View]", call)
        Swag.require(holds(strict, "error[strict_err_ended_view]: '.other' still shows storage that 'releaseBytes' ended"), strict.toString())
        Swag.require(holds(strict, "T = "), strict.toString())
        Swag.require(holds(strict, "Node"), strict.toString())
    }
}

// A generic of the module that is compiled is judged for every type: the field that leads to a source that is not strict excuses nothing.
#test
{
    const Own =
        """
          #global #[Swag.StrictSafety]
          using Core
          struct Owner
          {
              bytes: Array!{u8}
          }
          func touch!{T}(value: *T)
          {
              cast([*] u8, value)[900] = 1
          }
          #main
          {
              var owner: Owner
              touch(ref owner)
          }
          """

    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/use/module.swg", Alone)
    work.add("w/modules/use/src/u.swg", Own)
    let result = work.run("sema -w w -m use")
    Swag.require(holds(result, "error[strict_err_untrusted_operation]"), result.toString())
}

