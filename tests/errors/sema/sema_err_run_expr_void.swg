#global private

func noValue() {}

#test
{
    const V = #run noValue()     // swc-expected-error {{sema_err_run_expr_void}}
}
