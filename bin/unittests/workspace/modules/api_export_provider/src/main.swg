const PRIVATE_VALUE    = 99
public const DEP_VALUE = 7

public func depFutureExport()->s32
{
    return DEP_VALUE
}

public func depGenericIdentity!{T}(value: T)->T => value

// Provides an imported generic `create` overload family for workspace regression coverage.
public struct DepOverloadWnd {}

public impl DepOverloadWnd
{
    // Resolves the imported generic overload family without a position.
    #[Swag.Inline]
    func create!{T}(parent: maybe *DepOverloadWnd = null, id: maybe string = null, hook: maybe func||() = null)->maybe *T => create!{T}(parent, "", {}, id, hook)

    // Resolves the imported generic overload family at `position`.
    #[Swag.Inline]
    func create!{T}(parent: maybe *DepOverloadWnd, position: DepOverloadWnd, id: maybe string = null, hook: maybe func||() = null)->maybe *T => create!{T}(parent, "", position, id, hook)

    // Returns no window from the fully specified imported generic overload.
    func create!{T}(parent: maybe *DepOverloadWnd, name: maybe string, position: DepOverloadWnd, id: maybe string = null, hook: maybe func||() = null)->maybe *T => null
}
