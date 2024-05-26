#import "SpectralTIFF.h"
#include "IccCmm.h"
#include "IccProfile.h"
#include "IccTagMPE.h"
#include "IccUtil.h"
#include <tiffio.h>
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <vector>

namespace {
constexpr size_t MiB = 1024 * 1024;

// The reader borrows immutable NSData for the duration of one synchronous decode.
struct Input {
    const uint8_t *bytes;
    size_t length, offset = 0;

    static tmsize_t read(thandle_t handle, void *buffer, tmsize_t count)
    {
        auto &file = *static_cast<Input *>(handle);
        if (count <= 0) return 0;
        const auto n = std::min(size_t(count), file.length - file.offset);
        std::memcpy(buffer, file.bytes + file.offset, n);
        file.offset += n;
        return static_cast<tmsize_t>(n);
    }

    static toff_t seek(thandle_t handle, toff_t pos, int origin)
    {
        auto &file = *static_cast<Input *>(handle);
        if (origin == SEEK_CUR) pos += file.offset;
        else if (origin == SEEK_END) pos += file.length;
        else if (origin != SEEK_SET) return toff_t(-1);
        if (pos > file.length) return toff_t(-1);
        return file.offset = pos;
    }
};

struct Reader {
    Input input;
    std::unique_ptr<TIFF, decltype(&TIFFClose)> tif{nullptr, TIFFClose};
    uint32_t width = 0, height = 0;
    uint16_t bits = 0, channels = 0, format = 0, photo = 0, orientation = 0, planar = 0, codec = 0;

    explicit Reader(NSData *data) : input{static_cast<const uint8_t *>(data.bytes), data.length}
    {
        auto *options = TIFFOpenOptionsAlloc();
        if (!options) throw std::bad_alloc();
        TIFFOpenOptionsSetMaxSingleMemAlloc(options, 64 * MiB);
        TIFFOpenOptionsSetMaxCumulatedMemAlloc(options, 96 * MiB);
        tif.reset(TIFFClientOpenExt("Image", "rm", &input, Input::read,
            [](thandle_t, void *, tmsize_t) -> tmsize_t { return -1; }, Input::seek,
            [](thandle_t) { return 0; },
            [](thandle_t handle) -> toff_t { return static_cast<Input *>(handle)->length; },
            nullptr, nullptr, options));
        TIFFOpenOptionsFree(options);
        TIFF *t = tif.get();
        if (!t || !TIFFGetField(t, TIFFTAG_IMAGEWIDTH, &width) || !width ||
            !TIFFGetField(t, TIFFTAG_IMAGELENGTH, &height) || !height ||
            !TIFFGetField(t, TIFFTAG_PHOTOMETRIC, &photo))
            throw std::runtime_error("Could not read the TIFF image directory.");
        TIFFGetFieldDefaulted(t, TIFFTAG_BITSPERSAMPLE, &bits);
        TIFFGetFieldDefaulted(t, TIFFTAG_SAMPLESPERPIXEL, &channels);
        TIFFGetFieldDefaulted(t, TIFFTAG_SAMPLEFORMAT, &format);
        TIFFGetFieldDefaulted(t, TIFFTAG_ORIENTATION, &orientation);
        TIFFGetFieldDefaulted(t, TIFFTAG_PLANARCONFIG, &planar);
        TIFFGetFieldDefaulted(t, TIFFTAG_COMPRESSION, &codec);
        uint32_t depth = 1, tileDepth = 1;
        TIFFGetField(t, TIFFTAG_IMAGEDEPTH, &depth);
        TIFFGetField(t, TIFFTAG_TILEDEPTH, &tileDepth);
        if (depth != 1 || tileDepth != 1)
            throw std::runtime_error("Choose a 2D TIFF. Volume TIFFs require slice selection.");
        if (!channels || orientation < 1 || orientation > 8 ||
            (planar != PLANARCONFIG_CONTIG && planar != PLANARCONFIG_SEPARATE))
            throw std::runtime_error("Unsupported TIFF sample layout or orientation.");
    }

    bool gray() const { return photo == PHOTOMETRIC_MINISBLACK || photo == PHOTOMETRIC_MINISWHITE; }

