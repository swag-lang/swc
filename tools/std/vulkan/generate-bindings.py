#!/usr/bin/env python3
"""Generate the raw Vulkan bindings of Gpu (`Gpu.Vulkan`) from the Khronos registry.

The registry is pinned by tag and SHA-256. Without --registry, the script downloads `vk.xml`
for the pinned tag from the KhronosGroup/Vulkan-Docs repository and checks its hash before use.

    python3 tools/std/vulkan/generate-bindings.py [--registry vk.xml] [--output std/modules/gpu/src/vulkan/api]

The selection is the list of FEATURES and EXTENSIONS below. Each declaration is written to the
file of the first selected feature that requires it: one file per core version
(`vulkan.1.0.swg` ...), one per extension vendor (`vulkan.khr.swg`, `vulkan.ext.swg`). The
dispatch tables go to `dispatch.swg`, and the C layout of every struct, as computed here, to the
test file `std/modules/gpu/tests/cases/functional/vulkan/layout.swg`. Generated files carry a header naming the tag.
"""

import argparse
import hashlib
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

REGISTRY_TAG = 'v1.4.309'
REGISTRY_SHA256 = '1adbeb17c00be04771aac41bbb33850ff83c3503b42dcb2a25a96b4fd79c7e07'
REGISTRY_URL = f'https://raw.githubusercontent.com/KhronosGroup/Vulkan-Docs/{REGISTRY_TAG}/xml/vk.xml'

FEATURES = ['VK_VERSION_1_0', 'VK_VERSION_1_1', 'VK_VERSION_1_2', 'VK_VERSION_1_3']

# The extensions an engine needs. Dependencies are listed explicitly: the script checks that
# every selected extension has its dependencies selected instead of pulling them silently.
EXTENSIONS = [
    'VK_KHR_surface',
    'VK_KHR_win32_surface',
    'VK_KHR_xcb_surface',
    'VK_KHR_xlib_surface',
    'VK_KHR_wayland_surface',
    'VK_KHR_swapchain',
    'VK_KHR_portability_enumeration',
    'VK_KHR_dynamic_rendering',
    'VK_KHR_synchronization2',
    'VK_KHR_timeline_semaphore',
    'VK_EXT_descriptor_indexing',
    'VK_KHR_push_descriptor',
    'VK_KHR_buffer_device_address',
    'VK_KHR_maintenance4',
    'VK_KHR_maintenance5',
    'VK_KHR_spirv_1_4',
    'VK_KHR_shader_float_controls',
    'VK_EXT_mesh_shader',
    'VK_KHR_deferred_host_operations',
    'VK_KHR_acceleration_structure',
    'VK_KHR_ray_query',
    'VK_KHR_calibrated_timestamps',
    'VK_EXT_calibrated_timestamps',
    'VK_KHR_external_memory_fd',
    'VK_KHR_external_semaphore_fd',
    'VK_KHR_external_memory_capabilities',
    'VK_KHR_external_semaphore_capabilities',
    'VK_KHR_external_memory',
    'VK_KHR_external_semaphore',
    'VK_KHR_external_memory_win32',
    'VK_KHR_external_semaphore_win32',
    'VK_EXT_debug_utils',
    'VK_EXT_depth_clip_control',
    'VK_EXT_memory_budget',
]

SCALARS = {
    'void': 'void', 'char': 'u8', 'float': 'f32', 'double': 'f64', 'int': 's32',
    'int8_t': 's8', 'uint8_t': 'u8', 'int16_t': 's16', 'uint16_t': 'u16',
    'int32_t': 's32', 'uint32_t': 'u32', 'int64_t': 's64', 'uint64_t': 'u64', 'size_t': 'u64',
}

# Window-system types appear only behind the platform surface extensions. Objects reached through
# a pointer become `void`; handle-valued Win32 types are pointers themselves; X11 and XCB ids are
# integers of the native width.
PLATFORM_OBJECTS = {'Display', 'xcb_connection_t', 'wl_display', 'wl_surface', 'SECURITY_ATTRIBUTES'}
PLATFORM_POINTERS = {'HINSTANCE', 'HWND', 'HMONITOR', 'HANDLE', 'LPCWSTR'}
PLATFORM_SCALARS = {'Window': 'u64', 'VisualID': 'u64', 'xcb_window_t': 'u32', 'xcb_visualid_t': 'u32',
                    'DWORD': 'u32'}

