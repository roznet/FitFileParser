//
//  fit_interpret.h
//
//  Generic interpretation of a decoded FIT message (the .generic parsing mode): the
//  values of every field, split into doubles, strings (enum values or dynamic strings)
//  and dates, with the field info from the generated rzfit_c_field_info.c.
//
//  Created by Brice Rosenzweig on 19/12/2020.
//

#pragma once
#include "fit_config.h"
#include "fit_convert.h"

// Must be larger than FIT_MAX_FIELD_COUNT: values are written at index *_count before the count is
// checked against this limit, so the count must never be able to reach it
#define FIT_INTERP_MAX_FIELD (FIT_MAX_FIELD_COUNT+1)
// Note this assume there are less than 0xFE type, currently number is 164...
#define FIT_TYPE_DYNAMIC_STRING 0xFF
#define FIT_TYPE_PENDING 0xFE

typedef struct {
    FIT_UINT16 global_mesg_num;
    FIT_UINT16 field_num;

    FIT_UINT8 double_count;
    FIT_UINT8 string_count;
    FIT_UINT8 date_count;

    FIT_UINT16 string_fields[FIT_INTERP_MAX_FIELD];
    FIT_UINT16 double_fields[FIT_INTERP_MAX_FIELD];
    FIT_UINT16 date_fields[FIT_INTERP_MAX_FIELD];

    double double_values[FIT_INTERP_MAX_FIELD];
    double date_values[FIT_INTERP_MAX_FIELD]; // seconds since 2001-01-01 UTC (Foundation reference date)
    FIT_UINT32 string_values[FIT_INTERP_MAX_FIELD];
    FIT_UINT8 string_types[FIT_INTERP_MAX_FIELD];
    // 0 for a single value or a string from the file.
    // 1 if the string is an array of typed values: string_values is then a dynamic string of
    // raw values "a|b|c" (empty slot for an invalid element), to name with string_types.
    // 2 if it is a numeric array: a dynamic string of formatted values "a|b|c".
    FIT_UINT8 string_is_array[FIT_INTERP_MAX_FIELD];

}FIT_INTERP_FIELD;

extern FIT_UINT32 fit_interp_string_value( FIT_INTERP_FIELD * _Nullable interp, FIT_UINT16 field);

/// Interpreter state: the fields of the last message and the dynamic strings they point to
/// (strings from the file, and numeric arrays joined as "a|b|c"). Allocate it, then call
/// fit_interp_init once and fit_interp_free when done.
typedef struct {
    FIT_INTERP_FIELD fields;
    // dynamic string i is dynamic_bytes[dynamic_offsets[i] ..< +dynamic_lengths[i]], UTF-8 as
    // found in the file (not validated, not NUL-terminated)
    FIT_UINT16 dynamic_count;
    FIT_UINT32 dynamic_offsets[FIT_INTERP_MAX_FIELD];
    FIT_UINT32 dynamic_lengths[FIT_INTERP_MAX_FIELD];
    char * _Nullable dynamic_bytes;
    FIT_UINT32 dynamic_capacity;
    FIT_UINT32 dynamic_used;
} FIT_INTERP_STATE;

extern void fit_interp_init( FIT_INTERP_STATE * _Nonnull interp );
extern void fit_interp_free( FIT_INTERP_STATE * _Nonnull interp );
/// Interpret the message `convert` just decoded. Returns FIT_TRUE.
extern FIT_BOOL fit_interp_message( FIT_INTERP_STATE * _Nonnull interp, const FIT_CONVERT_STATE * _Nonnull convert );

/// Copy the message `convert` just decoded in raw (.generic) mode into the layout of its
/// generated struct (rzfit_c_reference_mesg.h, the one .fast reads), matching fields by
/// number: in raw mode fields are in the order of the file, not of the struct. Fields the
/// struct lacks are dropped, missing ones stay invalid; strings and byte arrays are cut or
/// padded, other fields must have the struct's size. FIT_FALSE if there is no such struct
/// or it is larger than out_size.
extern FIT_BOOL fit_interp_to_reference( const FIT_CONVERT_STATE * _Nonnull convert, void * _Nonnull out, FIT_UINT16 out_size );