    NSString *sampleFormat() const
    {
        if (!TIFFIsCODECConfigured(codec))
            throw std::runtime_error("This TIFF compression is unavailable. Try LZW or uncompressed TIFF.");
        if (!gray() && photo != PHOTOMETRIC_RGB && photo != PHOTOMETRIC_SEPARATED)
            throw std::runtime_error("Choose a TIFF with RGB, gray or separated samples.");
        const bool integer = (format == SAMPLEFORMAT_UINT || format == SAMPLEFORMAT_INT) &&
                             (bits == 8 || bits == 16 || bits == 32);
        const bool floating = format == SAMPLEFORMAT_IEEEFP && (bits == 16 || bits == 32 || bits == 64);
        if (!integer && !floating)
            throw std::runtime_error("Use Int or UInt 8/16/32, or Float 16/32/64 TIFF samples.");
        NSString *kind = floating ? @"Float" : format == SAMPLEFORMAT_INT ? @"Int" : @"UInt";
        return [kind stringByAppendingFormat:@"%u", bits];
    }

    bool delegate() const
    {
        if (format != SAMPLEFORMAT_UINT || bits > 8 || channels > 4) return false;
        if (gray() && channels > 2) return false;
        return bits < 8 || (!gray() && photo != PHOTOMETRIC_RGB) || !TIFFIsCODECConfigured(codec);
    }

    template<typename T> static T load(const uint8_t *p)
    {
        T value;
        std::memcpy(&value, p, sizeof(value));
        return value;
    }

    float sample(const uint8_t *p) const
    {
        if (format == SAMPLEFORMAT_IEEEFP) {
            if (bits == 16) return icF16toF(load<uint16_t>(p));
            if (bits == 32) return load<float>(p);
            return float(load<double>(p));
        }
        if (format == SAMPLEFORMAT_INT) {
            if (bits == 8) return load<int8_t>(p) / 127.0f;
            if (bits == 16) return load<int16_t>(p) / 32767.0f;
            return float(load<int32_t>(p) / 2147483647.0);
        }
        if (bits == 8) return *p / 255.0f;
        if (bits == 16) return load<uint16_t>(p) / 65535.0f;
        return float(load<uint32_t>(p) / 4294967295.0);
    }
};

void check(icStatusCMM status)
{
    if (status != icCmmStatOk) throw std::runtime_error(CIccCmm::GetStatusText(status));
}

bool spectralAxis(icColorSpaceSignature space)
{
    const auto type = icGetColorSpaceType(space);
    return type == icSigReflectanceSpectralData || type == icSigTransmisionSpectralData ||
           type == icSigRadiantSpectralData;
}

// A spectral PCS can be reconstructed from arbitrary device channels. Its
// range describes stored bands only when the profile maps them by identity.
icSpectralRange storedRange(CIccProfile &profile, uint16_t channels)
{
    const auto &header = profile.m_Header;
    if (spectralAxis(header.colorSpace)) {
        auto *tag = dynamic_cast<CIccTagSpectralRange *>(profile.FindTag(icSigDeviceSpectralRangeTag));
        if (tag && !tag->m_biSpectralRange.steps) return tag->m_spectralRange;
    }
    if (spectralAxis(static_cast<icColorSpaceSignature>(header.spectralPCS)) &&
        icGetSpectralSpaceSamples(&header) == channels) {
        auto *tag = dynamic_cast<CIccTagMultiProcessElement *>(profile.FindTag(icSigDToB3Tag));
        if (tag && !tag->NumElements() && tag->NumInputChannels() == channels &&
            tag->NumOutputChannels() == channels)
            return header.spectralRange;
    }
    return {};
}

struct Conversion {
    CIccCmm cmm{icSigUnknownData, icSigRgbData, true};
    uint16_t colors = 1;
    int alpha = -1;
    bool associated = false, invert = false, apply = false;
    icSpectralRange range{};
    NSString *illuminant = @"";

