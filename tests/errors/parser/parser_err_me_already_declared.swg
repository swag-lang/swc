#global private

// 'mtd' declares its receiver: writing it again is reported.
struct S { x: s32 }

impl S
{
    mtd a(me) {}                          // swc-expected-error {{parser_err_me_already_declared}}
    mtd b(const me) {}                    // swc-expected-error {{parser_err_me_already_declared}}
    mtd const c(me) {}                    // swc-expected-error {{parser_err_me_already_declared}}
    mtd d(me, x: s32) {}                  // swc-expected-error {{parser_err_me_already_declared}}
    mtd e!{T}(me, x: T) {}                // swc-expected-error {{parser_err_me_already_declared}}
}

interface I
{
    mtd f(me)     // swc-expected-error {{parser_err_me_already_declared}}
}

impl I for S
{
    mtd impl f(me) {}     // swc-expected-error {{parser_err_me_already_declared}}
}
