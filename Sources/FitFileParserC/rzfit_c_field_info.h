//
//  rzfit_c_field_info.h
//
//  Field info (scale, offset, type, unit, flags) for each message field, from the
//  generated rzfit_c_field_info.c. Used by the generic interpreter.
//
//  Created by Brice Rosenzweig on 19/12/2020.
//

#pragma once
#include "fit.h"
#include "fit_interpret.h"

typedef FIT_UINT8 FIT_TYPE;
typedef FIT_UINT8 FIT_UNIT;

#define FIT_TYPE_NONE 0
#define FIT_UNIT_NONE 0
#define FIT_OFFSET_NONE 0
#define FIT_SCALE_NONE 0

#define FIT_FLAG_NONE      0b0000
#define FIT_FLAG_DATE      0b0001
#define FIT_FLAG_REL       0b0010
#define FIT_FLAG_PENDING   0b0100

typedef struct {
    double       scale;  // 0 (FIT_SCALE_NONE) or the profile scale: value = raw / scale - offset
    double       offset; // 0 (FIT_OFFSET_NONE) or the profile offset
    FIT_TYPE     fit_type; // 0 or type
    FIT_UNIT     fit_unit; // 0 or unit
    FIT_UINT8Z   fit_flag; //
} FIT_FIELD_INFO;

extern FIT_FIELD_INFO rzfit_c_field_info( FIT_UINT16 global_mesg_num, FIT_UINT16 field, FIT_INTERP_FIELD * _Nullable interp );
