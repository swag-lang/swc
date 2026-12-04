"""Independent, standard-library-only reference implementation of draft TagBin v2."""

from __future__ import annotations

from dataclasses import dataclass, field
import struct
import uuid
from typing import Any, Iterable


MAGIC = b"SWAGTB2\0"
MAJOR = 2
MINOR = 0
HEADER = struct.Struct("<8sHHI16sIQI")
HEADER_SIZE = HEADER.size

NULL = 0
FALSE = 1
TRUE = 2
SINT = 3
UINT = 4
F32 = 5
F64 = 6
UTF8 = 7
BYTES = 8
ARRAY = 9
MAP = 10
RECORD = 11
EXTENSION = 12
FIRST_OPAQUE_KIND = 13


class FormatError(ValueError):
    """The document is malformed or violates a canonical encoding rule."""


@dataclass(frozen=True)
class Limits:
    max_document_bytes: int = 256 * 1024 * 1024
    max_value_bytes: int = 64 * 1024 * 1024
    max_items: int = 1_000_000
    max_nodes: int = 4_000_000
    max_depth: int = 128
    max_string_bytes: int = 16 *  1024 * 1024


@dataclass(frozen=True)
class UInt:
    value: int


@dataclass(frozen=True)
class Float32:
    value: float


@dataclass(frozen=True)
class MapValue:
    entries: tuple[tuple[Any, Any], ...]

    @classmethod
    def from_items(cls, items: Iterable[tuple[Any, Any]]) -> "MapValue":
        return cls(tuple(items))


@dataclass
class RecordField:
    field_id: int
    value: Any
    raw_value: bytes | None = field(default=None, repr=False, compare=False)


@dataclass
class Record:
    type_id: bytes
    schema_version: int
    fields: list[RecordField]

    def get(self, field_id: int) -> Any:
        for item in self.fields:
            if item.field_id == field_id:
                return item.value
        raise KeyError(field_id)

    def set(self, field_id: int, value: Any) -> None:
        if not 1 <= field_id <= 0xFFFFFFFF:
            raise ValueError("field id must be in [1, 2^32-1]")
        for item in self.fields:
            if item.field_id == field_id:
                item.value = value
                item.raw_value = None
                return
        self.fields.append(RecordField(field_id, value))


@dataclass(frozen=True)
class Extension:
    type_id: bytes
    schema_version: int
    data: bytes
    raw_node: bytes | None = field(default=None, repr=False, compare=False)


@dataclass(frozen=True)
class OpaqueValue:
    kind: int
    payload: bytes
    raw_node: bytes | None = field(default=None, repr=False, compare=False)


def type_id_bytes(value: bytes | str | uuid.UUID) -> bytes:
    if isinstance(value, uuid.UUID):
        result = value.bytes
    elif isinstance(value, str):
        result = uuid.UUID(value).bytes
    else:
        result = bytes(value)
    if len(result) != 16:
        raise ValueError("type id must contain exactly 16 bytes")
    if not any(result):
        raise ValueError("all-zero type id is reserved")
    return result


def encode_varuint(value: int) -> bytes:
    if not 0 <= value <= 0xFFFFFFFFFFFFFFFF:
        raise ValueError("varuint is outside u64 range")
    result = bytearray()
    while value >= 0x80:
        result.append((value & 0x7F) | 0x80)
        value >>= 7
    result.append(value)
    return bytes(result)


def decode_varuint(data: memoryview, offset: int, end: int) -> tuple[int, int]:
    value = 0
    start = offset
    for index in range(10):
        if offset >= end:
            raise FormatError("truncated varuint")
        byte = data[offset]
        offset += 1
        if index == 9 and byte > 1:
            raise FormatError("varuint exceeds u64 range")
        value |= (byte & 0x7F) << (7 * index)
        if byte < 0x80:
            if offset - start != len(encode_varuint(value)):
                raise FormatError("noncanonical varuint")
            return value, offset
    raise FormatError("varuint exceeds ten bytes")


def crc32c(data: bytes | memoryview) -> int:
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82F63B78 if crc & 1 else 0)
    return crc ^ 0xFFFFFFFF


def _node(kind: int, payload: bytes) -> bytes:
    if not 0 <= kind <= 0xFF:
        raise ValueError("value kind must fit in one byte")
    return bytes((kind,)) + encode_varuint(len(payload)) + payload


