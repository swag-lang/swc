#global private

using Core

// A program brings an allocator that takes a lock, and imports a strict library whose functions ask for memory. The library is judged by itself:
// what the program installs changes nothing there, and the allocator is judged where it is written.

private const Library = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#import(\"core\", location: \"swag@std\")\n#import(\"mm\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Code =
    """
      #global #[Swag.StrictSafety, Swag.NeverLocks]
      #global public
      struct Names
      {
          #[Swag.Level("Names")]
          lock: Swag.Mutex
          #[Swag.View, Swag.GuardedBy("lock")]
          item: *Swag.AtomicValue!{u64}
      }
      func grows(size: u64)->u64
      {
          var request: Swag.AllocatorRequest
          request.size = size
          #[Swag.Trusted("The block goes back to the allocator that gave it")]
          {
              let allocator = unwrap Swag.getContext().allocator
              allocator.alloc(ref request)
              allocator.free(ref request)
          }

          return request.size
      }
      func growsUnderALock(names: *Names)->u64
          where locks Names
      {
          Swag.scopedLock(ref names.lock)
          return grows(names.item.load())
      }

      """

private const Main =
    """
      %
      using Core
      struct Pool
      {
          %
          lock: Swag.Mutex
          #[Swag.GuardedBy("lock")]
          used: u64
      }
      impl IAllocator for Pool
      {
          mtd impl alloc(request: *AllocatorRequest)
          {
              Swag.scopedLock(ref .lock)
              .used += request.size
          }

          mtd impl realloc(_: *AllocatorRequest) {}
          mtd impl free(_: *AllocatorRequest) {}
      }
      func calls(names: *Mm.Names)->u64
          where locks Mm
      {
          return Mm.growsUnderALock(names) + Mm.grows(1)
      }
      #main
      {
          var pool: Pool
          #[Swag.Trusted("Nothing allocated here leaves the block")]
          {
              Memory.withAllocator(pool)
              {
                  discard Mm.grows(8)
              }
          }
      }
      """

private func check(mark, level, command: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/mm/module.swg", Library)
    work.add("w/modules/mm/src/m.swg", Code)
    work.add("w/modules/use/module.swg", Program)
    work.add("w/modules/use/src/u.swg", Format.toString(Main, mark, level))
    return work.run(command)
}

private const Strict = "#global #[Swag.StrictSafety]"
private const Refused = "error[strict_err_lock_order]: 'alloc' of an allocator can run under any lock"

// The library alone, the program alone, then both together, whose verdict is the sum of the two.
#test
{
    let library = check(Strict, "", "sema -w w -m mm")
    Swag.require(not Utf8.contains(library.toSlice(), "error["), library.toString())
    for command in ["sema -w w -m use", "sema -w w"]
    {
        let wrong = check(Strict, "", command)
        Swag.require(Utf8.contains(wrong.toSlice(), Refused), wrong.toString())
        Swag.require(not Utf8.contains(wrong.toSlice(), "m.swg:"), wrong.toString())
        Swag.require(not Utf8.contains(wrong.toSlice(), "'growsUnderALock'"), wrong.toString())
        let right = check(Strict, "#[Swag.Level(\"Swag\")]", command)
        Swag.require(not Utf8.contains(right.toSlice(), "error["), right.toString())
    }
}

// An allocator of a source that is not strict answers for itself, as the rest of this source.
#test
{
    for command in ["sema -w w -m mm", "sema -w w -m use", "sema -w w"]
    {
        let result = check("", "", command)
        Swag.require(not Utf8.contains(result.toSlice(), "error["), result.toString())
    }
}
