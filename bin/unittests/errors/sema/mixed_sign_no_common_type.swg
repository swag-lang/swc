#global private

func mixedSigned8(a: s8, b: u64)->u64      => a + b                // swc-expected-error {{sema_err_binary_operand_type}}
func mixedSigned16(a: s16, b: u64)->u64    => a + b                // swc-expected-error {{sema_err_binary_operand_type}}
func mixedSigned32(a: s32, b: u64)->u64    => a + b                // swc-expected-error {{sema_err_binary_operand_type}}
func mixedSigned64(a: s64, b: u64)->u64    => a + b                // swc-expected-error {{sema_err_binary_operand_type}}
func compareSigned64(a: s64, b: u64)->bool => a < b                // swc-expected-error {{sema_err_binary_operand_type}}
func bitwiseSigned64(a: s64, b: u64)->u64  => a | b                // swc-expected-error {{sema_err_binary_operand_type}}
func compareLiteralS8U64()->bool           => 1_s8 == 1_u64        // swc-expected-error {{sema_err_binary_operand_type}}
func compareLiteralS64U64()->bool          => 0_s64 == 0_u64       // swc-expected-error {{sema_err_binary_operand_type}}

func compoundAssignmentRejectsOutOfRange(value: s8)->s8
{
    var target = value
    target += 255_u8     // swc-expected-error {{sema_err_signed_unsigned}}
    return target
}
