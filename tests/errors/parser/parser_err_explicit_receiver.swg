#global private

struct Point { x: s32 }

impl Point
{
    func a(me)->s32 => me.x            // swc-expected-error {{parser_err_explicit_receiver}}
    func b(const me, n: s32)->s32 => me.x + n // swc-expected-error {{parser_err_explicit_receiver}}
    func c(n: s32, me)->s32 => me.x + n // swc-expected-error {{parser_err_explicit_receiver}}
}