def _encode_record_payload(value: Record, nested: bool) -> bytes:
    type_id = type_id_bytes(value.type_id)
    if not 0 <= value.schema_version <= 0xFFFFFFFF:
        raise ValueError("schema version must fit in u32")
    if len(value.fields) > 1_000_000:
        raise ValueError("record has too many fields")
    fields = sorted(value.fields, key=lambda item: item.field_id)
    result = bytearray()
    if nested:
        result.extend(type_id)
        result.extend(encode_varuint(value.schema_version))
    result.extend(encode_varuint(len(fields)))
    previous = 0
    for item in fields:
        if not 1 <= item.field_id <= 0xFFFFFFFF or item.field_id <= previous:
            raise ValueError("record field ids must be unique and in [1, 2^32-1]")
        previous = item.field_id
        wire = item.raw_value if item.raw_value is not None else encode_value(item.value)
        result.extend(encode_varuint(item.field_id))
        result.extend(encode_varuint(len(wire)))
        result.extend(wire)
    return bytes(result)


def encode_value(value: Any) -> bytes:
    if value is None:
        return _node(NULL, b"")
    if value is False:
        return _node(FALSE, b"")
    if value is True:
        return _node(TRUE, b"")
    if isinstance(value, UInt):
        return _node(UINT, encode_varuint(value.value))
    if isinstance(value, int):
        if not -(1 << 63) <= value < (1 << 63):
            raise ValueError("signed integer is outside s64 range")
        zigzag = (value << 1) ^ (value >> 63)
        return _node(SINT, encode_varuint(zigzag))
    if isinstance(value, Float32):
        return _node(F32, struct.pack("<f", value.value))
    if isinstance(value, float):
        return _node(F64, struct.pack("<d", value))
    if isinstance(value, str):
        encoded = value.encode("utf-8", "strict")
        return _node(UTF8, encoded)
    if isinstance(value, (bytes, bytearray, memoryview)):
        return _node(BYTES, bytes(value))
    if isinstance(value, (list, tuple)):
        payload = bytearray(encode_varuint(len(value)))
        for item in value:
            payload.extend(encode_value(item))
        return _node(ARRAY, bytes(payload))
    if isinstance(value, MapValue):
        entries = value.entries
        keyed = [(encode_value(key), key, item) for key, item in entries]
        keyed.sort(key=lambda entry: entry[0])
        for index in range(1, len(keyed)):
            if keyed[index - 1][0] == keyed[index][0]:
                raise ValueError("map contains duplicate canonical keys")
        payload = bytearray(encode_varuint(len(keyed)))
        for key_wire, _, item in keyed:
            payload.extend(key_wire)
            payload.extend(encode_value(item))
        return _node(MAP, bytes(payload))
    if isinstance(value, dict):
        return encode_value(MapValue(tuple(value.items())))
    if isinstance(value, Record):
        return _node(RECORD, _encode_record_payload(value, nested=True))
    if isinstance(value, Extension):
        if value.raw_node is not None:
            return value.raw_node
        if not 0 <= value.schema_version <= 0xFFFFFFFF:
            raise ValueError("extension schema version must fit in u32")
        payload = type_id_bytes(value.type_id) + encode_varuint(value.schema_version) + bytes(value.data)
        return _node(EXTENSION, payload)
    if isinstance(value, OpaqueValue):
        if value.kind < FIRST_OPAQUE_KIND:
            raise ValueError("opaque kinds must be in the unassigned range 13..255")
        if value.raw_node is not None:
            return value.raw_node
        return _node(value.kind, bytes(value.payload))
    raise TypeError(f"unsupported TagBin v2 value: {type(value).__name__}")


