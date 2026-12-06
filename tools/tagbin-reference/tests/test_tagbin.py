import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import tagbin as t


class TagBinReferenceTests(unittest.TestCase):
    def test_crc32c_standard_check_value(self):
        self.assertEqual(t.crc32c(b"123456789"), 0xE3069283)

    def test_golden_wire_vector(self):
        vector = json.loads((ROOT / "golden_vectors.json").read_text())[0]
        expected = bytes.fromhex(vector["document_hex"])
        doc = t.Document(
            bytes.fromhex(vector["root_type_id_hex"]),
            vector["root_schema_version"],
            [t.RecordField(2, "hi"), t.RecordField(1, t.UInt(300))],
        )
        self.assertEqual(t.encode_document(doc), expected)
        decoded = t.decode_document(expected)
        self.assertEqual(decoded.type_id, bytes(range(16)))
        self.assertEqual(decoded.schema_version, 1)
        self.assertEqual(decoded.get(1), t.UInt(300))
        self.assertEqual(decoded.get(2), "hi")
        self.assertEqual(t.encode_document(decoded), expected)

    def test_packed_array_cross_language_golden(self):
        vector = json.loads((ROOT / "packed_golden_vectors.json").read_text())
        expected = bytes.fromhex(vector["document_hex"])
        doc = t.Document(bytes.fromhex(vector["root_type_id_hex"]), vector["root_schema_version"], [
            t.RecordField(1, [True, False, True]),
            t.RecordField(2, [-(1 << 63), -1, 0, 1, (1 << 63) - 1]),
            t.RecordField(3, [t.UInt(0), t.UInt(128), t.UInt((1 << 64) - 1)]),
            t.RecordField(4, [t.Float32(-0.0, 0x80000000), t.Float32(float("nan"), 0x7FC0BEEF)]),
            t.RecordField(5, [t.Float64(-0.0, 0x8000000000000000), t.Float64(float("nan"), 0x7FF800000000BEEF)]),
            t.RecordField(6, ["", "hello", "café"]),
        ])
        self.assertEqual(t.encode_document(doc), expected)
        reopened = t.decode_document(expected)
        self.assertEqual(t.encode_document(reopened), expected)

    def test_legacy_array_map_keys_relay_wire_until_mutated(self):
        legacy_key = t._node(t.ARRAY, t.encode_varuint(1) + t.encode_value(1))
        wire = t._node(t.MAP, t.encode_varuint(1) + legacy_key + t.encode_value("value"))
        decoded = t.decode_value(wire)
        self.assertEqual(t.encode_value(decoded), wire)
        self.assertIsInstance(decoded.entries[0][0], t.ArrayValue)

        decoded.entries[0][0].append(2)
        rewritten = t.encode_value(decoded)
        reopened = t.decode_value(rewritten)
        self.assertEqual(reopened.entries[0][0], [1, 2])
        self.assertEqual(t.encode_value(reopened), rewritten)

    def test_all_value_kinds_round_trip(self):
        nested_type = bytes.fromhex("102132435465768798a9bacbdcedfe0f")
        extension_type = bytes.fromhex("ffeeddccbbaa99887766554433221100")
        value = [
            None,
            False,
            True,
            -(1 << 63),
            (1 << 63) - 1,
            t.UInt(0),
            t.UInt((1 << 64) - 1),
            t.Float32(1.5),
            1.25,
            "UTF-8: café 🦀",
            b"\x00\xffopaque",
            t.MapValue.from_items([("z", 2), ("a", 1)]),
            t.Record(nested_type, 3, [t.RecordField(7, "nested")]),
            t.Extension(extension_type, 2, b"codec payload"),
            t.OpaqueValue(0xE4, b"future value"),
        ]
        encoded = t.encode_value(value)
        self.assertEqual(t.encode_value(t.decode_value(encoded)), encoded)

    def test_map_accepts_every_value_kind_as_a_canonical_key(self):
        nested_type = bytes.fromhex("102132435465768798a9bacbdcedfe0f")
        extension_type = bytes.fromhex("ffeeddccbbaa99887766554433221100")
        keys = [
            None,
            False,
            True,
            -9,
            t.UInt(9),
            t.Float32(1.25, 0x3FA00000),
            t.Float64(-2.5),
            "text key",
            b"\x00\xfe",
            [1, "array key"],
            t.MapValue.from_items([]),
            t.Record(nested_type, 2, [t.RecordField(1, "record key")]),
            t.Extension(extension_type, 3, b"extension key"),
            t.OpaqueValue(200, b"opaque key"),
        ]
        items = [(key, index) for index, key in enumerate(keys)]
        forward = t.MapValue.from_items(items)
        reverse = t.MapValue.from_items(reversed(items))

        encoded = t.encode_value(forward)
        self.assertEqual(t.encode_value(reverse), encoded)
        decoded = t.decode_value(encoded)
        self.assertEqual(t.encode_value(decoded), encoded)
        self.assertEqual(
            [t.encode_value(key) for key, _ in decoded.entries],
            sorted(t.encode_value(key) for key in keys),
        )

        vector = next(
            item
            for item in json.loads((ROOT / "golden_vectors.json").read_text())
            if item["name"] == "mixed-map-keys-all-value-kinds"
        )
        document = t.Document(
            bytes.fromhex(vector["root_type_id_hex"]),
            vector["root_schema_version"],
            [t.RecordField(1, forward)],
        )
        self.assertEqual(t.encode_document(document), bytes.fromhex(vector["document_hex"]))

        duplicate = t.MapValue.from_items([(t.UInt(42), None), (t.UInt(42), True)])
        with self.assertRaisesRegex(ValueError, "duplicate canonical keys"):
            t.encode_value(duplicate)

    def test_map_float_keys_preserve_ieee_wire_identity(self):
        keys = [
            t.Float32(0.0, 0x00000000),
            t.Float32(-0.0, 0x80000000),
            t.Float32(float("nan"), 0x7FC0BEEF),
            t.Float32(float("nan"), 0x7FC0CAFE),
            t.Float64(0.0, 0x0000000000000000),
            t.Float64(-0.0, 0x8000000000000000),
            t.Float64(float("nan"), 0x7FF800000000BEEF),
            t.Float64(float("nan"), 0x7FF800000000CAFE),
        ]
        items = [(key, index) for index, key in enumerate(keys)]
        encoded = t.encode_value(t.MapValue.from_items(items))
        reversed_items = t.MapValue.from_items(reversed(items))
        self.assertEqual(t.encode_value(reversed_items), encoded)

        decoded = t.decode_value(encoded)
        self.assertEqual(t.encode_value(decoded), encoded)
        decoded_keys = [t.encode_value(key) for key, _ in decoded.entries]
        self.assertEqual(decoded_keys, sorted(t.encode_value(key) for key in keys))

        vector = next(
            item
            for item in json.loads((ROOT / "golden_vectors.json").read_text())
            if item["name"] == "mixed-map-float-keys-ieee-bits"
        )
        document = t.Document(
            bytes.fromhex(vector["root_type_id_hex"]),
            vector["root_schema_version"],
            [t.RecordField(1, t.MapValue.from_items((key, index) for index, key in enumerate(keys)))],
        )
        self.assertEqual(t.encode_document(document), bytes.fromhex(vector["document_hex"]))

        duplicate_nan = t.Float32(float("nan"), 0x7FC0BEEF)
        duplicate = t.MapValue.from_items([(duplicate_nan, None), (duplicate_nan, True)])
        with self.assertRaisesRegex(ValueError, "duplicate canonical keys"):
            t.encode_value(duplicate)

    def test_packed_array_subtypes_and_fallback(self):
        golden = [
            ([True, False, True], "0e03000305"),
            ([-1, 0, 1], "0e050103010002"),
            ([t.UInt(1), t.UInt(128)], "0e050202018001"),
            ([t.Float32(1.0)], "0e0603010000803f"),
            ([1.0], "0e0a0401000000000000f03f"),
            (["a", "bc"], "0e0705020161026263"),
        ]
        for value, expected_hex in golden:
            with self.subTest(golden=expected_hex):
                self.assertEqual(t.encode_value(value).hex(), expected_hex)

        cases = [
            [True, False, True, True, False, False, True, False, True],
            [-(1 << 63), -1, 0, 1, (1 << 63) - 1],
            [t.UInt(0), t.UInt(127), t.UInt(128), t.UInt((1 << 64) - 1)],
            [t.Float32(-0.0), t.Float32(1.5)],
            [-0.0, 1.5],
            ["", "hello", "café 🦀"],
        ]
        for value in cases:
            with self.subTest(value=value):
                encoded = t.encode_value(value)
                self.assertEqual(encoded[0], t.PACKED_ARRAY)
                reopened = t.decode_value(encoded)
                self.assertEqual(t.encode_value(reopened), encoded)
                self.assertEqual(reopened, value)

        self.assertEqual(t.encode_value([])[0], t.ARRAY)
        self.assertEqual(t.encode_value([1, "one"])[0], t.ARRAY)
        self.assertEqual(t.encode_value([t.UInt(1), 1])[0], t.ARRAY)

    def test_packed_unknown_subtype_survives_opaque(self):
        raw = t._node(t.PACKED_ARRAY, b"\x9a\x01future packed payload")
        decoded = t.decode_value(raw)
        self.assertIsInstance(decoded, t.OpaqueValue)
        self.assertEqual(decoded.kind, t.PACKED_ARRAY)
        self.assertEqual(t.encode_value(decoded), raw)
        for invalid_payload in (b"\x9a", b"\x9a\x00", b"\x9a\x81\x00", b"\x9a\x80"):
            with self.subTest(payload=invalid_payload), self.assertRaises(t.FormatError):
                t.decode_value(t._node(t.PACKED_ARRAY, invalid_payload))
        with self.assertRaises(ValueError):
            t.encode_value(t.OpaqueValue(t.PACKED_ARRAY, b"\x00\x01\x00"))
        with self.assertRaises(ValueError):
            t.encode_value(t.OpaqueValue(t.PACKED_ARRAY, b"\x9a\x00"))

    def test_malformed_packed_arrays_fail(self):
        malformed = [
            t._node(t.PACKED_ARRAY, b""),  # no subtype or count
            t._node(t.PACKED_ARRAY, b"\x00\x00"),  # empty packed arrays are noncanonical
            t._node(t.PACKED_ARRAY, b"\x00\x01"),  # missing bool bitset
            t._node(t.PACKED_ARRAY, b"\x00\x01\x02"),  # nonzero bool padding
            t._node(t.PACKED_ARRAY, b"\x01\x01\x80"),  # truncated signed varint
            t._node(t.PACKED_ARRAY, b"\x03\x01\x00"),  # wrong f32 width
            t._node(t.PACKED_ARRAY, b"\x05\x01\x01\xff"),  # invalid UTF-8
            t._node(t.PACKED_ARRAY, b"\x05\x01\x00\x00"),  # trailing bytes
            t._node(t.PACKED_ARRAY, b"\x9a\x00"),  # unknown subtype still needs a nonzero count
        ]
        for wire in malformed:
            with self.subTest(wire=wire), self.assertRaises(t.FormatError):
                t.decode_value(wire)

        valid = t.encode_value([True, False])
        with self.assertRaises(t.FormatError):
            t.decode_value(valid, t.Limits(max_items=1))
        with self.assertRaises(t.FormatError):
            t.decode_value(valid, t.Limits(max_nodes=2))

    def test_packed_float_ieee_payload_bits_survive(self):
        cases = [
            t._node(t.PACKED_ARRAY, bytes.fromhex("03 02 0100807f efbec07f")),
            t._node(t.PACKED_ARRAY, bytes.fromhex("04 02 010000000000f07f efbe00000000f87f")),
        ]
        for wire in cases:
            with self.subTest(wire=wire):
                decoded = t.decode_value(wire)
                self.assertEqual(t.encode_value(decoded), wire)

    def test_unknown_fields_and_extensions_survive_edit(self):
        root_type = bytes(range(16))
        unknown_extension = t.Extension(bytes(reversed(range(16))), 29, b"opaque\x00\xff")
        original = t.Document(root_type, 8, [
            t.RecordField(1, "known"),
            t.RecordField(7, unknown_extension),
            t.RecordField(900, t.OpaqueValue(0xA1, b"future-kind")),
        ])
        encoded = t.encode_document(original)
        decoded = t.decode_document(encoded)
        untouched = {item.field_id: item.raw_value for item in decoded.fields if item.field_id != 1}
        decoded.set(1, "edited")
        rewritten = t.encode_document(decoded)
        reopened = t.decode_document(rewritten)
        self.assertEqual(reopened.get(1), "edited")
        self.assertEqual({item.field_id: item.raw_value for item in reopened.fields if item.field_id != 1}, untouched)
        self.assertEqual(t.encode_document(reopened), rewritten)

    def test_unknown_nested_field_survives_nested_record_edit(self):
        raw_unknown = t.encode_value(t.OpaqueValue(0xD0, b"future nested value"))
        inner = t.Record(bytes(range(16)), 1, [
            t.RecordField(2, "old"),
            t.RecordField(99, None, raw_value=raw_unknown),
        ])
        outer = t.Document(bytes(reversed(range(16))), 1, [t.RecordField(1, inner)])
        decoded = t.decode_document(t.encode_document(outer))
        updated_inner = decoded.get(1)
        before = updated_inner.fields[1].raw_value
        updated_inner.set(2, "new")
        decoded.set(1, updated_inner)
        result = t.decode_document(t.encode_document(decoded)).get(1)
        self.assertEqual(result.get(2), "new")
        self.assertEqual(result.fields[1].raw_value, before)

    def test_duplicate_or_unsorted_record_field_ids_fail(self):
        with self.assertRaises(ValueError):
            t.encode_document(t.Document(bytes(range(16)), 1, [t.RecordField(2, 1), t.RecordField(2, 2)]))
        fields = t.encode_varuint(2) + t.encode_varuint(2) + _field(1, t.encode_value(2)) + _field(1, t.encode_value(1))
        with self.assertRaises(t.FormatError):
            t.decode_document(_document_with_payload(fields))

    def test_noncanonical_varints_and_trailing_value_bytes_fail(self):
        with self.assertRaises(t.FormatError):
            t.decode_value(b"\x04\x02\x01\x00")
        with self.assertRaises(t.FormatError):
            t.decode_value(t.encode_value(3) + b"\x00")
        with self.assertRaises(t.FormatError):
            t.decode_value(b"\x03\x02\x80\x00")

    def test_malformed_value_payloads_fail(self):
        malformed = [
            b"\x00\x01\x00",  # Null must have no payload.
            b"\x05\x03\x00\x00\x00",  # F32 width.
            b"\x06\x07" + bytes(7),  # F64 width.
            b"\x07\x02\xc0\xaf",  # Invalid UTF-8.
            b"\x0c\x01\x00",  # Short extension header.
        ]
        for value in malformed:
            with self.subTest(value=value), self.assertRaises(t.FormatError):
                t.decode_value(value)

    def test_reserved_zero_type_ids_fail(self):
        with self.assertRaises(ValueError):
            t.encode_document(t.Document(bytes(16), 1, []))
        nested_record = bytearray(t.encode_value(t.Record(bytes(range(16)), 1, [])))
        nested_record[2:18] = bytes(16)
        with self.assertRaises(t.FormatError):
            t.decode_value(nested_record)
        extension = bytearray(t.encode_value(t.Extension(bytes(range(16)), 1, b"codec")))
        extension[2:18] = bytes(16)
        with self.assertRaises(t.FormatError):
            t.decode_value(extension)

    def test_future_value_kinds_are_retained_opaque(self):
        value = t.OpaqueValue(13, b"newly assigned by a future version")
        encoded = t.encode_value(value)
        decoded = t.decode_value(encoded)
        self.assertEqual(decoded.kind, 13)
        self.assertEqual(decoded.payload, b"newly assigned by a future version")
        self.assertEqual(t.encode_value(decoded), encoded)

    def test_document_header_and_payload_corruption_fail(self):
        valid = bytearray(t.encode_document(t.Document(bytes(range(16)), 1, [t.RecordField(1, "ok")])) )
        cases = []
        bad_magic = bytearray(valid)
        bad_magic[0] ^= 1
        cases.append(bad_magic)
        bad_version = bytearray(valid)
        bad_version[8] = 3
        cases.append(bad_version)
        bad_flags = bytearray(valid)
        bad_flags[12] = 1
        cases.append(bad_flags)
        bad_size = bytearray(valid)
        bad_size[36] ^= 1
        cases.append(bad_size)
        bad_crc = bytearray(valid)
        bad_crc[-1] ^= 1
        cases.append(bad_crc)
        bad_root_type = bytearray(valid)
        bad_root_type[16:32] = bytes(16)
        cases.append(bad_root_type)
        cases.append(valid[:-1])
        cases.append(valid + b"trailing")
        for document in cases:
            with self.subTest(document=bytes(document)), self.assertRaises(t.FormatError):
                t.decode_document(document)

    def test_future_minor_version_is_accepted_under_major_two(self):
        expected = t.Document(bytes(range(16)), 1, [t.RecordField(1, "ok")])
        encoded = bytearray(t.encode_document(expected))
        encoded[10] = 1
        self.assertEqual(t.decode_document(encoded), expected)

    def test_resource_limits_are_checked(self):
        nested = [1]
        for _ in range(8):
            nested = [nested]
        encoded = t.encode_document(t.Document(bytes(range(16)), 1, [t.RecordField(1, nested)]))
        with self.assertRaises(t.FormatError):
            t.decode_document(encoded, t.Limits(max_depth=4))
        with self.assertRaises(t.FormatError):
            t.decode_document(encoded, t.Limits(max_nodes=3))
        with self.assertRaises(t.FormatError):
            t.decode_document(encoded, t.Limits(max_document_bytes=len(encoded) - 1))

    def test_map_requires_canonical_order(self):
        # A map with keys in reverse encoded-byte order is rejected by the decoder.
        payload = t.encode_varuint(2) + t.encode_value("z") + t.encode_value(1) + t.encode_value("a") + t.encode_value(2)
        with self.assertRaises(t.FormatError):
            t.decode_value(t._node(t.MAP, payload))

        mixed_payload = (
            t.encode_varuint(2)
            + t.encode_value(t.UInt(1))
            + t.encode_value(None)
            + t.encode_value(None)
            + t.encode_value(None)
        )
        with self.assertRaises(t.FormatError):
            t.decode_value(t._node(t.MAP, mixed_payload))

        duplicate_nan = t.encode_value(t.Float32(float("nan"), 0x7FC0BEEF))
        duplicate_float_payload = (
            t.encode_varuint(2)
            + duplicate_nan
            + t.encode_value(None)
            + duplicate_nan
            + t.encode_value(None)
        )
        with self.assertRaises(t.FormatError):
            t.decode_value(t._node(t.MAP, duplicate_float_payload))


def _field(field_id: int, wire: bytes) -> bytes:
    return t.encode_varuint(field_id) + t.encode_varuint(len(wire)) + wire


def _document_with_payload(payload: bytes) -> bytes:
    header = t.HEADER.pack(t.MAGIC, t.MAJOR, t.MINOR, 0, bytes(range(16)), 1, len(payload), t.crc32c(payload))
    return header + payload


if __name__ == "__main__":
    unittest.main()
