#global #[Swag.StrictSafety]
#global private
using Core

// An enum holds only the values that its type gives it, so that a `switch` can name each of them. Reading a number as one needs trust.

enum Color: u8 { Red, Green, Blue }

#[Swag.EnumFlags]
enum Bits: u8 { A, B }

func ofNumber(n: u8)->Color => cast #bit(Color, n)     // swc-expected-error {{strict_err_untrusted_operation}}

func ofNoMember()->Color => cast #bit(Color, 99_u8)     // swc-expected-error {{strict_err_untrusted_operation}}

// Right.
func ofMember()->Color => cast #bit(Color, 2_u8)

func ofFlags(n: u8)->Bits => cast #bit(Bits, n)

func toNumber(c: Color)->u8 => cast #bit(u8, c)
