#global private

struct A { a: s32; b: bool } // swc-expected-error {{parser_err_member_semicolon}}
interface I { mtd a(); mtd b() } // swc-expected-error {{parser_err_member_semicolon}}
enum E { A; B } // swc-expected-error {{parser_err_member_semicolon}}
