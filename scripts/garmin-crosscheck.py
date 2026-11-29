#!/usr/bin/env python3
"""
Compare `fitjson dump` (.generic) with the Garmin FIT Python SDK, field by field.

    scripts/garmin-crosscheck.py [--fitjson PATH] [--details N] file.fit [...]

Needs `pip install garmin-fit-sdk`. Messages are matched by type and order. For each
(message, field) it counts values that agree, differ, or are only in one of the two, and
prints the fields with differences, with examples. Known differences in conventions are
normalised first:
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
"""
import argparse
import collections
import json
import math
import re
import subprocess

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
            try:
                return [float(x) for x in name.split('|')]
            except ValueError:
                return name
        return name
    return None


UNKNOWN_ENUM = re.compile(r'^[a-z_0-9]+?_(\d+)$')


def same(a, b):
    if isinstance(a, int) and isinstance(b, str):
        m = UNKNOWN_ENUM.match(b)
        if m and int(m.group(1)) == a:
            return True
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and not isinstance(a, bool) and not isinstance(b, bool):
        if math.isnan(float(a)) or math.isnan(float(b)):
            return math.isnan(float(a)) and math.isnan(float(b))
        return abs(float(a) - float(b)) <= 1e-6 * max(1.0, abs(float(a)), abs(float(b)))
    return str(a) == str(b)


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
            for k, v in g.items():
                if k == 'developer_fields':
                    for dk, dv in (v or {}).items():
                        d = descs.get(dk, {})
                        name = native.get((d.get('developer_data_index'), d.get('field_definition_number'))) or d.get('field_name')
                        gfields['developer_' + str(name)] = dv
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
                    outcome = 'sub-field (convention)'
                elif k not in ofields and message == 'field_description' and k == 'key':
                    continue
                elif k not in ofields:
                    outcome = 'only garmin'
                elif k not in gfields:
                    outcome = 'only ours'
                else:
                    outcome = 'same' if same(gfields[k], ofields[k]) else 'different'
                stats[(message, k)][outcome] += 1
                if outcome != 'same' and len(examples[(message, k)]) < details:
                    examples[(message, k)].append((i, gfields.get(k), ofields.get(k)))
    return errors, count_mismatch, stats, examples


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--fitjson', default='.build/release/fitjson')
    parser.add_argument('--details', type=int, default=2, help='examples per field')
    parser.add_argument('files', nargs='+')
    args = parser.parse_args()
    for path in args.files:
        errors, count_mismatch, stats, examples = compare(path, args.fitjson, args.details)
        total = collections.Counter()
        for c in stats.values():
            total.update(c)
        print('#### {}: {}'.format(path, dict(total)))
        if errors:
            print('  garmin errors:', errors)
        for message, g, o in count_mismatch:
            print('  message count differs: {} garmin {} ours {}'.format(message, g, o))
        for (message, k), c in sorted(stats.items()):
            if set(c) - {'same'}:
                print('  {}.{}: {}  e.g. {}'.format(message, k, dict(c),
                      '; '.join('#{} garmin={} ours={}'.format(i, str(g)[:50], str(o)[:50]) for i, g, o in examples[(message, k)])))


if __name__ == '__main__':
    main()
