#import "Bridge.h"
#import "DeviceLink.h"
#include "IccCmm.h"
#include "IccProfLibVer.h"
#include "IccProfile.h"
#include "IccTagLut.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <stdexcept>
#include <vector>

namespace {
void check(icStatusCMM status)
{
    if (status != icCmmStatOk)
        throw std::runtime_error(CIccCmm::GetStatusText(status));
}

void addProfile(CIccCmm &cmm, NSString *name, icRenderingIntent intent, icXformInterp interpolation)
{
    NSString *path = [NSBundle.mainBundle pathForResource:name ofType:@"icc"];
    if (!path)
        throw std::runtime_error("Missing bundled RGB profile.");
    check(cmm.AddXform(path.fileSystemRepresentation, intent, interpolation));
}

void beginRGB(CIccCmm &cmm)
{
    check(cmm.Begin());
    if (cmm.GetSourceSpace() != icSigRgbData || cmm.GetDestSpace() != icSigRgbData ||
        cmm.GetSourceSamples() != 3 || cmm.GetDestSamples() != 3)
        throw std::runtime_error("Expected an RGB to RGB profile chain.");
}

NSString *transformName(const CIccXform *xform)
{
    if (!xform || !xform->GetProfile())
        return @"ICC";
    if (xform->GetXformType() == icXformTypeMatrixTRC)
        return @"Matrix/TRC";

    // The CMM loads tags on demand. Show the direction's sole loaded transform
    // rather than inferring a LUT number from the requested rendering intent.
    NSString *kind = xform->GetXformType() == icXformTypeMpe ? @"MPE" : @"LUT";
    NSString *name = nil;
    for (const auto &entry : xform->GetProfile()->m_Tags) {
        if (!entry.pTag)
            continue;
        const auto sig = entry.TagInfo.sig;
        const bool forward = (sig >= icSigAToB0Tag && sig <= icSigAToB3Tag) ||
                             (sig >= icSigDToB0Tag && sig <= icSigDToB3Tag);
        const bool reverse = (sig >= icSigBToA0Tag && sig <= icSigBToA3Tag) ||
                             (sig >= icSigBToD0Tag && sig <= icSigBToD3Tag);
        if (!(xform->IsInput() ? forward : reverse))
            continue;
        if (name)
            return kind;
        name = [NSString stringWithFormat:@"%c2%c%c", int(sig >> 24),
                int((sig >> 8) & 255), int(sig & 255)];
    }
    return name ? name : kind;
}

float unit(float value)
{
    if (!std::isfinite(value))
        throw std::runtime_error("A color transform returned a non-finite value.");
    return std::clamp(value, 0.0f, 1.0f);
}

uint8_t rgb8(float value)
{
    return static_cast<uint8_t>(std::lround(unit(value) * 255.0f));
}

float linear(float v)
{
    return v <= 0.04045f ? v / 12.92f : std::pow((v + 0.055f) / 1.055f, 2.4f);
}

float encoded(float v)
{
    v = unit(v);
    return v <= 0.0031308f ? v * 12.92f : 1.055f * std::pow(v, 1.0f / 2.4f) - 0.055f;
}

void buildTable(CIccCLUT &lut, const LabSettings &s, bool neutral)
{
    if (!lut.Init(static_cast<icUInt8Number>(s.grid)))
        throw std::runtime_error("Could not allocate the RGB lookup table.");
    const float gain = std::exp2(s.exposure);
    const float warmth[] = {s.warmth, 0.0f, -s.warmth};
    float axis[65];
    for (int i = 0; i < s.grid; ++i) {
        const float x = float(i) / float(s.grid - 1);
        axis[i] = neutral ? x : linear(x) * gain;
    }

    // iccDEV stores the last input channel (blue) at unit node stride.
    float *node = lut.GetData(0);
    for (int r = 0; r < s.grid; ++r)
        for (int g = 0; g < s.grid; ++g)
            for (int b = 0; b < s.grid; ++b) {
                float rgb[] = {axis[r], axis[g], axis[b]};
                if (neutral) {
                    node = std::copy_n(rgb, 3, node);
                    continue;
                }
                const float y = 0.2126f * rgb[0] + 0.7152f * rgb[1] + 0.0722f * rgb[2];
                for (int c = 0; c < 3; ++c) {
                    float v = y + s.saturation * (rgb[c] - y);
                    v = 0.18f + (v - 0.18f) * s.contrast;
                    *node++ = encoded(v * (1.0f + 0.35f * warmth[c]));
                }
            }
    if (!lut.Begin())
        throw std::runtime_error("Could not initialize the RGB lookup table.");
}

LabFrames *render(NSData *source, NSData *floatRGB, NSData *profile, NSData *proofData,
                  NSData *linkData, NSData *cubeData, NSData *cachedAdjustmentLink, LabSettings s)
{
    const size_t pixels = source.length / 4;
    if (source.length % 4 || !pixels || pixels > 2048 * 2048 ||
        (floatRGB && floatRGB.length != pixels * 3 * sizeof(float)))
        throw std::runtime_error("Invalid preview dimensions or float RGB buffer.");
    if (!profile.length || profile.length > UINT32_MAX || proofData.length > UINT32_MAX ||
        linkData.length > UINT32_MAX || (linkData && cubeData))
        throw std::runtime_error("Invalid color profile or adjustment inputs.");
    if (s.intent < 0 || s.intent > static_cast<int>(icAbsoluteColorimetric))
        throw std::runtime_error("Unknown rendering intent.");
    if (s.grid < 2 || s.grid > 65)
        throw std::runtime_error("Expected an RGB lookup table grid between 2 and 65.");

    // The proof device and the sRGB screen/export space can be different.
    // AddXform borrows its memory until Begin completes.
    const auto intent = static_cast<icRenderingIntent>(s.intent);
    const auto interp = s.profileTetrahedral ? icInterpTetrahedral : icInterpLinear;
    __attribute__((objc_precise_lifetime)) NSMutableData *target = s.direct ? nil : [proofData mutableCopy];
    auto addTarget = [&](CIccCmm &cmm, icRenderingIntent rendering) {
        if (target)
            check(cmm.AddXform(static_cast<icUInt8Number *>(target.mutableBytes),
                               static_cast<icUInt32Number>(target.length), rendering, interp));
        else
            addProfile(cmm, @"sRGB_D65_MAT", rendering, interp);
    };
    CIccCmm proof(icSigRgbData, icSigRgbData, true);
    if (!s.direct && !s.assign) {
        addProfile(proof, @"sRGB_v4_ICC_preference", intent, interp);
        addTarget(proof, intent);
        beginRGB(proof);
    }
    __attribute__((objc_precise_lifetime)) NSMutableData *outputICC = s.direct ? nil : [profile mutableCopy];
    CIccCmm display(icSigRgbData, icSigRgbData, true);
    NSString *summary = @"Direct RGB";
    if (!s.direct) {
        const auto displayIntent = s.assign ? intent : icRelativeColorimetric;
        addTarget(display, displayIntent);
        check(display.AddXform(static_cast<icUInt8Number *>(outputICC.mutableBytes),
                               static_cast<icUInt32Number>(profile.length),
                               displayIntent, interp));
        beginRGB(display);
        const CIccCmm &selected = s.assign ? display : proof;
        summary = [NSString stringWithFormat:@"%@ -> %@", transformName(selected.GetFirstXform()),
                   transformName(selected.GetLastXform())];
    }

    CIccCmm link(icSigUnknownData, icSigUnknownData, true);
    if (linkData) {
        __attribute__((objc_precise_lifetime)) NSMutableData *data = [linkData mutableCopy];
        check(link.AddXform(static_cast<icUInt8Number *>(data.mutableBytes),
                            static_cast<icUInt32Number>(data.length), icPerceptual,
                            s.tetrahedral ? icInterpTetrahedral : icInterpLinear));
        beginRGB(link);
    }
    CIccCLUT cube(3, 3);
    if (cubeData) {
        const int g = s.cubeGrid;
        if (g < 2 || g > 65 || cubeData.length != size_t(g * g * g * 3) * sizeof(float) ||
            !cube.Init(static_cast<icUInt8Number>(g)))
            throw std::runtime_error("Invalid 3D Cube size.");
        for (int c = 0; c < 3; ++c) {
            const float span = s.cubeMax[c] - s.cubeMin[c];
            if (!std::isfinite(span) || span <= 0)
                throw std::runtime_error("Invalid 3D Cube domain.");
        }
        std::memcpy(cube.GetData(0), cubeData.bytes, cubeData.length);
        if (!cube.Begin())
            throw std::runtime_error("Could not initialize the imported Cube.");
    }
    auto interpolate = [&](CIccCLUT &table, float *out, const float *in) {
        if (s.tetrahedral)
            table.Interp3dTetra(out, in);
        else
            table.Interp3d(out, in);
    };
    // Neutral edits bypass interpolation to preserve half-step rounding.
    // Only the DeviceLink needs an identity table on a neutral cache miss.
    const bool neutral = s.exposure == 0 && s.warmth == 0 && s.saturation == 1 && s.contrast == 1;
    const bool unchanged = neutral && !linkData && !cubeData;
    CIccCLUT lut(3, 3);
    if (!neutral || !cachedAdjustmentLink)
        buildTable(lut, s, neutral);
    const auto *src = static_cast<const uint8_t *>(source.bytes);
    const auto *sourceFloats = static_cast<const float *>(floatRGB.bytes);
    NSMutableData *managed = [source mutableCopy], *edited = [source mutableCopy];
    NSMutableData *difference = [source mutableCopy];
    NSMutableData *precise = s.highPrecision ? [NSMutableData dataWithLength:pixels * 3 * sizeof(float)] : nil;
    auto *base = static_cast<uint8_t *>(managed.mutableBytes);
    auto *out = static_cast<uint8_t *>(edited.mutableBytes);
    auto *diff = static_cast<uint8_t *>(difference.mutableBytes);
    auto *floatOut = static_cast<float *>(precise.mutableBytes);
    uint64_t sum = 0, proofSum = 0;
    int peak = 0, proofPeak = 0;
    constexpr size_t batch = 16384;
    std::vector<float> rgb(batch * 3), matrix(batch * 3);
    for (size_t start = 0; start < pixels; start += batch) {
        const auto n = static_cast<icUInt32Number>(std::min(batch, pixels - start));
        if (floatRGB) {
            [floatRGB getBytes:rgb.data() range:NSMakeRange(start * 3 * sizeof(float), n * 3 * sizeof(float))];
            for (unsigned i = 0; i < 3 * n; ++i)
                if (!std::isfinite(rgb[i]))
                    throw std::runtime_error("Non-finite RGB input.");
        } else {
            for (unsigned i = 0; i < n; ++i)
                for (size_t c = 0; c < 3; ++c)
                    rgb[i * 3 + c] = src[4 * (start + i) + c] / 255.0f;
        }
        if (!s.direct) {
            if (s.assign)
                std::copy_n(rgb.data(), 3 * n, matrix.data());
            else
                check(proof.Apply(matrix.data(), rgb.data(), n));
            check(display.Apply(rgb.data(), matrix.data(), n));
        }
        if (linkData)
            check(link.Apply(matrix.data(), rgb.data(), n));
        for (unsigned i = 0; i < n; ++i) {
            const float *p = rgb.data() + i * 3;
            const float *input = linkData ? matrix.data() + i * 3 : p;
            float cubeResult[3], adjusted[3];
            if (cubeData) {
                float mapped[3];
                for (int c = 0; c < 3; ++c)
                    mapped[c] = unit((p[c] - s.cubeMin[c]) / (s.cubeMax[c] - s.cubeMin[c]));
                interpolate(cube, cubeResult, mapped);
                input = cubeResult;
            }
            if (!neutral) {
                float normalized[3];
                for (int c = 0; c < 3; ++c)
                    normalized[c] = unit(input[c]);
                interpolate(lut, adjusted, normalized);
                input = adjusted;
            }
            for (size_t c = 0; c < 3; ++c) {
                const size_t k = 4 * (start + i) + c;
                base[k] = s.direct && !floatRGB ? src[k] : rgb8(p[c]);
                const int proofDelta = std::abs(base[k] - src[k]);
                proofSum += static_cast<uint64_t>(proofDelta);
                proofPeak = std::max(proofPeak, proofDelta);
                out[k] = unchanged ? base[k] : rgb8(input[c]);
                const int delta = std::abs(out[k] - src[k]);
                sum += static_cast<uint64_t>(delta);
                peak = std::max(peak, delta);
                diff[k] = static_cast<uint8_t>(std::min(255, delta * 12));
                if (floatOut) {
                    // Keep the original precision at each stage. Delta is the
                    // displayed RGB8 diagnostic, including amplification and clipping.
                    const size_t j = 3 * (start + i) + c;
                    switch (s.exportPanel) {
                    case LabPanelSource:
                        floatOut[j] = sourceFloats ? sourceFloats[j] : src[k] / 255.0f;
                        break;
                    case LabPanelManaged: floatOut[j] = p[c]; break;
                    case LabPanelEdited:  floatOut[j] = input[c]; break;
                    case LabPanelDelta:   floatOut[j] = diff[k] / 255.0f; break;
                    }
                }
            }
        }
    }
    LabFrames *frames = [LabFrames new];
    frames.managed = managed;
    frames.edited = edited;
    frames.exportFloatRGB = precise;
    frames.difference = difference;
    frames.adjustmentLink = cachedAdjustmentLink ? cachedAdjustmentLink :
        LabMakeDeviceLink(lut.GetData(0), s.grid, s.tetrahedral);
    const double samples = static_cast<double>(3 * pixels);
    frames.proofMean = double(proofSum) / samples;
    frames.proofPeak = proofPeak;
    frames.meanDelta = double(sum) / samples;
    frames.peakDelta = peak;
    frames.libraryVersion = @ICCPROFLIBVER;
    frames.transformSummary = summary;
    return frames;
}
} // namespace

@implementation LabFrames
+ (instancetype)applyToRGBA:(NSData *)source floatRGB:(NSData *)floatRGB outputProfile:(NSData *)profile
               proofProfile:(NSData *)proof deviceLink:(NSData *)link cube:(NSData *)cube
       cachedAdjustmentLink:(NSData *)cachedAdjustmentLink
                   settings:(LabSettings)settings error:(NSError **)error
{
    try {
        return render(source, floatRGB, profile, proof, link, cube, cachedAdjustmentLink, settings);
    } catch (const std::exception &e) {
        if (error)
            *error = [NSError errorWithDomain:@"ColorLab.Render" code:1
                userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:e.what()]}];
        return nil;
    }
}
@end
