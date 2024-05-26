#import <Foundation/Foundation.h>
#import <zlib.h>
#import "Benchmark.h"
#import "SpectralTIFF.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LabPanel) {
    LabPanelEdited,
    LabPanelSource,
    LabPanelManaged,
    LabPanelDelta
};

typedef struct {
    int grid;
    bool tetrahedral;
    bool profileTetrahedral;
    bool assign;
    bool direct;
    bool highPrecision;
    LabPanel exportPanel;
    int intent;
    float exposure;
    float contrast;
    float saturation;
    float warmth;
    int cubeGrid;
    float cubeMin[3];
    float cubeMax[3];
} LabSettings;

@interface LabFrames : NSObject
@property(nonatomic, copy) NSData *managed;
@property(nonatomic, copy) NSData *edited;
// Packed native Float32 RGB, without alpha. Present when highPrecision is set.
@property(nonatomic, strong, nullable) NSData *exportFloatRGB;
@property(nonatomic, copy) NSData *difference;
@property(nonatomic, copy) NSData *adjustmentLink;
@property(nonatomic) double proofMean;
@property(nonatomic) int proofPeak;
@property(nonatomic, copy) NSString *libraryVersion;
@property(nonatomic, copy) NSString *transformSummary;
@property(nonatomic) double meanDelta;
@property(nonatomic) int peakDelta;
+ (nullable instancetype)applyToRGBA:(NSData *)source
                           floatRGB:(nullable NSData *)floatRGB
                      outputProfile:(NSData *)profile
                       proofProfile:(nullable NSData *)proof
                         deviceLink:(nullable NSData *)link
                               cube:(nullable NSData *)cube
               cachedAdjustmentLink:(nullable NSData *)cachedAdjustmentLink
                           settings:(LabSettings)settings
                              error:(NSError **)error
    NS_SWIFT_NAME(apply(rgba:floatRGB:profile:proof:link:cube:cachedAdjustmentLink:settings:));
@end

NS_ASSUME_NONNULL_END
