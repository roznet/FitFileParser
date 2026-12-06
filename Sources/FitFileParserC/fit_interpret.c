//
//  fit_interpret.c
//
//  Generic interpretation of a decoded message, the .generic parsing mode.
//  Plain C port of the Objective-C FitInterpretMesg: same logic, the NSMutableArray of
//  dynamic strings replaced by a byte buffer, and loads through memcpy (the original
//  dereferenced unaligned pointers).
//
//  Created by Brice Rosenzweig on 19/12/2020.
//

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fit_convert.h"
#include "fit_interpret.h"
#include "rzfit_c_field_info.h"

/// Format an array element the same way on every platform.
/// The fewest of 15, 16 or 17 significant digits that read back as the same double
/// (17 always does). Integers print without a decimal point: 439531, -1.
static void fit_interp_format_double(char * buf, size_t size, double value){
    for( int precision = 15; precision < 17; precision++ ){
        snprintf(buf, size, "%.*g", precision, value);
        if( strtod(buf, NULL) == value ){
            return;
        }
    }
    snprintf(buf, size, "%.17g", value);
}

FIT_UINT32 fit_interp_string_value( FIT_INTERP_FIELD * interp, FIT_UINT16 field){
    if( interp != NULL){
        for( FIT_UINT8 i=0;i<interp->string_count;i++){
            if( interp->string_fields[i] == field ){
                return interp->string_values[i];
            }
        }
    }
    return FIT_UINT32_INVALID;
}

void fit_interp_init( FIT_INTERP_STATE * interp ){
    memset(interp, 0, sizeof(FIT_INTERP_STATE));
}

void fit_interp_free( FIT_INTERP_STATE * interp ){
    free(interp->dynamic_bytes);
    interp->dynamic_bytes = NULL;
    interp->dynamic_capacity = 0;
    interp->dynamic_used = 0;
}

/// Start a new dynamic string, returns its index.
/// There is at most one per field, so FIT_INTERP_MAX_FIELD is never reached.
static FIT_UINT32 fit_interp_dynamic_begin( FIT_INTERP_STATE * interp ){
    if( interp->dynamic_count >= FIT_INTERP_MAX_FIELD ){
        return FIT_UINT32_INVALID;
    }
    FIT_UINT32 index = interp->dynamic_count++;
    interp->dynamic_offsets[index] = interp->dynamic_used;
    interp->dynamic_lengths[index] = 0;
    return index;
}

/// Drop the last dynamic string started (a field that turns out to be invalid).
static void fit_interp_dynamic_cancel( FIT_INTERP_STATE * interp ){
    if( interp->dynamic_count == 0 || interp->dynamic_count > FIT_INTERP_MAX_FIELD ){
        return;
    }
    interp->dynamic_count--;
    interp->dynamic_used = interp->dynamic_offsets[interp->dynamic_count];
}

/// Append bytes to the last dynamic string started.
static void fit_interp_dynamic_append( FIT_INTERP_STATE * interp, const char * bytes, size_t length ){
    if( interp->dynamic_count == 0 || interp->dynamic_count > FIT_INTERP_MAX_FIELD ){
        return;
    }
    if( (size_t)interp->dynamic_used + length > interp->dynamic_capacity ){
        size_t capacity = interp->dynamic_capacity ? interp->dynamic_capacity : 1024;
        while( capacity < (size_t)interp->dynamic_used + length ){
            capacity *= 2;
        }
        char * grown = realloc(interp->dynamic_bytes, capacity);
        if( grown == NULL ){
            return;
        }
        interp->dynamic_bytes = grown;
        interp->dynamic_capacity = (FIT_UINT32)capacity;
    }
    memcpy(interp->dynamic_bytes + interp->dynamic_used, bytes, length);
    interp->dynamic_used += (FIT_UINT32)length;
    interp->dynamic_lengths[interp->dynamic_count - 1] += (FIT_UINT32)length;
}

