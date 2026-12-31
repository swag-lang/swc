#global #[Swag.StrictSafety]
#global private

// A loop over a value without a name takes the `const` visit, whatever the other one gives.
#test
{
    let source =
        """
            struct Pair { v: [2] s32 }
            impl Pair
            {
                #[Swag.Macro]
                mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
                {
                    for i in 2 { let e = ref .v[i]
                        #inject(stmt, item = cast(*s32, e), index = i) }
                    Swag.print("written ")
                }
                #[Swag.Macro]
                mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
                {
                    for i in 2 { let e = ref .v[i]
                        #inject(stmt, item = cast(*const s32, e), index = i) }
                    Swag.print("read ")
                }
            }
            func make()->Pair => Pair{[1, 2]}
            #main
            {
                for ref x in make() { Swag.print(#typeof(x), deref x, " ") }
                for x in make() { Swag.print(#typeof(x), deref x, " ") }
                for ref x in (Pair{[3, 4]}) { Swag.print(#typeof(x), deref x, " ") }
                var pair = make()
                for ref x in pair { Swag.print(#typeof(x), deref x, " ") }
                let other = make()
                for ref x in other { Swag.print(#typeof(x), deref x, " ") }
            }
            """
    expectOutput(source,
                 "*const s321 *const s322 read *const s321 *const s322 read *const s323 *const s324 read *s321 *s322 written *const s321 *const s322 read ")
}
