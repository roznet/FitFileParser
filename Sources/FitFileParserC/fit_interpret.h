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

}FIT_INTERP_FIELD;

extern FIT_UINT32 fit_interp_string_value( FIT_INTERP_FIELD * _Nullable interp, FIT_UINT16 field);