FIT_BOOL fit_interp_message( FIT_INTERP_STATE * interp, const FIT_CONVERT_STATE * state ){
    FIT_INTERP_FIELD * fields = &interp->fields;

    fields->date_count = 0;
    fields->double_count = 0;
    fields->string_count = 0;
    interp->dynamic_count = 0;
    interp->dynamic_used = 0;

    const FIT_UINT8 *mesg_buf = state->u.mesg;
    FIT_UINT8 field;
    const FIT_MESG_CONVERT * convert = &state->convert_table[state->mesg_index];
    FIT_UINT16 global_mesg_num = convert->global_mesg_num;
    FIT_UINT8 num_fields = convert->num_fields;
    fields->global_mesg_num = global_mesg_num;

    for (field = 0; field < num_fields; field++)
    {
        FIT_UINT8 base_type_num = convert->fields[field].base_type & FIT_BASE_TYPE_NUM_MASK;
        FIT_UINT8 base_type_size;
        FIT_UINT8 field_size;
        FIT_UINT8 field_num = convert->fields[field].num;

        if (base_type_num >= FIT_BASE_TYPES)
            continue;

        base_type_size = fit_base_type_sizes[base_type_num];
        FIT_FIELD_INFO field_info = rzfit_c_field_info( global_mesg_num, field_num, fields );
        bool added_double = false;
        bool added_string = false;
        bool added_date   = false;
        // 0: not an array, 1: array of typed values (named in swift), 2: numeric array
        FIT_UINT8 array_kind_field = 0;

        if( base_type_num==7){ // String
            const char * start = (const char*)mesg_buf;
            size_t use_size = 0;
            bool no_zero = true;
            for (field_size = 0; field_size < convert->fields[field].size; field_size += base_type_size){
                if( *mesg_buf == 0 ){
                    no_zero = false;
                }
                if( no_zero ){
                    use_size += base_type_size;
                }
                mesg_buf += base_type_size;
            }

            // an empty string is the FIT invalid string: no field
            if( use_size > 0 ){
                // decoded in swift: invalid UTF-8 gives "", as NSString did
                fields->string_values[ fields->string_count ] = fit_interp_dynamic_begin(interp);
                fields->string_types[ fields->string_count ] = FIT_TYPE_DYNAMIC_STRING;
                fit_interp_dynamic_append(interp, start, use_size);
                added_string = true;
            }
        }else{
            // More than one element: numeric values are joined as "a|b|c" in a dynamic string,
            // each with scale and offset applied. Invalid elements are skipped.
            bool is_array = convert->fields[field].size > base_type_size;
            bool in_array_string = false;
            // arrays of typed values (enums): the raw values are joined "a|b|c" and named in
            // swift (string_is_array); before, only the last valid element was kept
            bool typed_array = false;
            FIT_UINT32 array_string_index = FIT_UINT32_INVALID;
            int last_element = -1;
            // a byte array is one value (an id): invalid only if every byte is 0xFF
            bool all_bytes_invalid = true;

            for (field_size = 0; field_size < convert->fields[field].size; field_size += base_type_size)
            {
                bool element_typed = false;
                if( is_array ){
                    // added_double only says whether this element decoded to a double
                    added_double = false;
                }
                switch( base_type_num ){
                    case 1:
                    {
                        FIT_SINT8 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( val != FIT_SINT8_INVALID){
                            fields->double_values[fields->double_count] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 13://Byte: unsigned (it was read as a sint8)
                    {
                        FIT_UINT8 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( val != FIT_BYTE_INVALID ){
                            all_bytes_invalid = false;
                        }
                        if( val != FIT_BYTE_INVALID || is_array ){
                            fields->double_values[fields->double_count] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 0: // FIT_ENUM is FIT_UINT8
                    case 2: // FIT_UINT8
                    case 10: // FIT_UINT8Z: same size, but invalid is 0
                    {
                        FIT_UINT8 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( base_type_num == 10 ? val != FIT_UINT8Z_INVALID : val != FIT_UINT8_INVALID ){
                            if( field_info.fit_type != FIT_TYPE_NONE){
                                fields->string_values[ fields->string_count ] = val;
                                fields->string_types[ fields->string_count ] = field_info.fit_type;
                                added_string = true;
                                element_typed = true;
                            }else{
                                fields->double_values[ fields->double_count ] = (double)val;
                                added_double = true;
                            }
                        }
                        break;
                    }
                    case 3:
                    {
                        FIT_SINT16 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( val != FIT_SINT16_INVALID ){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 4:
                    case 11: // FIT_UINT16Z: same size, but invalid is 0
                    {
                        FIT_UINT16 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( base_type_num == 11 ? val != FIT_UINT16Z_INVALID : val != FIT_UINT16_INVALID ){
                            if( field_info.fit_type != FIT_TYPE_NONE){
                                fields->string_values[ fields->string_count ] = val;
                                fields->string_types[ fields->string_count ] = field_info.fit_type;
                                added_string = true;
                                element_typed = true;
                            }else{
                                fields->double_values[ fields->double_count ] = (double)val;
                                added_double = true;
                            }
                        }
                        break;
                    }
                    case 5:
                    {
                        FIT_SINT32 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( val != FIT_SINT32_INVALID ){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 6:
                    case 12: // FIT_UINT32Z: same size, but invalid is 0
                    {
                        FIT_UINT32 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( base_type_num == 12 ? val != FIT_UINT32Z_INVALID : val != FIT_UINT32_INVALID ){
                            if( (field_info.fit_flag & FIT_FLAG_DATE) == FIT_FLAG_DATE){
                                // Fit file are in seconds since UTC 00:00 Dec 31 1989 = -347241600
                                double ti = (double)val - 347241600;
                                fields->date_values[ fields->date_count ] = ti;
                                added_date = true;
                            }
                            else if( field_info.fit_type != FIT_TYPE_NONE){
                                fields->string_values[ fields->string_count ] = val;
                                fields->string_types[ fields->string_count ] = field_info.fit_type;
                                added_string = true;
                                element_typed = true;
                            }else{
                                fields->double_values[ fields->double_count ] = (double)val;
                                added_double = true;
                            }
                        }
                        break;
                    }
                    case 8:
                    {
                        FIT_FLOAT32 val;
                        FIT_UINT32 bits;
                        memcpy(&val, mesg_buf, sizeof(val));
                        memcpy(&bits, mesg_buf, sizeof(bits));
                        // the invalid value is all bits set, a NaN: compare the bits, since a
                        // NaN compares unequal to everything
                        if( bits != FIT_UINT32_INVALID ){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 9:
                    {
                        FIT_FLOAT64 val;
                        FIT_UINT64 bits;
                        memcpy(&val, mesg_buf, sizeof(val));
                        memcpy(&bits, mesg_buf, sizeof(bits));
                        // invalid is all bits set (a NaN), compared as bits
                        if( bits != FIT_UINT64_INVALID ){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 14:
                    {
                        FIT_SINT64 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( val != FIT_SINT64_INVALID){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                    case 15:
                    case 16: // FIT_UINT64Z: same size, but invalid is 0
                    {
                        FIT_UINT64 val;
                        memcpy(&val, mesg_buf, sizeof(val));
                        if( base_type_num == 16 ? val != FIT_UINT64Z_INVALID : val != FIT_UINT64_INVALID){
                            fields->double_values[ fields->double_count ] = (double)val;
                            added_double = true;
                        }
                        break;
                    }
                }
                // Numeric and enum arrays are joined as "a|b|c". An invalid element leaves its
                // slot empty ("a||c") so positions are kept; trailing invalid ones are dropped.
                // Date arrays keep the last valid element.
                if( is_array && (added_double || element_typed) ){
                    char formatted[32];
                    if( element_typed ){
                        // raw value, named in swift
                        snprintf(formatted, sizeof(formatted), "%u", (unsigned int)fields->string_values[ fields->string_count ]);
                    }else{
                        double element = fields->double_values[fields->double_count];
                        if( field_info.scale != FIT_SCALE_NONE){
                            element /= (double) field_info.scale;
                            if( field_info.offset != FIT_OFFSET_NONE ){
                                element -= (double)field_info.offset;
                            }
                        }
                        fit_interp_format_double(formatted, sizeof(formatted), element);
                    }
                    int element_index = field_size / base_type_size;
                    if( !in_array_string ){
                        in_array_string = true;
                        typed_array = element_typed;
                        array_string_index = fit_interp_dynamic_begin(interp);
                    }
                    // one separator per position: before the first valid element, one for each
                    // skipped position; after it, one for each position since the last valid one
                    int separators = last_element < 0 ? element_index : element_index - last_element;
                    for( int k = 0; k < separators; k++ ){
                        fit_interp_dynamic_append(interp, "|", 1);
                    }
                    fit_interp_dynamic_append(interp, formatted, strlen(formatted));
                    last_element = element_index;
                    // In array we are converting values into strings
                    added_double = false;
                }
                if( in_array_string ){
                    fields->string_values[ fields->string_count ] = array_string_index;
                    fields->string_types[ fields->string_count ] = typed_array ? field_info.fit_type : FIT_TYPE_DYNAMIC_STRING;
                    added_string = true;
                }
                mesg_buf += base_type_size;
            }
            array_kind_field = in_array_string ? (typed_array ? 1 : 2) : 0;
            if( base_type_num == 13 && all_bytes_invalid ){
                // every byte 0xFF: the field is invalid
                if( in_array_string ){
                    fit_interp_dynamic_cancel(interp);
                }
                added_double = false;
                added_string = false;
            }
        }
        if( added_double ){
            if( fields->double_count < FIT_MAX_FIELD_COUNT ){
                // scale and offset are applied once the whole message is read (below)
                fields->double_fields[ fields->double_count ] = field_num;
                fields->double_count++;
            }
        }
        else if( added_string ){
            if( fields->string_count < FIT_MAX_FIELD_COUNT ){
                fields->string_is_array[ fields->string_count ] = array_kind_field;
                fields->string_fields[ fields->string_count ] = field_num;
                fields->string_count++;
            }
        }else if( added_date ){
            if( fields->date_count < FIT_MAX_FIELD_COUNT ){
                fields->date_fields[ fields->date_count ] = field_num;
                fields->date_count++;
            }
        }
    }
    // Now do a loop for fix strings that have pending types
    // this means the depending field wasn't populated in the first loop
    for (field = 0; field < fields->string_count; field++){
        if( fields->string_types[ field ] == FIT_TYPE_PENDING ){
            FIT_UINT16 field_num = fields->string_fields[ field ];
            FIT_FIELD_INFO field_info = rzfit_c_field_info( global_mesg_num, field_num, fields );
            fields->string_types[ field ] = field_info.fit_type;
        }
    }
    // Scale and offset, with the field info of the complete message: a sub-field depends on
    // another field (duration_time is duration_value / 1000 when duration_type is time), which
    // may come later in the message
    for (FIT_UINT8 i = 0; i < fields->double_count; i++){
        FIT_FIELD_INFO field_info = rzfit_c_field_info( global_mesg_num, fields->double_fields[ i ], fields );
        if( field_info.scale != FIT_SCALE_NONE){
            fields->double_values[ i ] /= (double) field_info.scale;
            if( field_info.offset != FIT_OFFSET_NONE ){
                fields->double_values[ i ] -= (double)field_info.offset;
            }
        }
    }
    return FIT_TRUE;
}

FIT_BOOL fit_interp_to_reference( const FIT_CONVERT_STATE * state, void * out, FIT_UINT16 out_size ){
    const FIT_MESG_CONVERT * convert = &state->convert_table[state->mesg_index];
    const FIT_MESG_DEF * reference = Fit_GetMesgDef(convert->global_mesg_num);
    if( reference == FIT_NULL || Fit_GetMesgSize(convert->global_mesg_num) > out_size ){
        return FIT_FALSE;
    }
    Fit_InitMesg(reference, out);
    for( FIT_UINT8 field = 0; field < convert->num_fields; field++ ){
        FIT_UINT8 field_num = convert->fields[field].num;
        FIT_UINT8 size = convert->fields[field].size;
        FIT_FIELD_DEF field_def = Fit_GetFieldDef(reference, field_num);
        if( field_def.field_def_num == FIT_FIELD_NUM_INVALID ){
            continue;
        }
        FIT_UINT8 base_type_num = field_def.base_type & FIT_BASE_TYPE_NUM_MASK;
        bool any_size = base_type_num == (FIT_BASE_TYPE_STRING & FIT_BASE_TYPE_NUM_MASK)
                     || base_type_num == (FIT_BASE_TYPE_BYTE & FIT_BASE_TYPE_NUM_MASK);
        if( !any_size && size != field_def.size ){
            continue;
        }
        FIT_UINT16 offset = Fit_GetFieldOffset(reference, field_num);
        if( offset == FIT_UINT16_INVALID ){
            continue;
        }
        FIT_UINT8 copy = size < field_def.size ? size : field_def.size;
        memcpy((FIT_UINT8 *)out + offset, &state->u.mesg[convert->fields[field].offset_local], copy);
        if( base_type_num == (FIT_BASE_TYPE_STRING & FIT_BASE_TYPE_NUM_MASK) && copy < field_def.size ){
            // a shorter string: terminate it (the invalid string fill is 0 already)
            ((FIT_UINT8 *)out)[offset + copy] = 0;
        }
    }
    return FIT_TRUE;
}
