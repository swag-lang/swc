import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import tagbin_v2 as t


class TagBinV2ReferenceTests(unittest.TestCase):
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


def _field(field_id: int, wire: bytes) -> bytes:
    return t.encode_varuint(field_id) + t.encode_varuint(len(wire)) + wire


def _document_with_payload(payload: bytes) -> bytes:
    header = t.HEADER.pack(t.MAGIC, t.MAJOR, t.MINOR, 0, bytes(range(16)), 1, len(payload), t.crc32c(payload))
    return header + payload


if __name__ == "__main__":
    unittest.main()