    void configure(const Reader &r, LabTIFF *result, NSData *output, bool spectrum = false)
    {
        result.profile = output;
        TIFF *t = r.tif.get();
        uint16_t count = 0, *extras = nullptr;
        TIFFGetField(t, TIFFTAG_EXTRASAMPLES, &count, &extras);
        if (count > r.channels) throw std::runtime_error("Invalid TIFF extra sample count.");
        for (int i = 0; i < count && result.displayedBand < 0; ++i) {
            if (extras[i] == EXTRASAMPLE_UNSPECIFIED) continue;
            if (alpha >= 0 || (extras[i] != EXTRASAMPLE_ASSOCALPHA && extras[i] != EXTRASAMPLE_UNASSALPHA))
                throw std::runtime_error("Choose a band to inspect this TIFF alpha layout.");
            alpha = r.channels - count + i;
            associated = extras[i] == EXTRASAMPLE_ASSOCALPHA;
        }

        uint32_t length = 0;
        void *bytes = nullptr;
        TIFFGetField(t, TIFFTAG_ICCPROFILE, &length, &bytes);
        const bool automatic = result.displayedBand < 0;
        if (automatic && !length && (r.photo == PHOTOMETRIC_SEPARATED ||
                                     (r.gray() && r.channels > 1 + (alpha >= 0))))
            result.displayedBand = 0;
        if (result.displayedBand >= 0) {
            alpha = -1;
            associated = false;
            result.details = [NSString stringWithFormat:@"Band %ld of %u | %@",
                              long(result.displayedBand + 1), r.channels,
                              automatic ? @"No profile, showing first band" : @"Raw samples in gray"];
            return;
        }
        colors = r.gray() ? 1 : 3;
        invert = r.photo == PHOTOMETRIC_MINISWHITE;
        if (r.channels < colors || (alpha >= 0 && alpha < colors))
            throw std::runtime_error("The TIFF does not contain the required color samples.");
        if (!length) {
            result.details = r.gray() ? @"Gray | No profile" : @"RGB | Assumed sRGB";
            return;
        }
        if (!bytes || length > 32 * MiB) throw std::runtime_error("Cannot read the TIFF color profile.");
        NSData *embedded = [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:NO];
        NSString *path = [NSBundle.mainBundle pathForResource:@"sRGB_v4_ICC_preference" ofType:@"icc"];
        NSData *v4 = path ? [NSData dataWithContentsOfFile:path] : nil;
        const bool isWorking = [embedded isEqualToData:output];
        if (r.photo == PHOTOMETRIC_RGB && (isWorking || (v4 && [embedded isEqualToData:v4]))) {
            result.profile = isWorking ? output : v4;
            result.details = isWorking ? @"RGB | sRGB" : @"RGB | ICC v4 sRGB";
            return;
        }

        // Hybrid TIFFs carry an ordinary RGB parent and an ICC.2 device profile.
        std::unique_ptr<CIccProfile> source(OpenIccProfile(static_cast<const uint8_t *>(bytes),
                                                          length, r.channels > 3));
        if (!source) throw std::runtime_error("The embedded TIFF profile could not be read.");
        const auto &header = source->m_Header;
        const bool spectral = header.spectralPCS != icSigNoSpectralData;
        if (spectrum && !spectral)
            throw std::runtime_error("The embedded profile has no spectral transform.");
        if (spectral) {
            if (icGetSpaceSamples(header.colorSpace) != r.channels || alpha >= 0)
                throw std::runtime_error("The spectral profile and stored TIFF channels do not match.");
            colors = r.channels;
            if (!v4) throw std::runtime_error("The bundled sRGB v4 profile is missing.");
            result.profile = v4;
            invert = false;
            if (spectrum) range = storedRange(*source, r.channels);
            auto light = source->getPccIlluminant();
            illuminant = light == icIlluminantD50 ? @"D50" :
                [NSString stringWithUTF8String:CIccInfo().GetIlluminantName(light)];
            result.details = [NSString stringWithFormat:@"%u channels to %u spectral samples | %@ to sRGB v4",
                              r.channels, icGetSpectralSpaceSamples(&header), illuminant];
        } else {
            if (r.photo == PHOTOMETRIC_SEPARATED ||
                header.colorSpace != (r.gray() ? icSigGrayData : icSigRgbData))
                throw std::runtime_error("This TIFF needs a matching RGB, gray or spectral profile.");
            result.details = r.gray() ? @"ICC gray to sRGB" : @"ICC RGB to sRGB";
        }
        check(cmm.AddXform(source.release(), spectral ? icAbsoluteColorimetric : icRelativeColorimetric,
                           icInterpTetrahedral));
        auto *dst = OpenIccProfile(static_cast<const uint8_t *>(result.profile.bytes),
                                   static_cast<icUInt32Number>(result.profile.length));
        if (!dst) throw std::runtime_error("Could not load the output sRGB profile.");
        check(cmm.AddXform(dst, icRelativeColorimetric, icInterpTetrahedral));
        check(cmm.Begin());
        if (cmm.GetSourceSamples() != colors || cmm.GetDestSpace() != icSigRgbData ||
            cmm.GetDestSamples() != 3)
            throw std::runtime_error("The TIFF profile chain does not produce RGB.");
        apply = true;
    }
};

// Sample the centre of each output pixel. Whole unselected strips/tiles can be skipped.
size_t axisSize(uint32_t extent, uint32_t longest, uint32_t edge)
{
    return std::max<uint64_t>(1, (uint64_t(extent) * edge + longest / 2) / longest);
}

size_t centre(size_t i, size_t n, size_t extent)
{
    return (2 * i + 1) * extent / (2 * n);
}

std::vector<uint32_t> axis(uint32_t extent, uint32_t longest, uint32_t edge)
{
    const size_t n = axisSize(extent, longest, edge);
    std::vector<uint32_t> samples(n);
    for (size_t i = 0; i < n; ++i) samples[i] = uint32_t(centre(i, n, extent));
    return samples;
}

bool flipX(int orientation)
{
    return orientation == 2 || orientation == 3 || orientation == 7 || orientation == 8;
}

bool flipY(int orientation)
{
    return orientation == 3 || orientation == 4 || orientation == 6 || orientation == 7;
}

NSInteger sourcePosition(NSInteger i, NSInteger size, NSInteger extent, bool reflected)
{
    i = std::clamp(i, 0L, size - 1);
    const auto pos = static_cast<NSInteger>(centre(static_cast<size_t>(reflected ? size - 1 - i : i),
                                                  static_cast<size_t>(size), static_cast<size_t>(extent)));
    return reflected ? extent - 1 - pos : pos;
}

// First sample outside the current strip or tile. The limit can exceed UINT32_MAX.
size_t blockEnd(const std::vector<uint32_t> &samples, size_t start, uint64_t limit)
{
    const auto first = samples.begin() + static_cast<std::ptrdiff_t>(start);
    const auto end = std::lower_bound(first, samples.end(), limit);
    return static_cast<size_t>(end - samples.begin());
}

NSData *pixels(const Reader &r, Conversion &convert, uint32_t edge, LabTIFF *result,
               bool retainSamples = false)
{
    TIFF *t = r.tif.get();
    const bool tiled = TIFFIsTiled(t);
    const bool separate = r.planar == PLANARCONFIG_SEPARATE;
    uint32_t bw = r.width, bh = r.height;
    if (tiled) {
        TIFFGetField(t, TIFFTAG_TILEWIDTH, &bw);
        TIFFGetField(t, TIFFTAG_TILELENGTH, &bh);
    } else {
        TIFFGetFieldDefaulted(t, TIFFTAG_ROWSPERSTRIP, &bh);
        bh = std::min(bh, r.height);
    }
    const size_t step = r.bits / 8;
    const size_t stride = separate ? 1 : r.channels;
    const size_t rowBytes = size_t(bw) * stride * step;
    if (!bw || !bh || rowBytes > (64 * MiB) / bh ||
        rowBytes != (tiled ? TIFFTileRowSize64(t) : TIFFScanlineSize64(t)))
        throw std::runtime_error("This TIFF needs smaller strips or tiles (up to 64 MiB).");
    const auto longest = std::max(r.width, r.height);
    edge = std::min(edge, longest);
    // Keep all channels together. Reduce spatial resolution only, retaining
    // the exact stored codes at each preview pixel centre.
    const size_t pixelBytes = step * r.channels;
    std::unique_ptr<uint8_t, decltype(&std::free)> samples(nullptr, std::free);
    if (retainSamples) {
        const auto maxPixels = 64 * MiB / pixelBytes;
        while (axisSize(r.width, longest, edge) * axisSize(r.height, longest, edge) > maxPixels)
            --edge;
    }
    const auto xs = axis(r.width, longest, edge), ys = axis(r.height, longest, edge);
    const int o = r.orientation;
    const size_t width = o < 5 ? xs.size() : ys.size();
    result.width = static_cast<NSInteger>(width);
    result.height = static_cast<NSInteger>(o < 5 ? ys.size() : xs.size());
    const auto pixelCount = xs.size() * ys.size();
    auto index = [&](size_t px, size_t py) {
        size_t u = flipX(o) ? xs.size() - px - 1 : px;
        size_t v = flipY(o) ? ys.size() - py - 1 : py;
        if (o >= 5) std::swap(u, v);
        return v * width + u;
    };
    if (retainSamples) {
        samples.reset(static_cast<uint8_t *>(std::malloc(pixelCount * pixelBytes)));
        if (!samples) throw std::bad_alloc();
    }
    NSMutableData *rgb = retainSamples ? nil : [NSMutableData dataWithLength:pixelCount * 3 * sizeof(float)];
    auto *out = static_cast<float *>(rgb.mutableBytes);
    std::vector<uint8_t> scratch(bh * rowBytes);
    std::vector<float> src, dst, opacity;
    size_t budget = 2048 * MiB;
    const uint16_t colors = convert.colors;
    const NSInteger band = result.displayedBand;
    for (size_t y = 0, yEnd; y < ys.size(); y = yEnd) {
        const uint32_t top = ys[y] / bh * bh;
        auto *block = scratch.data();
        yEnd = blockEnd(ys, y, uint64_t(top) + bh);
        const size_t bytes = rowBytes * (tiled ? bh : std::min(bh, r.height - top));
        for (size_t x = 0, xEnd; x < xs.size(); x = xEnd) {
            const uint32_t left = xs[x] / bw * bw;
            xEnd = blockEnd(xs, x, uint64_t(left) + bw);
            const size_t n = (xEnd - x) * (yEnd - y);
            auto read = [&](uint16_t plane) {
                if (budget < bytes) throw std::runtime_error("This TIFF exceeds the preview decode budget.");
                budget -= bytes;
                const auto count = static_cast<tmsize_t>(bytes); // Capped at 64 MiB above.
                const auto got = tiled
                    ? TIFFReadEncodedTile(t, TIFFComputeTile(t, left, top, 0, plane), block, count)
                    : TIFFReadEncodedStrip(t, TIFFComputeStrip(t, top, plane), block, count);
                if (got != count) throw std::runtime_error("Could not decode a TIFF strip or tile.");
            };
            if (retainSamples) {
                // libtiff expands prediction and converts endianness. A
                // contiguous pixel can be copied as a single byte range.
                for (uint16_t plane = 0; plane < (separate ? r.channels : 1); ++plane) {
                    read(plane);
                    for (size_t py = y; py < yEnd; ++py) {
                        const auto *row = block + (ys[py] - top) * rowBytes;
                        for (size_t px = x; px < xEnd; ++px) {
                            const auto *code = row + (xs[px] - left) * stride * step;
                            std::memcpy(samples.get() + index(px, py) * pixelBytes + plane * step,
                                        code, stride * step);
                        }
                    }
                }
                continue;
            }
            if (n * colors > 64 * MiB / sizeof(float))
                throw std::runtime_error("Choose a smaller preview for this multichannel TIFF.");
            src.resize(n * colors);
            if (convert.alpha >= 0) opacity.resize(n);
            if (!separate) read(0);
            // Band and alpha indices were validated against the TIFF's channel count.
            for (uint16_t c = 0; c < colors + (convert.alpha >= 0); ++c) {
                const uint16_t channel = band >= 0 ? static_cast<uint16_t>(band) :
                    (c == colors ? static_cast<uint16_t>(convert.alpha) : c);
                if (separate) read(channel);
                size_t i = 0;
                for (size_t py = y; py < yEnd; ++py) {
                    const auto *row = block + (ys[py] - top) * rowBytes;
                    for (size_t px = x; px < xEnd; ++px, ++i) {
                        const size_t k = (xs[px] - left) * stride + (separate ? 0 : channel);
                        const float v = r.sample(row + k * step);
                        if (!std::isfinite(v)) throw std::runtime_error("Non-finite or out-of-range TIFF sample.");
                        if (c == colors) opacity[i] = std::clamp(v, 0.f, 1.f);
                        else src[i * colors + c] = v;
                    }
                }
            }
            if (convert.associated || convert.invert) {
                for (size_t i = 0; i < n; ++i)
                    for (size_t c = 0; c < colors; ++c) {
                        float &v = src[i * colors + c];
                        if (convert.associated) v = opacity[i] > 0 ? v / opacity[i] : 0;
                        if (convert.invert) v = 1 - v;
                    }
            }
            if (convert.apply) {
                dst.resize(n * 3);
                check(convert.cmm.Apply(dst.data(), src.data(), static_cast<icUInt32Number>(n)));
            }
            size_t i = 0;
            for (size_t py = y; py < yEnd; ++py)
                for (size_t px = x; px < xEnd; ++px, ++i) {
                    const auto offset = index(px, py) * 3;
                    const float a = convert.alpha < 0 ? 1 : opacity[i];
                    for (size_t c = 0; c < 3; ++c) {
                        const float val = convert.apply ? dst[i * 3 + c] : src[i * colors + (colors == 1 ? 0 : c)];
                        if (!std::isfinite(val)) throw std::runtime_error("The TIFF conversion produced invalid RGB.");
                        out[offset + c] = a == 1 ? val : val * a + (1 - a);
                    }
                }
        }
    }
    if (samples) {
        if (r.format == SAMPLEFORMAT_IEEEFP) {
            for (size_t i = 0; i < pixelCount * pixelBytes; i += step)
                if (!std::isfinite(r.sample(samples.get() + i)))
                    throw std::runtime_error("Non-finite or out-of-range TIFF sample.");
        }
        return [NSData dataWithBytesNoCopy:samples.release() length:pixelCount * pixelBytes freeWhenDone:YES];
    }
    result.rgb = rgb;
    return nil;
}

// Convert in bounded batches. The profile transform works from the same
// samples inspected by the probe, including for planar and rotated inputs.
NSData *compositeRGBA(const Reader &r, CIccCmm &cmm, NSData *samples)
{
    const size_t step = r.bits / 8;
    const size_t count = samples.length / step / r.channels;
    const size_t batch = std::min<size_t>(4096, MiB / r.channels);
    std::vector<float> src(batch * r.channels), dst(batch * 3);
    NSMutableData *rgba = [NSMutableData dataWithLength:count * 4];
    const auto *codes = static_cast<const uint8_t *>(samples.bytes);
    auto *out = static_cast<uint8_t *>(rgba.mutableBytes);
    for (size_t start = 0; start < count; start += batch) {
        const size_t n = std::min(batch, count - start);
        for (size_t i = 0; i < n * r.channels; ++i)
            src[i] = r.sample(codes + (start * r.channels + i) * step);
        check(cmm.Apply(dst.data(), src.data(), static_cast<icUInt32Number>(n)));
        for (size_t i = 0; i < n; ++i) {
            for (size_t c = 0; c < 3; ++c) {
                const float v = dst[i * 3 + c];
                if (!std::isfinite(v)) throw std::runtime_error("Invalid spectral composite.");
                out[(start + i) * 4 + c] = static_cast<uint8_t>(std::round(std::clamp(v, 0.f, 1.f) * 255.f));
            }
            out[(start + i) * 4 + 3] = 255;
        }
    }
    return [rgba copy];
}
} // namespace

