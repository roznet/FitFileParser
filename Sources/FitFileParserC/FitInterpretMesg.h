//
//  Header.h
//  
//
//  Created by Brice Rosenzweig on 19/12/2020.
//

@import Foundation;
#include "fit_interpret.h"

@interface FitInterpretMesg : NSObject

@property (nonatomic,assign) FIT_INTERP_FIELD fields;
@property (nonatomic,readonly,nonnull) NSArray<NSString*>* dynamicStrings;

-(BOOL)interpret:(nonnull FIT_CONVERT_STATE*)state;
/// Pointer to the fields of the last interpreted message, valid as long as this object.
/// Use from swift instead of `fields`, which copies the (large) struct on every access
-(nonnull const FIT_INTERP_FIELD*)fieldsPointer;

@end
