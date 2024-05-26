#pragma once
#import <Foundation/Foundation.h>

// The creative table contains grid^3 RGB triples in blue-fastest ICC order.
NSData *LabMakeDeviceLink(const float *table, int grid, bool tetrahedral);