BASETYPES = {'VkBool32': 'u32', 'VkDeviceSize': 'u64', 'VkDeviceAddress': 'u64', 'VkFlags': 'u32',
             'VkFlags64': 'u64', 'VkSampleMask': 'u32'}

SIZES = {'u8': 1, 's8': 1, 'u16': 2, 's16': 2, 'u32': 4, 's32': 4, 'f32': 4, 'u64': 8, 's64': 8, 'f64': 8}

KEYWORDS = set('''alias attr const enum func global impl interface internal late let mtd namespace private
public readonly struct tls union using var with and as break case continue default defer else fallthrough
for if in is me not or orelse parallel return scope switch to unreachable until where while assume cast catch
deref discard expect fail false maybe null ref true try unwrap any bool cstring f32 f64 rune s8 s16 s32 s64
string typeinfo u8 u16 u32 u64 void'''.split())

GLOBAL_COMMANDS = {'vkCreateInstance', 'vkEnumerateInstanceVersion', 'vkEnumerateInstanceExtensionProperties',
                   'vkEnumerateInstanceLayerProperties'}
DEVICE_HANDLES = {'VkDevice', 'VkQueue', 'VkCommandBuffer'}

EOL = '\r\n'


# A structure field that is a pointer to something else than `void`.
POINTER_FIELD = re.compile(r'^(maybe )?(\*|\[\*\] )(?!(const )?void$)')


def fail(message):
    sys.exit(f'vulkan-bindings: {message}')


def api_ok(element):
    api = element.get('api')
    return api is None or 'vulkan' in api.split(',')


def field_name(name):
    return name + 'Value' if name in KEYWORDS else name


def depends_ok(expression, selected):
    """Evaluate a registry dependency expression: ',' is or, '+' is and, parentheses group."""
    if not expression:
        return True
    tokens = re.findall(r'[A-Za-z0-9_:]+|[(),+]', expression)
    position = 0

    def parse_or():
        nonlocal position
        value = parse_and()
        while position < len(tokens) and tokens[position] == ',':
            position += 1
            value = parse_and() or value
        return value

    def parse_and():
        nonlocal position
        value = parse_atom()
        while position < len(tokens) and tokens[position] == '+':
            position += 1
            value = parse_atom() and value
        return value

    def parse_atom():
        nonlocal position
        token = tokens[position]
        position += 1
        if token == '(':
            value = parse_or()
            position += 1
            return value
        # A feature-struct requirement such as VkFeature::member counts as its owner.
        return token.split('::')[0] in selected

    return parse_or()


class Declarator:
    """A C member, parameter or return declaration, reduced to its base type and shape."""

    def __init__(self, element):
        self.prefix, self.middle, self.suffix = '', '', ''
        self.type, self.name = None, None
        stage = 0
        if element.text:
            self.prefix += element.text
        for child in element:
            if child.tag == 'comment':
                pass
            elif child.tag == 'type':
                self.type, stage = child.text, 1
            elif child.tag == 'name':
                self.name, stage = child.text, 2
            elif child.tag == 'enum':
                self.suffix += child.text
            tail = child.tail or ''
            if stage == 0:
                self.prefix += tail
            elif stage == 1:
                self.middle += tail
            else:
                self.suffix += tail
        self.is_const = 'const' in self.prefix
        self.pointers = self.middle.count('*')
        # 'T* const*' keeps the constness of each pointer level after the first.
        self.inner_const = [False] * self.pointers
        parts = self.middle.split('*')
        for level in range(1, self.pointers):
            self.inner_const[level - 1] = 'const' in parts[level]
        suffix = self.suffix.strip()
        self.bits = None
        bitfield = re.match(r'^:(\d+)$', suffix)
        if bitfield:
            self.bits = int(bitfield.group(1))
            suffix = ''
        self.dims = re.findall(r'\[([^\]]+)\]', suffix)
        self.len = element.get('len', '')


