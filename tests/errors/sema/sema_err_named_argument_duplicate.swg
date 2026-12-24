#global private

func pair!{T}(first: T, second: T)->T => first + second

#test { var r = pair(first: 1_s32, first: 2) }     // swc-expected-error {{sema_err_named_argument_duplicate}}
#test { var r = pair(1_s32, first: 2) }            // swc-expected-error {{argument 'first' is already specified in call to 'pair'}}
// swc-expected-note@-1 {{previous argument for 'first' is here}}

func groupedPair!{T}(first, second: T)->T => first + second
#test { var r = groupedPair(first: 1_s32, first: 2) }     // swc-expected-error {{sema_err_named_argument_duplicate}}

// A named argument cannot be specified more than once in the same call.
func Sum3(a: s32, b: s32, c: s32)->s32
{
    return a + b + c
}

#test { var r1 = Sum3(a: 1, a: 2, b: 3) }       // swc-expected-error {{sema_err_named_argument_duplicate}}
#test { var r2 = Sum3(b: 10, b: 20, c: 5) }     // swc-expected-error {{sema_err_named_argument_duplicate}}
#test { var r3 = Sum3(c: 7, b: 5, c: 9) }       // swc-expected-error {{sema_err_named_argument_duplicate}}
