#global public
#global namespace QualifiedGenericCrossFile

#[Swag.ConstExpr]
func useLater!{T}(value: T)->T => QualifiedGenericCrossFile.later(value)

#[Swag.ConstExpr]
func later(value: s32)->s32 => value + 1
