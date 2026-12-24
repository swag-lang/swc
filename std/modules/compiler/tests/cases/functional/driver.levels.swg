#global private

using Core

private const Library = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n#import(\"beta\")\n#import(\"gamma\")\n"

private const Beta =
    """
      #global #[Swag.StrictSafety]
      #global public
      #global #[Swag.LevelOrder("First", "Second")]
      struct Two
      {
          #[Swag.Level("First")]
          public first: Swag.Mutex
          #[Swag.Level("Second")]
          public second: Swag.Mutex
      }
      func takeFirst(two: *Two)
          where locks First
      {
          Swag.scopedLock(ref two.first)
      }
      func takeSecond(two: *Two)
          where locks Second
      {
          Swag.scopedLock(ref two.second)
      }
      """

private const Gamma =
    """
      #global #[Swag.StrictSafety]
      #global public
      struct Other
      {
          #[Swag.Level("Other")]
          public lock: Swag.Mutex
      }
      func takeOther(other: *Other)
          where locks Other
      {
          Swag.scopedLock(ref other.lock)
      }
      """

private func check(body: string)->String
{
    var work: DriverWorkspace
    work.add("w/modules/alpha/module.swg", Program)
    work.add("w/modules/beta/module.swg", Library)
    work.add("w/modules/beta/src/b.swg", Beta)
    work.add("w/modules/gamma/module.swg", Library)
    work.add("w/modules/gamma/src/g.swg", Gamma)
    work.add("w/modules/alpha/src/a.swg", Format.toString("""#global #[Swag.StrictSafety]
                                                             struct Mine
                                                             {
                                                                 #[Swag.Level("First")]
                                                                 lock: Swag.Mutex
                                                             }
                                                             func use(mine: *Mine, two: *Beta.Two, other: *Gamma.Other)
                                                             {
                                                             discard mine; discard two; discard other
                                                             %
                                                             }
                                                             #main {}
                                                             """, body).toString())
    return work.run("sema -w w -m alpha")
}

private func requireRight(body: string, loc = #callerlocation)
{
    let actual = check(body)
    Swag.require(Utf8.contains(cast([..] const u8, actual), "workspace ok: w [alpha], 3 modules\n"), actual.toString(), loc)
}

private func requireError(body, expected: string, loc = #callerlocation)
{
    let actual = check(body)
    Swag.require(Utf8.contains(cast([..] const u8, actual), expected), actual.toString(), loc)
}

// The locks of an imported module are above those of the module that imports it, whatever their names.
#test
{
    requireRight("Swag.scopedLock(ref mine.lock); Swag.scopedLock(ref two.first); Swag.scopedLock(ref two.second)")
    requireRight("Swag.scopedLock(ref mine.lock); Beta.takeFirst(two); Gamma.takeOther(other)")
    requireRight("Swag.scopedLock(ref two.first); Beta.takeSecond(two)")
    requireError("Swag.scopedLock(ref two.first); Swag.scopedLock(ref mine.lock)",
                 "error[strict_err_lock_order]: level 'First' of 'Alpha' is not above level 'First' of 'Beta', which is held here")
    requireError("Swag.scopedLock(ref two.second); Beta.takeFirst(two)",
                 "error[strict_err_lock_order]: level 'First' of 'Beta' is not above level 'Second', which is held here")
}

// Two modules that do not know each other have no order.
#test
{
    requireError("Swag.scopedLock(ref two.first); Gamma.takeOther(other)",
                 "error[strict_err_lock_order]: level 'Other' is not above level 'First' of 'Beta', which is held here")
    requireError("Swag.scopedLock(ref other.lock); Beta.takeSecond(two)",
                 "error[strict_err_lock_order]: level 'Second' is not above level 'Other', which is held here")
}