class Registry:
    def __init__(self, root):
        self.root = root
        self.types = {}
        for element in root.find('types'):
            if element.tag == 'type' and api_ok(element):
                name = element.get('name') or element.findtext('name')
                self.types[name] = element
        self.enums = {}
        self.enum_values = {}
        self.constants = {}
        for block in root.findall('enums'):
            name = block.get('name')
            if name == 'API Constants':
                for value in block.findall('enum'):
                    self.constants[value.get('name')] = value
                continue
            self.enums[name] = block
            values = []
            for value in block.findall('enum'):
                if api_ok(value):
                    values.append((value.get('name'), value))
            self.enum_values[name] = values
        self.commands = {}
        for element in root.find('commands'):
            if not api_ok(element):
                continue
            name = element.get('name') or element.find('proto').findtext('name')
            self.commands[name] = element
        self.features = {f.get('name'): f for f in root.findall('feature') if api_ok(f)}
        self.extensions = {e.get('name'): e for e in root.find('extensions')}
        # Every enum value defined anywhere, to resolve aliases of values outside the selection.
        self.all_values = {}
        for name, values in self.enum_values.items():
            for vname, value in values:
                if not value.get('alias'):
                    self.all_values[vname] = enum_value(value, None)
        for owner in list(self.features.values()) + list(self.extensions.values()):
            number = owner.get('number') if owner.tag == 'extension' else None
            for value in owner.iter('enum'):
                if value.get('extends') and not value.get('alias'):
                    self.all_values.setdefault(value.get('name'), enum_value(value, number))
        self.header_version = None
        for element in root.find('types'):
            if element.get('category') == 'define' and element.findtext('name') == 'VK_HEADER_VERSION' and api_ok(element):
                self.header_version = int(re.search(r'VK_HEADER_VERSION\s+(\d+)', ''.join(element.itertext())).group(1))


def enum_value(element, extnumber):
    if element.get('value') is not None:
        text = element.get('value')
        return int(text, 0)
    if element.get('bitpos') is not None:
        return 1 << int(element.get('bitpos'))
    if element.get('offset') is not None:
        number = int(element.get('extnumber') or extnumber)
        value = 1000000000 + (number - 1) * 1000 + int(element.get('offset'))
        return -value if element.get('dir') == '-' else value
    return None


