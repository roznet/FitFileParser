#!/usr/bin/env python3
"""
Compare `fitjson dump` (.generic) with the Garmin FIT Python SDK, field by field.

    scripts/garmin-crosscheck.py [--fitjson PATH] [--details N] [--all] file.fit|dir [...]

Needs `pip install garmin-fit-sdk`. Messages are matched by type and order. For each
(message, field) it counts values that agree, differ, or are only in one of the two, and
prints the fields with differences, with examples. The exit status is 1 if any value
differs, or is only on one side, beyond the known conventions below, so it works as a test
(scripts/crosscheck.sh runs it on all the samples). Not compared: .fast, messages the Garmin
profile does not name, and main fields that we replace by a sub-field.
Known conventions, counted apart:
- times: ours are UTC epoch seconds, Garmin's FIT seconds (+631065600)
- positions: ours are merged into one degrees field (`position`), Garmin's are semicircles
- arrays: ours are "a|b|c" strings, Garmin's lists
- unknown fields: ours are named `<message>_field_num_<n>`, Garmin's keyed by number
- developer fields: ours are named after the native field when there is one
- unknown enum values: ours are `<type>_<n>`, Garmin's the number
- sub-fields: Garmin keeps the main field next to the sub-field (product and
  garmin_product), ours only the sub-field; a main field missing on our side is counted
  as "sub-field (convention)" when the message has a field Garmin also has
- message types the profile does not name are `mesg_num_<n>` on our side
- masked types (message_index, left_right_balance): ours give the flag name in <field>
  and the masked value in <field>_value, Garmin the raw value
- offset types (workout_hr, workout_power): ours give the value without the offset in
  <field> and the unit in <field>_unit, Garmin the raw value
- field_description: ours name fit_base_type_id, native_mesg_num and native_field_num
- string arrays (sport.name): ours keep the first string
- invalid developer values: ours drop them, Garmin keeps them (ex: uint16 65535)
- developer arrays: ours keep the first element
- weight_scale.weight 65534: ours is "calculating" as in the profile, Garmin scales it to 655.34
- developer string fields: not supported on our side (developer values are numbers)
"""
import argparse
import collections
import json
import math
import os
import re
import subprocess
import sys

from garmin_fit_sdk import Decoder, Stream

FIT_EPOCH = 631065600
SEMICIRCLE = 180.0 / 2 ** 31


def garmin_messages(path):
    messages, errors = Decoder(Stream.from_file(path)).read(
        apply_scale_and_offset=True, convert_datetimes_to_dates=False, convert_types_to_strings=True,
        expand_sub_fields=True, expand_components=False, merge_heart_rates=False)
    return messages, errors


def our_messages(fitjson, path):
    out = subprocess.run([fitjson, 'dump', path, '--mode', 'generic'], check=True, capture_output=True, text=True).stdout
    return [json.loads(line) for line in out.splitlines()]


def normalise_ours(field):
    if 'time' in field:
        return field['time'] - FIT_EPOCH
    if 'lat' in field:
        return (field['lat'], field['long'])
    if 'value' in field:
        return field['value']
    if 'name' in field:
        name = field['name']
        if '|' in name:
            # arrays: an empty slot is an invalid element
            parts = name.split('|')
            try:
                return [float(x) if x != '' else None for x in parts]
            except ValueError:
                return [x if x != '' else None for x in parts]
        return name
    return None


UNKNOWN_ENUM = re.compile(r'^[a-z_0-9]+?_(\d+)$')


def strip_trailing_none(values):
    values = list(values)
    while values and values[-1] is None:
        values.pop()
    return values


def same(a, b):
    if isinstance(a, (list, tuple)) and not isinstance(b, (list, tuple)):
        # a one element array on our side is a scalar (ex: Garmin [12, None, None], ours 12)
        a = strip_trailing_none(a)
        if len(a) == 1:
            return same(a[0], b)
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        a, b = strip_trailing_none(a), strip_trailing_none(b)
    if isinstance(a, int) and isinstance(b, str):
        m = UNKNOWN_ENUM.match(b)
        if m and int(m.group(1)) == a:
            return True
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all((x is None and y is None) or (x is not None and y is not None and same(x, y)) for x, y in zip(a, b))
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool) and not isinstance(b, bool):
        if math.isnan(float(a)) or math.isnan(float(b)):
            return math.isnan(float(a)) and math.isnan(float(b))
        return abs(float(a) - float(b)) <= 1e-6 * max(1.0, abs(float(a)), abs(float(b)))
    return str(a) == str(b)


