#global #[Swag.StrictSafety]
#global private

// Nothing in its module believes the fields of a structure of the system: the trusted block that gives it answers for them.
func fillsGiven(p: *GivenPart) { p.givenCount = 9 }
func fillsTaken(p: *TakenPart) { p.takenCount = 9 }     // swc-expected-error {{strict_err_untrusted_operation}}
func makesGiven()->GivenPart => {null, 9}
func makesTaken()->TakenPart => {null, 9}     // swc-expected-error {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}}
