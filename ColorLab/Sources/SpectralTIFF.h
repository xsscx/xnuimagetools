#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Oriented, pixel-centre sampled preview. Empty composite/profile means raw only.
NS_SWIFT_SENDABLE
@interface LabSpectrum : NSObject {
@private
    BOOL _flipColumns, _flipRows;
}
@property(nonatomic, readonly) NSInteger width;
@property(nonatomic, readonly) NSInteger height;
@property(nonatomic, readonly) NSInteger sourceWidth;
@property(nonatomic, readonly) NSInteger sourceHeight;
@property(nonatomic, readonly) NSInteger channels;
@property(nonatomic, readonly) NSInteger bits;
@property(nonatomic, readonly, copy) NSString *sampleFormat;
@property(nonatomic, readonly) double startNM; // Both zero when the stored channels have no known wavelength axis.
@property(nonatomic, readonly) double endNM;
@property(nonatomic, readonly, copy) NSString *illuminant;
@property(nonatomic, readonly, copy) NSString *details;
@property(nonatomic, readonly, strong) NSData *samples;   // Interleaved native-endian source codes.
@property(nonatomic, readonly, strong) NSData *composite; // Opaque sRGB v4 RGBA8.
@property(nonatomic, readonly, copy) NSData *profile;     // Composite ICC profile.

- (NSInteger)sourceColumn:(NSInteger)column NS_SWIFT_NAME(sourceColumn(_:));
- (NSInteger)sourceRow:(NSInteger)row NS_SWIFT_NAME(sourceRow(_:));
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
+ (nullable LabSpectrum *)decode:(NSData *)data error:(NSError **)error NS_SWIFT_NAME(decode(_:));
@end

@interface LabTIFF : NSObject
@property(nonatomic) NSInteger width;
@property(nonatomic) NSInteger height;
@property(nonatomic) NSInteger channels;
@property(nonatomic) NSInteger bits;
@property(nonatomic) NSInteger displayedBand; // -1 for color, otherwise a zero-based source sample.
@property(nonatomic, copy) NSString *sampleFormat;
@property(nonatomic, copy) NSString *details;
@property(nonatomic, strong) NSData *rgb; // Interleaved, native-endian Float32 RGB.
@property(nonatomic, copy) NSData *profile;

+ (BOOL)canDelegateToImageIO:(NSData *)data NS_SWIFT_NAME(canDelegate(_:));
+ (nullable NSData *)displayRGBA:(NSData *)rgba
                  sourceProfile:(NSData *)source
                  outputProfile:(NSData *)output
                          error:(NSError **)error NS_SWIFT_NAME(displayRGBA(_:from:to:));
+ (nullable LabTIFF *)decode:(NSData *)data
                       edge:(NSInteger)edge
                       band:(NSInteger)band
              outputProfile:(NSData *)outputProfile
                      error:(NSError **)error NS_SWIFT_NAME(decode(_:edge:band:outputProfile:));
@end

NS_ASSUME_NONNULL_END
