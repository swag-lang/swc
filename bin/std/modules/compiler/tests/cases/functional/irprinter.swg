#test
{
    var module: IrModule
    module.data.resize(16)
    module.relocations.add(IrRelocation{8, true, 0})
    addHost(ref module, "print", null, .I32, [.I64, .F64])
    discard addFib(ref module)

    var b    = IrWriter.start(ref module, "other", .Void, [.I64, .F32])
    let slot = b.op(.SlotAddress, .I64, b.slot(8), imm: 4)
    let wide = b.op(.Load, .I64, 0, imm: Swag.U64.Max)
    b.store(.I32, slot, b.op(.Truncate, .I32, wide))
    b.store(.F32, 0, b.op(.MulF, .F32, 1, b.float32(0.5)), 12)
    discard b.op(.Select, .I64, 0, wide, b.integer(.I8, -1))
    discard b.op(.MulAddF, .F32, 1, 1, 1)
    b.emit({op: .MemZero, dst: NoValue, a: 0, imm: 32})
    b.trap(.Bounds)

    const Expected = """host 0 print(I64, F64)->I32
                        data 16 bytes
                            [8] = address of function 0
                        func fib(v0: I64)->I64
                        {
                            b0:
                                v1 = Const.I64 2
                                v2 = LtS.I64 v0, v1
                                Branch v2, b2, b1
                            b1:
                                v3 = Const.I64 1
                                v4 = Sub.I64 v0, v3
                                v5 = Call.I64 fib(v4)
                                v6 = Const.I64 2
                                v7 = Sub.I64 v0, v6
                                v8 = Call.I64 fib(v7)
                                v9 = Add.I64 v5, v8
                                Return.I64 v9
                            b2:
                                Return.I64 v0
                        }
                        func other(v0: I64, v1: F32)->Void
                        {
                            slot 0 size 8 align 8
                            b0:
                                v2 = SlotAddress.I64 slot 0 + 4
                                v3 = Load.I64 [v0 - 1]
                                v4 = Truncate.I32 v3.I64
                                Store.I32 [v2], v4
                                v5 = Const.F32 0.5
                                v6 = MulF.F32 v1, v5
                                Store.F32 [v0 + 12], v6
                                v7 = Const.I8 -1
                                v8 = Select.I64 v7 ? v0 : v3
                                v9 = MulAddF.F32 v1 * v1 + v1
                                MemZero [v0], 32 bytes
                                Trap Bounds
                        }
                        """
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(printModule(ref module) == Expected)
}
