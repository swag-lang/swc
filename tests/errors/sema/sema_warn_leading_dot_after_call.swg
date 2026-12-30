#global private

struct Product { touches: s32 }
impl Product
{
    mtd ping() { .touches += 10 }
}

struct Builder { touches: s32, product: Product }
impl Builder
{
    mtd make()->*Product => ref .product
    mtd const makeReadOnly()->*const Product => ref .product
    mtd ping() { .touches += 1 }

    mtd sameIndent()->s32
    {
        let product = .make()
        .ping()     // swc-expected-warning {{sema_warn_leading_dot_after_call}}
        return product.touches
    }

    #[Swag.Warning("sema_warn_leading_dot_after_call", .Disable)]
    mtd disabled()->s32
    {
        let product = .make()
        .ping()
        return product.touches
    }

    #[Swag.Warning("sema_warn_leading_dot_after_call", .Error)]
    mtd promoted()->s32
    {
        let product = .make()
        .ping()     // swc-expected-error {{sema_warn_leading_dot_after_call}}
        return product.touches
    }

    mtd differentReceivers()->s32
    {
        let first = .make()
        me.ping()
        first.ping()
        return first.touches
    }

    mtd oneReceiver()->s32
    {
        let product = .makeReadOnly()
        .ping()
        return product.touches
    }

    mtd separated()->s32
    {
        let first = .make()

        .ping()
        let second = .make()     // An inline comment separates this initializer.
        .ping()
        let third = ref me.product
        .ping()
        return first.touches + second.touches + third.touches
    }
}

struct Link { touches: s32, next: maybe *Link }
impl Link
{
    #[Swag.Discardable]
    mtd advance()->*Link
    {
        .touches += 1
        return .next orelse return me
    }

    mtd sameMethod()->s32
    {
        let next = .advance()
        .advance()     // swc-expected-warning {{sema_warn_leading_dot_after_call}}
        return next.touches
    }

    mtd joined()->s32
    {
        let next = .advance().
                    advance()
        return next.touches
    }
}