class _Decoder:
    def __init__(self, data: bytes | memoryview, limits: Limits):
        self.data = memoryview(data)
        self.limits = limits
        self.nodes = 0

    def _count_node(self, depth: int) -> None:
        self.nodes += 1
        if self.nodes > self.limits.max_nodes:
            raise FormatError("node count exceeds configured limit")
        if depth > self.limits.max_depth:
            raise FormatError("nesting depth exceeds configured limit")

    def value(self, offset: int, end: int, depth: int = 1) -> tuple[Any, int]:
        self._count_node(depth)
        start = offset
        if offset >= end:
            raise FormatError("missing value kind")
        kind = self.data[offset]
        offset += 1
        payload_size, offset = decode_varuint(self.data, offset, end)
        if payload_size > self.limits.max_value_bytes:
            raise FormatError("value exceeds configured byte limit")
        payload_start = offset
        payload_end = offset + payload_size
        if payload_end > end:
            raise FormatError("truncated value payload")
        payload = self.data[payload_start:payload_end]
        raw = bytes(self.data[start:payload_end])

        if kind in (NULL, FALSE, TRUE):
            if payload_size != 0:
                raise FormatError("null and boolean values must have empty payloads")
            result = None if kind == NULL else kind == TRUE
        elif kind == SINT:
            encoded, consumed = decode_varuint(payload, 0, payload_size)
            if consumed != payload_size or encoded > 0xFFFFFFFFFFFFFFFF:
                raise FormatError("invalid signed integer payload")
            result = (encoded >> 1) ^ -(encoded & 1)
        elif kind == UINT:
            result, consumed = decode_varuint(payload, 0, payload_size)
            if consumed != payload_size:
                raise FormatError("invalid unsigned integer payload")
            result = UInt(result)
        elif kind == F32:
            if payload_size != 4:
                raise FormatError("f32 payload must be four bytes")
            result = Float32(struct.unpack("<f", payload)[0])
        elif kind == F64:
            if payload_size != 8:
                raise FormatError("f64 payload must be eight bytes")
            result = struct.unpack("<d", payload)[0]
        elif kind == UTF8:
            if payload_size > self.limits.max_string_bytes:
                raise FormatError("string exceeds configured byte limit")
            try:
                result = bytes(payload).decode("utf-8", "strict")
            except UnicodeDecodeError as error:
                raise FormatError("string is not valid UTF-8") from error
        elif kind == BYTES:
            result = bytes(payload)
        elif kind == ARRAY:
            count, cursor = decode_varuint(payload, 0, payload_size)
            if count > self.limits.max_items:
                raise FormatError("array item count exceeds configured limit")
            items = []
            for _ in range(count):
                item, cursor = self.value(payload_start + cursor, payload_end, depth + 1)
                items.append(item)
                cursor -= payload_start
            if cursor != payload_size:
                raise FormatError("array payload contains trailing bytes")
            result = items
        elif kind == MAP:
            count, cursor = decode_varuint(payload, 0, payload_size)
            if count > self.limits.max_items:
                raise FormatError("map item count exceeds configured limit")
            items: list[tuple[Any, Any]] = []
            previous_key_wire: bytes | None = None
            for _ in range(count):
                absolute = payload_start + cursor
                key, after_key = self.value(absolute, payload_end, depth + 1)
                key_wire = bytes(self.data[absolute:after_key])
                if previous_key_wire is not None and key_wire <= previous_key_wire:
                    raise FormatError("map keys are duplicated or not canonically ordered")
                previous_key_wire = key_wire
                cursor = after_key - payload_start
                item, after_item = self.value(payload_start + cursor, payload_end, depth + 1)
                cursor = after_item - payload_start
                items.append((key, item))
            if cursor != payload_size:
                raise FormatError("map payload contains trailing bytes")
            result = MapValue(tuple(items))
        elif kind == RECORD:
            result = self._record(payload_start, payload_end, depth, nested=True)
        elif kind == EXTENSION:
            if payload_size < 17:
                raise FormatError("extension payload is too short")
            type_id = bytes(payload[:16])
            if not any(type_id):
                raise FormatError("all-zero extension type id is reserved")
            version, cursor = decode_varuint(payload, 16, payload_size)
            if version > 0xFFFFFFFF:
                raise FormatError("extension schema version exceeds u32")
            result = Extension(type_id, version, bytes(payload[cursor:]), raw_node=raw)
        else:
            result = OpaqueValue(kind, bytes(payload), raw_node=raw)
        return result, payload_end

    def _record(self, start: int, end: int, depth: int, nested: bool) -> Record:
        offset = start
        if nested:
            if end - offset < 16:
                raise FormatError("nested record has no complete type id")
            record_type_id = bytes(self.data[offset:offset + 16])
            if not any(record_type_id):
                raise FormatError("all-zero record type id is reserved")
            offset += 16
            schema_version, offset = decode_varuint(self.data, offset, end)
            if schema_version > 0xFFFFFFFF:
                raise FormatError("record schema version exceeds u32")
        else:
            raise AssertionError("root records are parsed by decode_document")
        count, offset = decode_varuint(self.data, offset, end)
        if count > self.limits.max_items:
            raise FormatError("record field count exceeds configured limit")
        fields: list[RecordField] = []
        previous_id = 0
        for _ in range(count):
            field_id, offset = decode_varuint(self.data, offset, end)
            if not 1 <= field_id <= 0xFFFFFFFF or field_id <= previous_id:
                raise FormatError("record field ids must be unique, nonzero, and sorted")
            previous_id = field_id
            wire_size, offset = decode_varuint(self.data, offset, end)
            if wire_size > self.limits.max_value_bytes or offset + wire_size > end:
                raise FormatError("record field wire payload is truncated or too large")
            wire_start = offset
            value, value_end = self.value(offset, offset + wire_size, depth + 1)
            if value_end != offset + wire_size:
                raise FormatError("record field contains trailing bytes")
            fields.append(RecordField(field_id, value, bytes(self.data[wire_start:value_end])))
            offset = value_end
        if offset != end:
            raise FormatError("record payload contains trailing bytes")
        return Record(record_type_id, schema_version, fields)

    def root_record(self, payload_start: int, payload_end: int) -> list[RecordField]:
        offset = payload_start
        count, offset = decode_varuint(self.data, offset, payload_end)
        if count > self.limits.max_items:
            raise FormatError("root field count exceeds configured limit")
        fields: list[RecordField] = []
        previous_id = 0
        for _ in range(count):
            field_id, offset = decode_varuint(self.data, offset, payload_end)
            if not 1 <= field_id <= 0xFFFFFFFF or field_id <= previous_id:
                raise FormatError("root field ids must be unique, nonzero, and sorted")
            previous_id = field_id
            wire_size, offset = decode_varuint(self.data, offset, payload_end)
            if wire_size > self.limits.max_value_bytes or offset + wire_size > payload_end:
                raise FormatError("root field wire payload is truncated or too large")
            wire_start = offset
            value, value_end = self.value(offset, offset + wire_size)
            if value_end != offset + wire_size:
                raise FormatError("root field contains trailing bytes")
            fields.append(RecordField(field_id, value, bytes(self.data[wire_start:value_end])))
            offset = value_end
        if offset != payload_end:
            raise FormatError("root payload contains trailing bytes")
        return fields


