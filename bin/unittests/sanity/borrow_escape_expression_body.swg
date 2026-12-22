#global private

// An expression body returns its value, so it cannot lend the function's own storage, whether the
// return type is written or taken from the body.

func escapeDeclared(values: [4] s32)->[..] const s32 => values     // swc-expected-error {{sanity_err_borrow_escape}}
func escapeInferred(values: [4] s32) => ref values     // swc-expected-error {{sanity_err_borrow_escape}}

#test
{
    let declared = func(values: [4] s32)->[..] const s32 => values     // swc-expected-error {{sanity_err_borrow_escape}}
    discard declared
}

#test
{
    let inferred = func(values: [4] s32) => ref values     // swc-expected-error {{sanity_err_borrow_escape}}
    discard inferred
}

#test
{
    let closure = func||(values: [4] s32)->[..] const s32 => values     // swc-expected-error {{sanity_err_borrow_escape}}
    discard closure
}

// A borrow of the caller's storage goes back to it.
func lendDeclared(values: *[4] s32)->*s32 => ref (deref values)[1]
func lendInferred(values: *[4] s32)       => ref (deref values)[1]

#test
{
    var values: [4] s32 = [1, 2, 3, 4]
    let lend = func(storage: *[4] s32)->*s32 => ref (deref storage)[1]
    Swag.require(deref lendDeclared(ref values) == 2)
    Swag.require(deref lendInferred(ref values) == 2)
    Swag.require(deref lend(ref values) == 2)
}
