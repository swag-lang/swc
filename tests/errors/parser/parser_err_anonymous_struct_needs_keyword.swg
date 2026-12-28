#global private

var dimensions: {width, height: s32} // swc-expected-error {{parser_err_anonymous_struct_needs_keyword}}
func origin()->{x, y: s32} => {0, 0} // swc-expected-error {{parser_err_anonymous_struct_needs_keyword}}
alias Area = {width, height: s32} // swc-expected-error {{parser_err_anonymous_struct_needs_keyword}}