MASKS = (0x0FFF, 0x3FFF, 0x7F)  # message_index, left_right_balance_100, left_right_balance
OFFSETS = (100, 1000)            # workout_hr (bpm + 100), workout_power (watts + 1000)
# invalid value of each base type, for developer fields
DEV_INVALID = {0x00: 0xFF, 0x01: 0x7F, 0x02: 0xFF, 0x83: 0x7FFF, 0x84: 0xFFFF, 0x85: 0x7FFFFFFF,
               0x86: 0xFFFFFFFF, 0x0A: 0, 0x8B: 0, 0x8C: 0, 0x8E: 0x7FFFFFFFFFFFFFFF,
               0x8F: 0xFFFFFFFFFFFFFFFF, 0x90: 0, 0x0D: 0xFF}
FAILING = ('different', 'only garmin', 'only ours')


def classify(message, k, gfields, ofields, dev_types):
    """'same', a 'convention: ...', or one of FAILING."""
    g, o = gfields.get(k), ofields.get(k)
    if k in gfields and k in ofields and same(g, o):
        return 'same'
    if k.endswith('_value') and k[:-len('_value')] in gfields and k not in gfields:
        raw = gfields[k[:-len('_value')]]
        if isinstance(raw, int) and any(same(raw & mask, o) for mask in MASKS):
            return 'convention: masked value'
        # a raw value that is exactly a flag: Garmin gives the flag name, ours it and value 0
        if isinstance(raw, str) and raw == ofields.get(k[:-len('_value')]) and same(o, 0):
            return 'convention: masked value'
    if k + '_value' in ofields and isinstance(g, int):
        return 'convention: masked flag name'
    if k.endswith('_unit') and k not in gfields and k[:-len('_unit')] in gfields:
        return 'convention: offset unit'
    if k + '_unit' in ofields and isinstance(g, int) and any(same(g - off, o) for off in OFFSETS if g >= off):
        return 'convention: offset value'
    # monitoring.cycles (scale 2): ours is its sub-field, steps (scale 1) or strokes (scale 2)
    if message == 'monitoring' and k == 'cycles' and k not in ofields and (
            ('steps' in ofields and same(g * 2, ofields['steps'])) or ('strokes' in ofields and same(g, ofields['strokes']))):
        return 'convention: sub-field, same raw value'
    if message == 'weight_scale' and k == 'weight' and o == 'calculating' and same(g, 655.34):
        return 'convention: named value of a scaled field'
    if message == 'field_description' and k in ('fit_base_type_id', 'native_mesg_num', 'native_field_num', 'key'):
        return 'convention: named field_description'
    if isinstance(g, list) and g and isinstance(g[0], str) and o == g[0]:
        return 'convention: first string of a string array'
    if k.startswith('developer_') and isinstance(g, list) and g and o is not None and same(g[0], o):
        return 'convention: first element of a developer array'
    if k.startswith('developer_') and k in gfields and k not in ofields:
        base = dev_types.get(k)
        if base == 0x07:
            return 'convention: developer string not supported'
        if isinstance(g, float) and math.isnan(g):
            return 'convention: invalid developer value dropped'
        if base in DEV_INVALID and g == DEV_INVALID[base]:
            return 'convention: invalid developer value dropped'
    if k not in ofields:
        return 'only garmin'
    if k not in gfields:
        return 'only ours'
    return 'different'


