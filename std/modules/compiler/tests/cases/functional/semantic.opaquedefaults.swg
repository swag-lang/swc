// What a module can keep of the default values of the opaque types of another one.

private const Provider =
    #raw """
        private const Text = "owned"
        private func answer()->s32 => 42

        #[Swag.Opaque]
        public struct Place { private { count: s32 = 3; address: [*] const u8 = Text.buffer } }
        impl Place
        {
            public mtd const isDefault()->bool => .address == Text.buffer
            #[Swag.ConstExpr] public func none()->Place { return {count: 1, address: "".buffer} }
        }

        #[Swag.Opaque]
        public struct Outer { private items: [2] Place }

        #[Swag.Opaque]
        public struct Caller { private call: func()->s32 = ref answer }

        #[Swag.Opaque]
        public union Either { private { ignored: u64; text: string = "one" } }

        #[Swag.Opaque]
        public struct Plain { private { text: string = "ready"; names: [2] string = ["a", "b"]; next: maybe *Plain; last = 7 } }
        impl Plain { public mtd const isDefault()->bool => .text == "ready" and .names[1] == "b" and .next == null and .last == 7 }

        #[Swag.Opaque]
        public struct Generic!{T} { private { item: T; address: [*] const u8 = "x".buffer } }

        public struct Open { public address: [*] const u8 = "x".buffer }

        public const Own = Place{}
        var g_Own: Place
        """

// Reports the messages of a module that needs the one of `Provider`, one `line:column id: text` per line.
private func messagesOf(source: string)->String
{
    var files: [2] SourceFile
    var units: [2] SyntaxUnit
    files[0] = SourceFile.fromText("lib.swg", Provider)
    files[1] = SourceFile.fromText("app.swg", source)
    for i in 2
    {
        units[i].parse(ref files[i])
        Swag.require(not units[i].diagnostics.hasErrors())
    }

    let sources = [LoweringSource{file: ref files[0], syntax: ref units[0], module: 0}, LoweringSource{file: ref files[1], syntax: ref units[1], module: 1}]
    let modules = [LoweringModule{space: "Lib"}, LoweringModule{space: "App", needs: [0_u32]}]
    discard lowerSources(sources, {modules: modules})
    Swag.require(units[0].diagnostics.items.isEmpty())
    var result: String
    for ref item in units[1].diagnostics.items
    {
        let location = files[1].locationOf(item.start)
        result.appendFormat("%:% %: %\n", location.line, location.column, item.id.name(), item.message)
    }

    return result
}

// The address of a default value belongs to its module: no constant and no first value of a global of another one holds it.
#test
{
    let found = messagesOf(
        #raw """
        const Whole: Lib.Place = {}
        const Several: [2] Lib.Place = [Lib.Place{}]
        const View: [..] const Lib.Place = [Lib.Place{}]
        var g_Place: Lib.Place
        var g_Several: [2] Lib.Place
        var g_Outer: Lib.Outer
        var g_Caller: Lib.Caller
        var g_Either: Lib.Either
        struct Mine { first: s32; place: Lib.Place }
        var g_Mine: Mine
        #main
        {
            const local: Lib.Place = {}
            const implicit: Lib.Place
            global let kept: Lib.Place = {}
            discard kept
        }
        """)
    var wanted: String
    let places = ["2:26", "3:32", "4:36", "5:5", "6:5", "7:5", "8:5", "9:5", "11:5", "14:26", "15:17", "16:30"]
    let types  = ["Place", "Place", "Place", "Place", "Place", "Outer", "Caller", "Either", "Place", "Place", "Place", "Place"]
    for place, i in places
    {
        wanted.appendFormat("% sema_err_expr_not_const: expression needs a compile-time value, but the default value of the opaque type '%' holds an address that only its module gives\n",
                            place,
                            types[i])
    }

    Swag.require(found == wanted, found.toString())
}

// A text, a null pointer, a generic type, a type that shows its fields and a value that is not the default one are free.
#test
{
    let found = messagesOf(
        #raw """
        const Whole: Lib.Plain = {}
        var g_Plain: [2] Lib.Plain
        var g_Generic: Lib.Generic!{s32}
        var g_Open: Lib.Open
        const Other: Lib.Place = Lib.Place.none()
        struct Mine { place: Lib.Place }
        #main
        {
            let place: Lib.Place = {}
            var mine:  Mine
            var both:  [2] Lib.Place
            mine.place = {}
            Swag.require(place.isDefault() and mine.place.isDefault() and both[1].isDefault() and Whole.isDefault())
        }
        """)
    Swag.require(found == "", found.toString())
}
