#global #[Swag.StrictSafety]
using Core

// The reason of a short function covers what follows '=>', whatever stands before its name.

struct Head
{
    first: u16
}

#[Swag.Trusted("The bytes of a head start with its first number")]
private func bytesOf(head: *const Head)->*const u16 => cast(*const u16, cast(*const void, head))

#[Swag.Trusted("The bytes of a head start with its first number")]
internal func bytesOfOther(head: *const Head)->*const u16 => cast(*const u16, cast(*const void, head))

#[Swag.Trusted("It gives back what it received")]
private func same(head: *const Head)->*const Head => head

// Wrong: the reason of another function says nothing here.
private func bytesUntrusted(head: *const Head)->*const u16 => cast(*const u16, cast(*const void, head))     // swc-expected-error {{strict_err_untrusted_operation}}

internal func reads(head: *const Head)->u32 => cast(u32, deref bytesOf(head)) + same(head).first + deref bytesOfOther(head) + deref bytesUntrusted(head)
