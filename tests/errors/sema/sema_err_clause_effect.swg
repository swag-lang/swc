#global private

func one() where never sleeps     // swc-expected-error {{sema_err_clause_effect}}
{}

func two() where never touches paper     // swc-expected-error {{sema_err_clause_effect}}
{}
