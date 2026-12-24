#global private

func refresh() where locks Levels.Cache     // swc-expected-error {{sema_err_clause_level}}
{}