class Generator:
    def __init__(self, registry):
        self.reg = registry
        self.selected = set(FEATURES) | set(EXTENSIONS)
        self.files = {}          # file name -> list of (kind, name)
        self.owner = {}          # declaration name -> file name
        self.extra_values = {}   # enum name -> list of (name, value element, extnumber)
        self.constants = {}      # constant name -> (file, swag text)
        self.commands = []       # selected command names in registry order, aliases included
        self.ext_constants = []

    # Selection -------------------------------------------------------------------------------

    def file_for(self, feature):
        if feature.startswith('VK_VERSION_'):
            return 'vulkan.' + feature[len('VK_VERSION_'):].replace('_', '.') + '.swg'
        vendor = feature.split('_')[1].lower()
        return f'vulkan.{vendor}.swg'

    def check_selection(self):
        for name in EXTENSIONS:
            extension = self.reg.extensions.get(name)
            if extension is None:
                fail(f'{name} is not in the registry')
            if 'vulkan' not in extension.get('supported', '').split(','):
                fail(f'{name} is not supported by the vulkan API')
            if not depends_ok(extension.get('depends'), self.selected):
                fail(f'{name} needs {extension.get("depends")}')

    def select(self):
        self.check_selection()
        order = [(name, self.reg.features[name], None) for name in FEATURES]
        order += [(name, self.reg.extensions[name], int(self.reg.extensions[name].get('number'))) for name in EXTENSIONS]
        for feature, element, number in order:
            file = self.file_for(feature)
            self.files.setdefault(file, [])
            for require in element.findall('require'):
                if not api_ok(require) or not depends_ok(require.get('depends'), self.selected):
                    continue
                for item in require:
                    if not api_ok(item):
                        continue
                    name = item.get('name')
                    if item.tag == 'type':
                        self.require_type(name, file)
                    elif item.tag == 'command':
                        self.require_command(name, file)
                    elif item.tag == 'enum':
                        self.require_enum(item, file, number)

    def assign(self, name, file, kind):
        if name in self.owner:
            return False
        self.owner[name] = file
        self.files[file].append((kind, name))
        return True

    def require_type(self, name, file):
        if name in SCALARS or name in PLATFORM_OBJECTS or name in PLATFORM_POINTERS or name in PLATFORM_SCALARS:
            return
        element = self.reg.types.get(name)
        if element is None:
            fail(f'unknown type {name}')
        category = element.get('category')
        if category in (None, 'include', 'define'):
            if name in BASETYPES:
                self.assign(name, file, 'basetype')
            return
        if category == 'basetype':
            if name not in BASETYPES:
                fail(f'unmapped base type {name}')
            self.assign(name, file, 'basetype')
            return
        if not self.assign(name, file, category):
            return
        alias = element.get('alias')
        if alias:
            self.require_type(alias, file)
            return
        if category == 'bitmask':
            bits = element.get('requires') or element.get('bitvalues')
            if bits:
                self.require_type(bits, file)
            self.require_type(element.findtext('type'), file)
        elif category in ('struct', 'union'):
            for member in element.findall('member'):
                if api_ok(member):
                    self.require_type(member.findtext('type'), file)
        elif category == 'funcpointer':
            for child in element.findall('type'):
                self.require_type(child.text, file)
        elif category == 'handle' and element.get('parent') is None:
            pass

    def require_command(self, name, file):
        element = self.reg.commands.get(name)
        if element is None:
            fail(f'unknown command {name}')
        if not self.assign(name, file, 'command'):
            return
        self.commands.append(name)
        alias = element.get('alias')
        if alias:
            self.require_command(alias, file)
            return
        self.require_type(element.find('proto').findtext('type'), file)
        for param in element.findall('param'):
            if api_ok(param):
                self.require_type(param.findtext('type'), file)

    def require_enum(self, item, file, extnumber):
        name = item.get('name')
        extends = item.get('extends')
        if extends:
            self.require_type(extends, file)
            values = self.extra_values.setdefault(extends, [])
            if all(existing[0] != name for existing in values):
                values.append((name, item, extnumber))
            return
        if name in self.reg.constants:
            self.require_constant(name, file)
            return
        if item.get('alias'):
            self.require_constant_alias(name, item.get('alias'), file)
            return
        value = item.get('value')
        if value is None:
            # A reference to a value of an enum type, such as VK_STRUCTURE_TYPE_...: nothing to emit.
            return
        if name in self.constants:
            return
        if value.startswith('"'):
            self.constants[name] = (file, f'const {name} = {value}')
        else:
            self.constants[name] = (file, f'const {name} = {int(value, 0)}_u32')
        self.files[file].append(('constant', name))

    def require_constant(self, name, file):
        if name in self.constants:
            return
        element = self.reg.constants[name]
        if element.get('alias'):
            self.require_constant(element.get('alias'), file)
            self.constants[name] = (file, f'const {name} = {element.get("alias")}')
        else:
            self.constants[name] = (file, f'const {name} = {self.constant_text(element)}')
        self.files[file].append(('constant', name))

    def require_constant_alias(self, name, target, file):
        if name in self.constants:
            return
        self.constants[name] = (file, f'const {name} = {target}')
        self.files[file].append(('constant', name))

    def constant_text(self, element):
        ctype = SCALARS[element.get('type')]
        text = element.get('value').strip('()')
        if text.endswith('F'):
            return f'{text[:-1]}_{ctype}'
        match = re.match(r'^~(\d+)(U|ULL)$', text)
        if match:
            width = SIZES[ctype] * 8
            return f'0x{((1 << width) - 1) ^ int(match.group(1)):X}_{ctype}'
        return f'{int(text.rstrip("U"))}_{ctype}'

    # Types -------------------------------------------------------------------------------------

    def base_type(self, name):
        if name in SCALARS:
            return SCALARS[name]
        if name in PLATFORM_OBJECTS:
            return 'void'
        if name in PLATFORM_SCALARS:
            return PLATFORM_SCALARS[name]
        return name

    def swag_type(self, decl, *, in_struct):
        base = self.base_type(decl.type)
        pointers = decl.pointers
        if decl.type in PLATFORM_POINTERS:
            base, pointers = 'void', pointers + 1
        if pointers == 0:
            # A function pointer can be null wherever it appears.
            is_function = self.reg.types.get(decl.type) is not None and self.reg.types[decl.type].get('category') == 'funcpointer'
            text = f'maybe {base}' if is_function else base
        else:
            lens = [part.strip() for part in decl.len.split(',')] if decl.len else []
            # Build from the innermost pointee outward. Level 0 is the outermost pointer.
            text = base
            for level in range(pointers - 1, -1, -1):
                pointee_const = decl.is_const if level == pointers - 1 else decl.inner_const[level]
                is_block = level < len(lens) and lens[level] not in ('', '1') and base != 'void'
                if decl.type == 'char' and level == pointers - 1:
                    is_block = True
                const = 'const ' if pointee_const else ''
                text = f'maybe [*] {const}{text}' if is_block else f'maybe *{const}{text}'
        if decl.dims:
            dims = ', '.join(decl.dims)
            text = f'[{dims}] {text}'
        return text

    def type_size(self, name):
        """Return (size, alignment) of a Swag type spelled by swag_type, for the layout asserts."""
        array = re.match(r'^\[([^\]]+)\] (.*)$', name)
        if array:
            count = 1
            for dim in array.group(1).split(','):
                dim = dim.strip()
                count *= int(dim) if dim.isdigit() else self.constant_int(dim)
            size, align = self.type_size(array.group(2))
            return size * count, align
        if name.startswith('maybe') or name.startswith('*'):
            return 8, 8
        if name in SIZES:
            return SIZES[name], SIZES[name]
        if name in BASETYPES:
            return SIZES[BASETYPES[name]], SIZES[BASETYPES[name]]
        element = self.reg.types[name]
        if element.get('alias'):
            return self.type_size(element.get('alias'))
        category = element.get('category')
        if category == 'handle':
            return 8, 8
        if category == 'funcpointer':
            return 8, 8
        if category == 'enum':
            block = self.reg.enums.get(name)
            if block is not None and block.get('bitwidth') == '64':
                return 8, 8
            return 4, 4
        if category == 'bitmask':
            return (8, 8) if element.findtext('type') == 'VkFlags64' else (4, 4)
        if category in ('struct', 'union'):
            return self.layout(name)[:2]
        fail(f'no size for {name}')

    def constant_int(self, name):
        element = self.reg.constants[name]
        if element.get('alias'):
            return self.constant_int(element.get('alias'))
        return int(element.get('value').rstrip('U'))

    def members(self, name):
        result = []
        pending_bits = None
        for member in self.reg.types[name].findall('member'):
            if not api_ok(member):
                continue
            decl = Declarator(member)
            if decl.bits is not None:
                # Adjacent bit fields share one storage unit; name it after its fields.
                if pending_bits is None:
                    pending_bits = [decl.name, decl.bits, self.swag_type(decl, in_struct=True), None]
                    result.append(pending_bits)
                else:
                    pending_bits[0] += 'And' + decl.name[0].upper() + decl.name[1:]
                    pending_bits[1] += decl.bits
                if pending_bits[1] >= 8 * SIZES[pending_bits[2]]:
                    pending_bits = None
                continue
            pending_bits = None
            default = None
            if member.get('values') and decl.name == 'sType':
                default = '.' + self.selected_value('VkStructureType', member.get('values'))
            result.append([decl.name, None, self.swag_type(decl, in_struct=True), default])
        return [(field_name(m[0]), m[2], m[3]) for m in result]

    def selected_value(self, enum, name):
        """Name a value of a selected enum, through a selected alias when the value itself is not."""
        if any(vname == name for vname, _ in self.reg.enum_values.get(enum, [])):
            return name
        for vname, value, _ in self.extra_values.get(enum, []):
            if vname == name:
                return name
        for vname, value, _ in self.extra_values.get(enum, []):
            if value.get('alias') == name:
                return vname
        fail(f'{enum} has no selected value for {name}')

    def layout(self, name):
        element = self.reg.types[name]
        is_union = element.get('category') == 'union'
        offset, align, offsets = 0, 1, []
        for field, ftype, _ in self.members(name):
            size, falign = self.type_size(ftype)
            align = max(align, falign)
            if is_union:
                offsets.append((field, 0))
                offset = max(offset, size)
            else:
                offset = (offset + falign - 1) // falign * falign
                offsets.append((field, offset))
                offset += size
        size = (offset + align - 1) // align * align
        return size, align, offsets

    # Emission ----------------------------------------------------------------------------------

    def emit_enum(self, name, out):
        element = self.reg.types[name]
        block = self.reg.enums.get(name)
        values = []
        seen = set()
        resolved = {}
        for vname, value in (self.reg.enum_values.get(name) or []):
            if value.get('alias'):
                values.append((vname, ('alias', value.get('alias'))))
            else:
                values.append((vname, enum_value(value, None)))
        for vname, value, extnumber in self.extra_values.get(name, []):
            if value.get('alias'):
                values.append((vname, ('alias', value.get('alias'))))
            else:
                values.append((vname, enum_value(value, extnumber)))
        for vname, value in values:
            if not isinstance(value, tuple):
                resolved[vname] = value
        for vname, value in values:
            if isinstance(value, tuple):
                # The target of an alias can belong to a feature outside the selection.
                resolved[vname] = resolved.get(value[1], self.reg.all_values.get(value[1]))
                if resolved[vname] is None:
                    fail(f'{vname} aliases unknown {value[1]}')
        rows = [(vname, resolved[vname]) for vname, _ in values if not (vname in seen or seen.add(vname))]
        is_bitmask = block is not None and block.get('type') == 'bitmask'
        width = 'u64' if block is not None and block.get('bitwidth') == '64' else ('u32' if is_bitmask else 's32')
        if not rows:
            return False
        if is_bitmask:
            out.append('#[Swag.EnumFlags]')
        out.append(f'enum {name}: {width}')
        out.append('{')
        pad = max(len(r[0]) for r in rows)
        for vname, value in rows:
            text = f'0x{value:X}' if is_bitmask else str(value)
            out.append(f'    {vname.ljust(pad)} = {text}')
        out.append('}')
        return True

    def emit_struct(self, name, out):
        element = self.reg.types[name]
        keyword = 'union' if element.get('category') == 'union' else 'struct'
        members = self.members(name)
        out.append(f'{keyword} {name}')
        out.append('{')
        # Members are public: programs of other modules fill these structures.
        out.append('    public')
        out.append('    {')
        pad = max(len(m[0]) for m in members) + 1
        tpad = max(len(m[1]) for m in members)
        for field, ftype, default in members:
            label = (field + ':').ljust(pad)
            # A pointer to something else than `void` says that the structure does not own what it shows.
            if POINTER_FIELD.match(ftype):
                out.append('        #[Swag.View]')
            if default:
                out.append(f'        {label} {ftype.ljust(tpad)} = {default}')
            else:
                out.append(f'        {label} {ftype}')
        out.append('    }')
        out.append('}')

    def funcpointer(self, element):
        text = ''.join(element.itertext())
        name = element.findtext('name')
        match = re.match(r'typedef\s+(.*?)\(VKAPI_PTR\s*\*\s*' + name + r'\)\((.*)\);', ' '.join(text.split()))
        if not match:
            fail(f'cannot parse {name}')
        ret = self.c_decl_type(match.group(1).strip())
        params = []
        body = match.group(2).strip()
        if body != 'void':
            for param in body.split(','):
                param = param.strip()
                pname = re.search(r'(\w+)$', param).group(1)
                params.append(self.c_decl_type(param[:-len(pname)].strip()))
        return ret, params

    def c_decl_type(self, text):
        is_const = text.startswith('const ')
        text = text.replace('const ', '').strip()
        pointers = text.count('*')
        base = self.base_type(text.replace('*', '').strip())
        result = base
        for level in range(pointers):
            result = f'maybe *{"const " if is_const and level == 0 else ""}{result}'
        return result

    def command_signature(self, name):
        element = self.reg.commands[name]
        proto = Declarator(element.find('proto'))
        params = []
        for param in element.findall('param'):
            if api_ok(param):
                decl = Declarator(param)
                params.append((decl.name, self.swag_type(decl, in_struct=False)))
        ret = self.swag_type(proto, in_struct=False)
        return params, ret

    def resolve_command(self, name):
        element = self.reg.commands[name]
        return self.resolve_command(element.get('alias')) if element.get('alias') else name

    def emit_file(self, file, header):
        out = [header, '#global #[Swag.StrictSafety]', '#global export', '#global namespace Vulkan', '']
        groups = {}
        for kind, name in self.files[file]:
            groups.setdefault(kind, []).append(name)

        if groups.get('constant'):
            pad = max(len(n) for n in groups['constant'])
            for name in groups['constant']:
                text = self.constants[name][1]
                out.append('const ' + name.ljust(pad) + text[len('const ') + len(name):])
            out.append('')

        rows = [(n, BASETYPES[n]) for n in groups.get('basetype', [])]
        for name, base in rows:
            out.append(f'alias {name} = {base}')
        if rows:
            out.append('')

        for name in groups.get('handle', []):
            element = self.reg.types[name]
            if element.get('alias'):
                out.append(f'alias {name} = {element.get("alias")}')
            else:
                out.append('#[Swag.Strict]')
                out.append(f'alias {name} = u64')
        if groups.get('handle'):
            out.append('')

        empty_bits = set()
        for name in groups.get('enum', []):
            element = self.reg.types[name]
            if element.get('alias'):
                out.append(f'alias {name} = {element.get("alias")}')
                out.append('')
                continue
            if not self.emit_enum(name, out):
                empty_bits.add(name)
                block = self.reg.enums.get(name)
                width = 'VkFlags64' if block is not None and block.get('bitwidth') == '64' else 'VkFlags'
                out.append(f'alias {name} = {width}')
            out.append('')

        for name in groups.get('bitmask', []):
            element = self.reg.types[name]
            if element.get('alias'):
                out.append(f'alias {name} = {element.get("alias")}')
                continue
            bits = element.get('requires') or element.get('bitvalues')
            out.append(f'alias {name} = {bits or element.findtext("type")}')
        if groups.get('bitmask'):
            out.append('')

        for name in groups.get('funcpointer', []):
            ret, params = self.funcpointer(self.reg.types[name])
            out.append('#[Swag.CallingConvention(.C)]')
            tail = '' if ret == 'void' else f'->{ret}'
            out.append(f'alias {name} = func({", ".join(params)}){tail}')
        if groups.get('funcpointer'):
            out.append('')

        for name in groups.get('struct', []) + groups.get('union', []):
            element = self.reg.types[name]
            if element.get('alias'):
                out.append(f'alias {name} = {element.get("alias")}')
                out.append('')
                continue
            self.emit_struct(name, out)
            out.append('')

        for name in groups.get('command', []):
            element = self.reg.commands[name]
            if element.get('alias'):
                out.append(f'alias PFN_{name} = PFN_{element.get("alias")}')
                continue
            params, ret = self.command_signature(name)
            tail = '' if ret == 'void' else f'->{ret}'
            out.append('#[Swag.CallingConvention(.C)]')
            out.append(f'alias PFN_{name} = func({", ".join(f"{p[0]}: {p[1]}" for p in params)}){tail}')

        while out and out[-1] == '':
            out.pop()
        return EOL.join(out) + EOL

    def is_required(self, name, level):
        """A command of a selected core version is required, except global commands after 1.0."""
        owner = self.owner[name]
        if not owner.startswith('vulkan.1.'):
            return False
        return level != 'global' or owner == 'vulkan.1.0.swg'

    def dispatch_level(self, name):
        if name in GLOBAL_COMMANDS:
            return 'global'
        if name in ('vkGetInstanceProcAddr', 'vkGetDeviceProcAddr'):
            return 'instance'
        element = self.reg.commands[name]
        first = element.find('param').findtext('type')
        return 'device' if first in DEVICE_HANDLES else 'instance'

    def emit_dispatch(self, header):
        tables = {'global': [], 'instance': [], 'device': []}
        aliases = {}
        for name in self.commands:
            canonical = self.resolve_command(name)
            if canonical != name:
                aliases.setdefault(canonical, []).append(name)
            elif name != 'vkGetInstanceProcAddr':
                tables[self.dispatch_level(name)].append(name)

        out = [header, '#global export', '#global namespace Vulkan', '',
               '// Resolves an entry point of an instance as an untyped address: vkGetInstanceProcAddr.',
               '#[Swag.CallingConvention(.C)]',
               'alias InstanceResolver = func(VkInstance, [*] const u8)->maybe *const void',
               '',
               '// Resolves an entry point of a device as an untyped address: vkGetDeviceProcAddr.',
               '#[Swag.CallingConvention(.C)]',
               'alias DeviceResolver = func(VkDevice, [*] const u8)->maybe *const void',
               '']
        specs = [
            ('GlobalTable', 'global', 'Entry points that need no instance, resolved with a null instance.',
             'resolve: InstanceResolver', 'resolve(cast(VkInstance, 0), '),
            ('InstanceTable', 'instance', 'Instance and physical-device entry points of one instance.',
             'resolve: InstanceResolver, instance: VkInstance', 'resolve(instance, '),
            ('DeviceTable', 'device', 'Device, queue and command-buffer entry points of one device.',
             'resolve: DeviceResolver, device: VkDevice', 'resolve(device, '),
        ]
        for type_name, level, summary, params, call in specs:
            names = tables[level]
            required = {name for name in names if self.is_required(name, level)}
            pad = max(len(n) for n in names) + 1
            out.append(f'// {summary}')
            out.append('//')
            out.append('// Commands of the core versions are always present: loading fails without them. An')
            out.append('// extension command is null when the implementation does not expose it, for example')
            out.append('// when the extension was not enabled. Promoted commands are resolved under their core')
            out.append('// name first, then under each extension alias.')
            out.append(f'struct {type_name}')
            out.append('{')
            out.append('    public readonly')
            out.append('    {')
            for name in names:
                field = f'late {name}:' if name in required else f'{name}:'
                kind = f'PFN_{name}' if name in required else f'maybe PFN_{name}'
                out.append(f'        {field.ljust(pad + 5)} {kind}')
            out.append('    }')
            out.append('}')
            out.append('')
            out.append(f'impl {type_name}')
            out.append('{')
            out.append('    // Resolves every entry point of the table.')
            out.append('    //')
            out.append('    // Fails with a [[Gpu.Vulkan.EntryPointError]] when a core command is missing.')
            out.append(f'    func load({params})->{type_name} fail')
            out.append('    {')
            out.append('        var result: #returntype')
            for name in names:
                lookup = ' orelse '.join(f'{call}"{candidate}".buffer)' for candidate in [name] + aliases.get(name, []))
                if name in required:
                    out.append(f'        result.{name} = cast(PFN_{name}, try requireEntryPoint({lookup}, "{name}"))')
                else:
                    out.append(f'        result.{name} = cast(maybe PFN_{name}, {lookup})')
            out.append('        return result')
            out.append('    }')
            out.append('}')
            out.append('')
        while out[-1] == '':
            out.pop()
        return EOL.join(out) + EOL

    def emit_layout(self, header):
        out = [header, '#global private', '#global namespace Vulkan', '',
               '// Sizes, alignments and field offsets follow the C rules of the 64-bit Vulkan ABI.']
        for file in self.files:
            for kind, name in self.files[file]:
                if kind not in ('struct', 'union') or self.reg.types[name].get('alias'):
                    continue
                size, align, offsets = self.layout(name)
                out.append(f'#assert(#sizeof({name}) == {size} and #alignof({name}) == {align})')
                for field, offset in offsets:
                    if offset:
                        out.append(f'#assert(#offsetof({name}.{field}) == {offset})')
        return EOL.join(out) + EOL