@implementation LabSpectrum
- (NSInteger)sourceColumn:(NSInteger)column
{
    return sourcePosition(column, _width, _sourceWidth, _flipColumns);
}

- (NSInteger)sourceRow:(NSInteger)row
{
    return sourcePosition(row, _height, _sourceHeight, _flipRows);
}

- (instancetype)initWithReader:(const Reader &)r
{
    if (!(self = [super init])) return nil;
    if (r.channels < 2 || r.channels > 4096)
        throw std::runtime_error("Select a TIFF with 2 to 4096 channels stored per pixel.");
    _sampleFormat = r.sampleFormat();
    _bits = r.bits;
    _channels = r.channels;
    const bool swap = r.orientation >= 5;
    _sourceWidth = swap ? r.height : r.width;
    _sourceHeight = swap ? r.width : r.height;
    _flipColumns = swap ? flipY(r.orientation) : flipX(r.orientation);
    _flipRows = swap ? flipX(r.orientation) : flipY(r.orientation);
    LabTIFF *image = [LabTIFF new];
    image.channels = r.channels;
    image.displayedBand = -1;
    Conversion convert;
    _samples = pixels(r, convert, 2048, image, true);
    _width = image.width;
    _height = image.height;
    _composite = [NSData data];
    _profile = [NSData data];
    _illuminant = @"";
    _details = @"No matching spectral ICC profile. Showing stored channels.";
    try {
        convert.configure(r, image, [NSData data], true);
        if (convert.apply && convert.colors == r.channels) {
            _composite = compositeRGBA(r, convert.cmm, _samples);
            _profile = image.profile;
            _illuminant = convert.illuminant;
            _details = image.details;
        }
    } catch (const std::runtime_error &) {
        // The spectral transform is optional. Retain valid channel data.
    }
    const double start = icF16toF(convert.range.start), end = icF16toF(convert.range.end);
    if (convert.range.steps == r.channels && start > 0 && end > start && std::isfinite(end)) {
        _startNM = start;
        _endNM = end;
    }
    return self;
}

