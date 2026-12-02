#!/usr/bin/env python3
"""
Write small synthetic FIT files for cases the real samples do not cover. Plain Python, no
dependency; the expected values are pinned by tests and cross-checked with the Garmin FIT
Python SDK (scripts/garmin-crosscheck.py).

Tests/FitFileParserSwiftTests/samples/devfields_synthetic.fit exercises developer fields in
the ways the old position-based decoding got wrong:

- two developer applications (developer data index 0 and 1)
- a record definition listing its developer fields in a different order than the
  field_descriptions arrived, with a string developer field first
- a record whose definition has no developer fields, after records that have some
- a developer field with no native message (applies to any message type)
- a uint32 developer value above 2^31, and a sint32 negative value
(testDeveloperFieldsByDefinition)

Tests/FitFileParserSwiftTests/samples/arrays_synthetic.fit exercises arrays and sub-fields
(testArraysKeepPositionsAndNames, testSubFieldScaleWithLaterReference):
- an enum array (set.category) and numeric arrays with an invalid element in the middle
- a sub-field (workout_step.duration_time, scale 1000) whose reference field comes after it
- a scaled field whose type has a named value (weight_scale.weight, testScaledTypeIsANumber)

Tests/FitFileParserSwiftTests/samples/bigendian_synthetic.fit has a big-endian record with
ordinary and developer fields, then a little-endian one (testBigEndianDeveloperFields)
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
ENUM, UINT8, SINT32, UINT32, UINT16, STRING, BYTE, FLOAT32 = 0x00, 0x02, 0x85, 0x86, 0x84, 0x07, 0x0D, 0x88


def definition(local, global_num, fields, dev_fields=(), big_endian=False):
    """fields: [(field_num, size, base_type)], dev_fields: [(field_num, size, dev_index)]"""
    header = 0x40 | local | (0x20 if dev_fields else 0)
    out = struct.pack('<BBB', header, 0, 1 if big_endian else 0)
    out += struct.pack('>HB' if big_endian else '<HB', global_num, len(fields))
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
SAMPLES = os.path.join(os.path.dirname(__file__), '..', 'Tests', 'FitFileParserSwiftTests', 'samples')


def write(name, records):
    header = struct.pack('<BBHI4s', 14, 0x20, 2222, len(records), b'.FIT')
    header += struct.pack('<H', crc16(header))
    body = header + records
    body += struct.pack('<H', crc16(body))
    path = os.path.join(SAMPLES, name)
    with open(path, 'wb') as f:
        f.write(body)
    print('wrote', os.path.normpath(path), len(body), 'bytes')


def file_id():
    # file_id: type activity, manufacturer development (255), time_created
    return definition(0, 0, [(0, 1, ENUM), (1, 2, UINT16), (4, 4, UINT32)]) + data(0, struct.pack('<BHI', 4, 255, FIT_EPOCH_TIME))


def devfields():
    records = file_id()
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
    return records


def arrays():
    records = file_id()
    INVALID16 = 0xFFFF
    # set: category (7) uint16[3] deadlift, invalid, squat; category_subtype (8) uint16[3]
    records += definition(1, 225, [(254, 4, UINT32), (7, 6, UINT16), (8, 6, UINT16)])
    records += data(1, struct.pack('<I', FIT_EPOCH_TIME + 1) + struct.pack('<HHH', 8, INVALID16, 28) + struct.pack('<HHH', 0, INVALID16, 25))
    # time_in_zone: time_in_hr_zone (2) uint32[4] scale 1000 with an invalid second element,
    # hr_zone_high_boundary (6) uint8[4]: 100, invalid, 150, invalid (trailing)
    records += definition(2, 216, [(253, 4, UINT32), (2, 16, UINT32), (6, 4, UINT8)])
    records += data(2, struct.pack('<I', FIT_EPOCH_TIME + 2) + struct.pack('<IIII', 1000, 0xFFFFFFFF, 2500, 0)
                    + struct.pack('<BBBB', 100, 0xFF, 150, 0xFF))
    # workout_step: duration_value (2) before duration_type (1): time, 600000 ms = 600 s
    records += definition(3, 27, [(254, 2, UINT16), (2, 4, UINT32), (1, 1, ENUM)])
    records += data(3, struct.pack('<HIB', 0, 600000, 0))
    # weight_scale: weight (0) scale 100, 75.8 kg then the named value calculating
    records += definition(4, 30, [(253, 4, UINT32), (0, 2, UINT16)])
    records += data(4, struct.pack('<IH', FIT_EPOCH_TIME + 4, 7580)) + data(4, struct.pack('<IH', FIT_EPOCH_TIME + 5, 0xFFFE))
    return records


def bigendian():
    records = file_id()
    records += definition(1, 207, [(3, 1, UINT8)]) + data(1, struct.pack('<B', 0))
    records += definition(2, 206, [(0, 1, UINT8), (1, 1, UINT8), (2, 1, UINT8), (3, 16, STRING),
                                   (8, 8, STRING), (14, 2, UINT16), (15, 1, UINT8)])
    for num, base, name in ((0, UINT16, 'Short'), (1, SINT32, 'Long'), (2, FLOAT32, 'Float'), (3, UINT16, 'Pair')):
        records += data(2, struct.pack('<BBB', 0, num, base) + string(name, 16) + string('u', 8) + struct.pack('<HB', 20, 0xFF))
    dev = [(0, 2, 0), (1, 4, 0), (2, 4, 0), (3, 4, 0)]  # Pair: an array of two
    # distance (5) uint32 scale 100, in both byte orders
    for local, order in ((3, '>'), (4, '<')):
        records += definition(local, 20, [(253, 4, UINT32), (5, 4, UINT32)], dev, big_endian=order == '>')
        records += data(local, struct.pack(order + 'IIHifHH', FIT_EPOCH_TIME + local, 12345, 300, -70000, 1.5, 7, 8))
    return records


write('devfields_synthetic.fit', devfields())
write('arrays_synthetic.fit', arrays())
write('bigendian_synthetic.fit', bigendian())
