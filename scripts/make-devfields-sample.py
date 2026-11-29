#!/usr/bin/env python3
"""
Write Tests/FitFileParserSwiftTests/samples/devfields_synthetic.fit, a small FIT file that
exercises developer fields in the ways the old position-based decoding got wrong:

- two developer applications (developer data index 0 and 1)
- a record definition listing its developer fields in a different order than the
  field_descriptions arrived, with a string developer field first
- a record whose definition has no developer fields, after records that have some
- a developer field with no native message (applies to any message type)
- a uint32 developer value above 2^31, and a sint32 negative value

Plain Python, no dependency. The expected values are checked by
testDeveloperFieldsByDefinition and cross-checked with the Garmin FIT Python SDK.
"""
import os
import struct

CRC_TABLE = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
             0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]


def crc16(data, crc=0):
    for byte in data:
        tmp = CRC_TABLE[crc & 0xF]
        crc = (crc >> 4) & 0x0FFF
        crc = crc ^ tmp ^ CRC_TABLE[byte & 0xF]
        tmp = CRC_TABLE[crc & 0xF]
        crc = (crc >> 4) & 0x0FFF
        crc = crc ^ tmp ^ CRC_TABLE[(byte >> 4) & 0xF]
    return crc


# base types: (id, struct format, size)
ENUM, UINT8, SINT32, UINT32, UINT16, STRING, BYTE = 0x00, 0x02, 0x85, 0x86, 0x84, 0x07, 0x0D


def definition(local, global_num, fields, dev_fields=()):
    """fields: [(field_num, size, base_type)], dev_fields: [(field_num, size, dev_index)]"""
    header = 0x40 | local | (0x20 if dev_fields else 0)
    out = struct.pack('<BBBHB', header, 0, 0, global_num, len(fields))
    for num, size, base in fields:
        out += struct.pack('<BBB', num, size, base)
    if dev_fields:
        out += struct.pack('<B', len(dev_fields))
        for num, size, index in dev_fields:
            out += struct.pack('<BBB', num, size, index)
    return out


def data(local, payload):
    return struct.pack('<B', local) + payload


def string(value, size):
    raw = value.encode('utf-8')[:size - 1]
    return raw + b'\0' * (size - len(raw))


FIT_EPOCH_TIME = 1100000000  # seconds since 1989-12-31 UTC

records = b''
# file_id: type activity, manufacturer development (255), time_created
records += definition(0, 0, [(0, 1, ENUM), (1, 2, UINT16), (4, 4, UINT32)])
records += data(0, struct.pack('<BHI', 4, 255, FIT_EPOCH_TIME))

# developer_data_id for applications 0 and 1 (developer_data_index is field 3)
records += definition(1, 207, [(3, 1, UINT8)])
records += data(1, struct.pack('<B', 0))
records += data(1, struct.pack('<B', 1))

# field_description: developer_data_index 0, field_definition_number 1, fit_base_type_id 2,
# field_name 3, units 8, native_mesg_num 14, native_field_num 15
records += definition(2, 206, [(0, 1, UINT8), (1, 1, UINT8), (2, 1, UINT8), (3, 16, STRING),
                               (8, 8, STRING), (14, 2, UINT16), (15, 1, UINT8)])
descriptions = [
    # (dev index, field number, base type, name, units, native mesg, native field)
    (0, 0, UINT16, 'Alpha', 'Watts', 20, 0xFF),
    (1, 0, UINT8, 'Beta', 'rpm', 20, 0xFF),
    (0, 1, STRING, 'Label', '', 20, 0xFF),
    (1, 1, SINT32, 'Gamma', 'm', 0xFFFF, 0xFF),
    (0, 2, UINT32, 'LapThing', 'J', 19, 0xFF),
]
for index, num, base, name, units, native_mesg, native_field in descriptions:
    records += data(2, struct.pack('<BBB', index, num, base) + string(name, 16) + string(units, 8)
                    + struct.pack('<HB', native_mesg, native_field))

# record with developer fields in another order than their descriptions, string first:
# Label (app 0, #1, 8 bytes), Beta (app 1, #0), Alpha (app 0, #0)
records += definition(3, 20, [(253, 4, UINT32), (3, 1, UINT8)], [(1, 8, 0), (0, 1, 1), (0, 2, 0)])
records += data(3, struct.pack('<IB', FIT_EPOCH_TIME + 1, 120) + string('abc', 8) + struct.pack('<BH', 90, 250))
records += data(3, struct.pack('<IB', FIT_EPOCH_TIME + 2, 121) + string('xy', 8) + struct.pack('<BH', 91, 251))

# record with no developer fields at all
records += definition(4, 20, [(253, 4, UINT32), (3, 1, UINT8)])
records += data(4, struct.pack('<IB', FIT_EPOCH_TIME + 3, 122))

# lap with LapThing (app 0, #2, uint32 above 2^31) and Gamma (app 1, #1, negative)
records += definition(5, 19, [(253, 4, UINT32)], [(2, 4, 0), (1, 4, 1)])
records += data(5, struct.pack('<I', FIT_EPOCH_TIME + 4) + struct.pack('<Ii', 3000000000, -5))

header = struct.pack('<BBHI4s', 14, 0x20, 2222, len(records), b'.FIT')
header += struct.pack('<H', crc16(header))
body = header + records
body += struct.pack('<H', crc16(body))

path = os.path.join(os.path.dirname(__file__), '..', 'Tests', 'FitFileParserSwiftTests', 'samples', 'devfields_synthetic.fit')
with open(path, 'wb') as f:
    f.write(body)
print('wrote', os.path.normpath(path), len(body), 'bytes')