+ (LabSpectrum *)decode:(NSData *)data error:(NSError **)error
{
    try {
        Reader r(data);
        return [[self alloc] initWithReader:r];
    } catch (const std::exception &failure) {
        if (error)
            *error = [NSError errorWithDomain:@"ColorLab.TIFF" code:1
                userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:failure.what()]}];
        return nil;
    }
}
@end

@implementation LabTIFF
// Resolve the display intent before handing the image to SwiftUI. Hardware and
// simulator compositors can select different tables from the same v4 profile.
+ (NSData *)displayRGBA:(NSData *)rgba sourceProfile:(NSData *)source
          outputProfile:(NSData *)output error:(NSError **)error
{
    try {
        if (!rgba.length || rgba.length % 4 || rgba.length > 2048 * 2048 * 4)
            throw std::runtime_error("Invalid display buffer size.");
        CIccCmm display(icSigRgbData, icSigRgbData, true);
        for (NSData *profile in @[source, output]) {
            if (!profile.length || profile.length > UINT32_MAX)
                throw std::runtime_error("Invalid display profile.");
            auto *rgb = OpenIccProfile(static_cast<const uint8_t *>(profile.bytes),
                                       static_cast<icUInt32Number>(profile.length));
            if (!rgb) throw std::runtime_error("Could not read the display profile.");
            check(display.AddXform(rgb, icRelativeColorimetric, icInterpTetrahedral));
        }
        check(display.Begin());
        if (display.GetSourceSamples() != 3 || display.GetDestSamples() != 3)
            throw std::runtime_error("The display transform must use RGB.");
        NSMutableData *result = [rgba mutableCopy];
        auto *pixels = static_cast<uint8_t *>(result.mutableBytes);
        constexpr size_t batch = 4096;
        std::vector<float> src(batch * 3), dst(batch * 3);
        for (size_t start = 0; start < rgba.length / 4; start += batch) {
            const auto count = std::min(batch, rgba.length / 4 - start);
            for (size_t i = 0; i < count; ++i)
                for (size_t c = 0; c < 3; ++c)
                    src[i * 3 + c] = pixels[(start + i) * 4 + c] / 255.f;
            check(display.Apply(dst.data(), src.data(), static_cast<icUInt32Number>(count)));
            for (size_t i = 0; i < count; ++i)
                for (size_t c = 0; c < 3; ++c) {
                    const float v = dst[i * 3 + c];
                    if (!std::isfinite(v)) throw std::runtime_error("Invalid display color.");
                    pixels[(start + i) * 4 + c] = static_cast<uint8_t>(std::round(std::clamp(v, 0.f, 1.f) * 255.f));
                }
        }
        return result;
    } catch (const std::exception &failure) {
        if (error)
            *error = [NSError errorWithDomain:@"ColorLab.TIFF" code:1
                userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:failure.what()]}];
        return nil;
    }
}

+ (BOOL)canDelegateToImageIO:(NSData *)data
{
    try {
        return Reader(data).delegate();
    } catch (const std::exception &) {
        return NO;
    }
}

+ (LabTIFF *)decode:(NSData *)data edge:(NSInteger)edge band:(NSInteger)band
     outputProfile:(NSData *)outputProfile error:(NSError **)error
{
    try {
        Reader r(data);
        if (band < 0 && r.delegate()) return nil;
        if (edge < 1 || edge > 2048 || band < -1 || band >= r.channels)
            throw std::runtime_error("Choose a valid TIFF band and a preview edge up to 2048 pixels.");
        LabTIFF *result = [LabTIFF new];
        result.channels = r.channels;
        result.bits = r.bits;
        result.displayedBand = band;
        result.sampleFormat = r.sampleFormat();
        Conversion convert;
        convert.configure(r, result, outputProfile);
        pixels(r, convert, static_cast<uint32_t>(edge), result);
        return result;
    } catch (const std::exception &failure) {
        if (error)
            *error = [NSError errorWithDomain:@"ColorLab.TIFF" code:1
                userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:failure.what()]}];
        return nil;
    }
}
@end