@dataclass
class Document:
    type_id: bytes
    schema_version: int
    fields: list[RecordField]

    def get(self, field_id: int) -> Any:
        for item in self.fields:
            if item.field_id == field_id:
                return item.value
        raise KeyError(field_id)

    def set(self, field_id: int, value: Any) -> None:
        if not 1 <= field_id <= 0xFFFFFFFF:
            raise ValueError("field id must be in [1, 2^32-1]")
        for item in self.fields:
            if item.field_id == field_id:
                item.value = value
                item.raw_value = None
                return
        self.fields.append(RecordField(field_id, value))


def encode_document(document: Document) -> bytes:
    if not 0 <= document.schema_version <= 0xFFFFFFFF:
        raise ValueError("root schema version must fit in u32")
    payload = bytearray()
    fields = sorted(document.fields, key=lambda item: item.field_id)
    payload.extend(encode_varuint(len(fields)))
    previous = 0
    for item in fields:
        if not 1 <= item.field_id <= 0xFFFFFFFF or item.field_id <= previous:
            raise ValueError("root field ids must be unique and in [1, 2^32-1]")
        previous = item.field_id
        wire = item.raw_value if item.raw_value is not None else encode_value(item.value)
        payload.extend(encode_varuint(item.field_id))
        payload.extend(encode_varuint(len(wire)))
        payload.extend(wire)
    payload_bytes = bytes(payload)
    header = HEADER.pack(
        MAGIC,
        MAJOR,
        MINOR,
        0,
        type_id_bytes(document.type_id),
        document.schema_version,
        len(payload_bytes),
        crc32c(payload_bytes),
    )
    return header + payload_bytes


def decode_document(data: bytes | bytearray | memoryview, limits: Limits = Limits()) -> Document:
    source = memoryview(data)
    if len(source) > limits.max_document_bytes:
        raise FormatError("document exceeds configured byte limit")
    if len(source) < HEADER_SIZE:
        raise FormatError("truncated document header")
    magic, major, minor, flags, root_type, schema_version, payload_size, checksum = HEADER.unpack_from(source)
    if magic != MAGIC:
        raise FormatError("invalid TagBin v2 magic")
    if major != MAJOR or minor > MINOR:
        raise FormatError("unsupported TagBin version")
    if flags != 0:
        raise FormatError("unsupported document flags")
    if not any(root_type):
        raise FormatError("all-zero root type id is reserved")
    if payload_size > limits.max_document_bytes - HEADER_SIZE:
        raise FormatError("root payload exceeds configured byte limit")
    if HEADER_SIZE + payload_size != len(source):
        raise FormatError("declared root payload length does not match document size")
    payload = source[HEADER_SIZE:]
    if crc32c(payload) != checksum:
        raise FormatError("root payload CRC-32C mismatch")
    decoder = _Decoder(payload, limits)
    fields = decoder.root_record(0, len(payload))
    return Document(bytes(root_type), schema_version, fields)


def decode_value(data: bytes | bytearray | memoryview, limits: Limits = Limits()) -> Any:
    source = memoryview(data)
    if len(source) > limits.max_value_bytes:
        raise FormatError("value exceeds configured byte limit")
    decoder = _Decoder(source, limits)
    result, end = decoder.value(0, len(source))
    if end != len(source):
        raise FormatError("trailing bytes after value")
    return result
