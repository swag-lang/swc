#global private

struct A {}

func show(me) {}     // swc-expected-error {{sema_err_tok_outside_impl}}

interface I
{
    mtd print()
}

impl I for A
{
    mtd impl print() {}
}
