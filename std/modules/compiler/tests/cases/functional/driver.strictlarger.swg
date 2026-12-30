#global private

using Core

// A module cannot know the structs of those that import it. When such a struct has a part that a function of the module takes, and an object of it
// can end in this function, the call says so: only the source of the call knows the struct.

private const Library = "#import(\"core\", location: \"swag@std\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .SharedLibrary\n}\n"
private const Program = "#import(\"core\", location: \"swag@std\")\n#import(\"mm\")\n#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

private const Shelves =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      struct Page
      {
          public title: String
          public count: u64
      }
      #[Swag.DynCast]
      struct Base
      {
          public id: u64
      }
      struct Shelf
      {
          public all: Array!{Own!{Base}}
      }
      func emptied(page: *const Page, shelf: *Shelf)->u64
          where ends any Shelf.all
      {
          shelf.all.clear()
          return page.count
      }
      func passes(page: *const Page, shelf: *Shelf)->u64
          where ends any Shelf.all => emptied(page, shelf)
      struct Pocket
      {
          #[Swag.View]
          public page: maybe *const Page
      }
      func looks(pocket: *const Pocket, shelf: *Shelf)->u64
          where ends any Shelf.all
      {
          shelf.all.clear()
          if let page = pocket.page { return page.count }
          return 0
      }
      interface IReader
      {
          mtd reads(page: *const Page, shelf: *Shelf)->u64
              where ends any Shelf.all,
      }

      """

private const Main =
    """
      #global #[Swag.StrictSafety]
      #global public
      using Core
      struct Derived
      {
          using base: Mm.Base
          page:       Mm.Page
      }
      func reads(shelf: *Mm.Shelf)->u64
          where ends any Mm.Shelf.all
      {
          let whole = assume cast(*const Derived, shelf.all[0].get())
          %
      }
      func given(page: *const Mm.Page, shelf: *Mm.Shelf)->u64
          where ends any Mm.Shelf.all
      {
          %
      }
      func asks(reader: Mm.IReader, shelf: *Mm.Shelf)->u64
          where ends any Mm.Shelf.all
      {
          let whole = assume cast(*const Derived, shelf.all[0].get())
          %
      }
      #main {}
      """

private func check(first, second, third: string)->String
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/mm/module.swg", Library)
    work.add("w/modules/mm/src/m.swg", Shelves)
    work.add("w/modules/use/module.swg", Program)
    work.add("w/modules/use/src/u.swg", Format.toString(Main, first, second, third))
    return work.run("sema -w w -m use")
}

#test
{
    // The module alone has no error: it has no larger object.
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("w/modules/mm/module.swg", Library)
    work.add("w/modules/mm/src/m.swg", Shelves)
    let alone = work.run("sema -w w -m mm")
    Swag.require(not Utf8.contains(alone.toSlice(), "error["), alone.toString())

    for name in ["emptied", "passes"]
    {
        let first  = Format.toString("return Mm.%(ref whole.page, shelf)", name)
        let second = Format.toString("return Mm.%(page, shelf)", name)
        let result = check(first.toString(), second.toString(), "return reader.reads(ref whole.page, shelf)")
        let text   = Format.toString("error[strict_err_shared_argument]: this argument cannot show what '%' ends", name)
        Swag.require(Utf8.contains(result.toSlice(), text.toString()), result.toString())
        Swag.require(Utf8.contains(result.toSlice(), "u.swg:13:"), result.toString())
        Swag.require(Utf8.contains(result.toSlice(), "u.swg:18:"), result.toString())
        Swag.require(Utf8.contains(result.toSlice(), "u.swg:24:"), result.toString())
        Swag.require(not Utf8.contains(result.toSlice(), "m.swg:"), result.toString())
    }
}

// A view of the page, in an object of the function.
#test
{
    let far    = "var pocket: Mm.Pocket\npocket.page = ref whole.page\nreturn Mm.looks(ref pocket, shelf)"
    let result = check(far, "var pocket: Mm.Pocket\npocket.page = page\nreturn Mm.looks(ref pocket, shelf)", Format.toString("discard reader\n%", far).toString())
    Swag.require(Utf8.contains(result.toSlice(), "u.swg:15:"), result.toString())
    Swag.require(Utf8.contains(result.toSlice(), "u.swg:22:"), result.toString())
    Swag.require(Utf8.contains(result.toSlice(), "u.swg:31:"), result.toString())
}

// Right: a page that is in no object of the shelf.
#test
{
    let own    = "var own: Mm.Page\nown.count = page.count\nreturn Mm.passes(ref own, shelf)"
    let pocket = "var own: Mm.Page\nvar pocket: Mm.Pocket\npocket.page = ref own\nown.count = whole.page.count\nreturn Mm.looks(ref pocket, shelf)"
    let read   = "var own: Mm.Page\nown.count = whole.page.count\nreturn reader.reads(ref own, shelf)"
    let result = check(pocket, own, read)
    Swag.require(not Utf8.contains(result.toSlice(), "error["), result.toString())
}