def load_registry(path):
    if path:
        data = Path(path).read_bytes()
    else:
        with urllib.request.urlopen(REGISTRY_URL) as response:
            data = response.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != REGISTRY_SHA256:
        fail(f'registry hash {digest} does not match the pinned {REGISTRY_TAG} hash {REGISTRY_SHA256}')
    return ET.fromstring(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--registry', help=f'local copy of vk.xml {REGISTRY_TAG}; downloaded when omitted')
    parser.add_argument('--output', type=Path,
                        default=Path(__file__).resolve().parents[3] / 'std/modules/gpu/src/vulkan/api')
    parser.add_argument('--layout-test', type=Path,
                        default=Path(__file__).resolve().parents[3] / 'std/modules/gpu/tests/cases/functional/vulkan/layout.swg')
    args = parser.parse_args()

    registry = Registry(load_registry(args.registry))
    generator = Generator(registry)
    generator.select()

    header = (f'// Generated by tools/std/vulkan/generate-bindings.py from the Khronos registry vk.xml {REGISTRY_TAG}'
              f' (header {registry.header_version}). Do not edit.' + EOL
              + '// @NOTICE: /THIRDPARTY.md#khronos-vulkan-registry')
    output = args.output
    output.mkdir(parents=True, exist_ok=True)
    for file in generator.files:
        (output / file).write_bytes(generator.emit_file(file, header).encode())
    (output / 'dispatch.swg').write_bytes(generator.emit_dispatch(header).encode())
    layout = args.layout_test
    layout.parent.mkdir(parents=True, exist_ok=True)
    layout.write_bytes(generator.emit_layout(header).encode())
    counts = {kind: sum(1 for f in generator.files.values() for k, _ in f if k == kind)
              for kind in ('struct', 'enum', 'command', 'handle')}
    print(f'vulkan-bindings: {REGISTRY_TAG}, {len(generator.files)} files, '
          + ', '.join(f'{count} {kind}s' for kind, count in counts.items()))


if __name__ == '__main__':
    main()