def compare(path, fitjson, details):
    garmin, errors = garmin_messages(path)
    ours = our_messages(fitjson, path)
    by_type = collections.defaultdict(list)
    for m in ours:
        by_type[m['message']].append(m)
    descs = {d['key']: d for d in garmin.get('field_description_mesgs', [])}
    # native names of developer fields, from our own field_description messages
    native = {}
    for m in by_type.get('field_description', []):
        f = m['fields']
        if 'native_field_num' in f and 'name' in f['native_field_num']:
            native[(f['developer_data_index'].get('value'), f['field_definition_number'].get('value'))] = f['native_field_num']['name']
    # Garmin main fields that have sub-fields (so ours shows the sub-field instead)
    main_fields = {'product', 'device_type', 'data', 'avg_cadence', 'max_cadence', 'total_cycles', 'event_type_data',
                   'duration_value', 'target_value', 'custom_target_value_low', 'custom_target_value_high',
                   'avg_fractional_cadence', 'max_fractional_cadence', 'total_fractional_cycles', 'fractional_cadence',
                   'cadence', 'type', 'sport_bits_0'}
    stats = collections.defaultdict(collections.Counter)
    examples = collections.defaultdict(list)
    count_mismatch = []
    for key, glist in garmin.items():
        message = key[:-len('_mesgs')]
        if message.isdigit() or message == '':
            continue  # messages the Garmin profile does not name: ours are mesg_num_<n>
        olist = by_type.get(message, [])
        if len(olist) != len(glist):
            count_mismatch.append((message, len(glist), len(olist)))
        for i, (g, o) in enumerate(zip(glist, olist)):
            gfields = {}
            dev_types = {}
            for k, v in g.items():
                if k == 'developer_fields':
                    for dk, dv in (v or {}).items():
                        d = descs.get(dk, {})
                        name = native.get((d.get('developer_data_index'), d.get('field_definition_number'))) or d.get('field_name')
                        gfields['developer_' + str(name)] = dv
                        dev_types['developer_' + str(name)] = d.get('fit_base_type_id')
                    continue
                if v is None:
                    continue
                if isinstance(k, int):
                    k = '{}_field_num_{}'.format(message, k)
                gfields[k] = v
            for base in ('position', 'start_position', 'end_position', 'nec', 'swc'):
                if base + '_lat' in gfields and base + '_long' in gfields:
                    gfields[base] = (gfields.pop(base + '_lat') * SEMICIRCLE, gfields.pop(base + '_long') * SEMICIRCLE)
            ofields = {k: normalise_ours(v) for k, v in o['fields'].items()}
            for k in set(gfields) | set(ofields):
                if k not in ofields and k in main_fields:
                    outcome = 'convention: sub-field'
                else:
                    outcome = classify(message, k, gfields, ofields, dev_types)
                stats[(message, k)][outcome] += 1
                # examples of failing values first, then of conventions
                kept = examples[(message, k)]
                if outcome in FAILING and sum(1 for e in kept if e[3] in FAILING) < details:
                    kept.insert(0, (i, gfields.get(k), ofields.get(k), outcome))
                    del kept[details:]
                elif outcome != 'same' and len(kept) < details:
                    kept.append((i, gfields.get(k), ofields.get(k), outcome))
    return errors, count_mismatch, stats, examples


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--fitjson', default='.build/release/fitjson')
    parser.add_argument('--details', type=int, default=2, help='examples per field')
    parser.add_argument('--all', action='store_true', help='also list the fields that only differ by convention')
    parser.add_argument('files', nargs='+', help='FIT files, or folders of FIT files')
    args = parser.parse_args()
    paths = []
    for path in args.files:
        if os.path.isdir(path):
            paths.extend(sorted(os.path.join(path, f) for f in os.listdir(path) if f.lower().endswith('.fit')))
        else:
            paths.append(path)
    failed = []
    for path in paths:
        errors, count_mismatch, stats, examples = compare(path, args.fitjson, args.details)
        total = collections.Counter()
        for c in stats.values():
            total.update(c)
        failing = sum(total[k] for k in FAILING) + len(count_mismatch) + len(errors)
        print('{} {}: {} same, {} by convention, {} failing'.format(
            'FAIL' if failing else 'ok  ', path, total['same'],
            sum(v for k, v in total.items() if k.startswith('convention')), failing))
        if failing:
            failed.append(path)
        if errors:
            print('  garmin errors:', errors)
        for message, g, o in count_mismatch:
            print('  message count differs: {} garmin {} ours {}'.format(message, g, o))
        for (message, k), c in sorted(stats.items()):
            shown = {o: n for o, n in c.items() if o in FAILING or (args.all and o != 'same')}
            if shown:
                print('  {}.{}: {}  e.g. {}'.format(message, k, dict(c),
                      '; '.join('#{} garmin={} ours={}'.format(i, str(g)[:50], str(o)[:50]) for i, g, o, _ in examples[(message, k)])))
    print('{} of {} files agree with the Garmin FIT SDK'.format(len(paths) - len(failed), len(paths)))
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
