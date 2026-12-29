#include "TestTIFF.h"

#include <tiffio.h>
#include <algorithm>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace {
using File = std::unique_ptr<TIFF, decltype(&TIFFClose)>;

bool writeTiles(TIFF *input, TIFF *output, uint32_t width, uint32_t height, uint16_t channels) {
    constexpr uint32_t tw = 32, th = 16;
    uint32_t length = 0;
    void *profile = nullptr;
    if (!TIFFGetField(input, TIFFTAG_ICCPROFILE, &length, &profile) ||
        !TIFFSetField(output, TIFFTAG_ICCPROFILE, length, profile) ||
        !TIFFSetField(output, TIFFTAG_TILEWIDTH, tw) ||
        !TIFFSetField(output, TIFFTAG_TILELENGTH, th) ||
        !TIFFSetField(output, TIFFTAG_PREDICTOR, PREDICTOR_HORIZONTAL)) return false;

    const size_t stride = width * channels;
    std::vector<uint16_t> icon(stride * height);
    for (uint32_t y = 0; y < height; ++y) {
        if (TIFFReadScanline(input, icon.data() + y * stride, y, 0) != 1) return false;
    }
    for (uint16_t plane = 0; plane < channels; ++plane) {
        for (uint32_t y = 0; y < height; y += th) {
            for (uint32_t x = 0; x < width; x += tw) {
                uint16_t tile[tw * th] = {};
                for (uint32_t v = 0; v < std::min(th, height - y); ++v) {
                    for (uint32_t u = 0; u < std::min(tw, width - x); ++u) {
                        tile[v * tw + u] = icon[(y + v) * stride + (x + u) * channels + plane];
                    }
                }
                if (TIFFWriteTile(output, tile, x, y, 0, plane) <= 0) return false;
            }
        }
    }
    return true;
}

// Stream the 81-channel conversion so the full Float32 raster never resides in memory.
template<class T, class Convert>
bool writeRows(TIFF *input, TIFF *output, size_t stride, uint32_t height, Convert convert) {
    if (!TIFFSetField(output, TIFFTAG_ROWSPERSTRIP, 13U)) return false;
    std::vector<uint16_t> row(stride);
    std::vector<T> converted(stride);
    for (uint32_t y = 0; y < height; ++y) {
        if (TIFFReadScanline(input, row.data(), y, 0) != 1) return false;
        std::transform(row.begin(), row.end(), converted.begin(), convert);
        if (TIFFWriteScanline(output, converted.data(), y, 0) != 1) return false;
    }
    return true;
}

bool encode(const std::string &source, const std::string &path, uint16_t format, uint16_t orientation) {
    File input(TIFFOpen(source.c_str(), "r"), TIFFClose);
    const bool tiled = format == SAMPLEFORMAT_UINT;
    const bool floating = format == SAMPLEFORMAT_IEEEFP;
    uint32_t width = 0, height = 0;
    uint16_t channels = 0, bits = 0, planar = 0;
    auto *in = input.get();
    if (!in || !TIFFGetField(in, TIFFTAG_IMAGEWIDTH, &width) ||
        !TIFFGetField(in, TIFFTAG_IMAGELENGTH, &height) ||
        !TIFFGetField(in, TIFFTAG_SAMPLESPERPIXEL, &channels) ||
        !TIFFGetField(in, TIFFTAG_BITSPERSAMPLE, &bits) || bits != 16 ||
        !TIFFGetFieldDefaulted(in, TIFFTAG_PLANARCONFIG, &planar) || planar != PLANARCONFIG_CONTIG ||
        width != (floating ? 600U : 92U) || height != (floating ? 420U : 64U) ||
        channels != (floating ? 81 : 8) || TIFFScanlineSize64(in) != width * channels * 2U) return false;

    File output(TIFFOpen(path.c_str(), tiled ? "w8b" : "wl"), TIFFClose);
    auto *out = output.get();
    std::vector<uint16_t> extras(channels - 1U, EXTRASAMPLE_UNSPECIFIED);
    if (!out || !TIFFSetField(out, TIFFTAG_IMAGEWIDTH, width) ||
        !TIFFSetField(out, TIFFTAG_IMAGELENGTH, height) ||
        !TIFFSetField(out, TIFFTAG_BITSPERSAMPLE, tiled ? 16 : 32) ||
        !TIFFSetField(out, TIFFTAG_SAMPLESPERPIXEL, channels) ||
        !TIFFSetField(out, TIFFTAG_SAMPLEFORMAT, format) ||
        !TIFFSetField(out, TIFFTAG_PLANARCONFIG, tiled ? PLANARCONFIG_SEPARATE : PLANARCONFIG_CONTIG) ||
        !TIFFSetField(out, TIFFTAG_COMPRESSION, COMPRESSION_ADOBE_DEFLATE) ||
        !TIFFSetField(out, TIFFTAG_PHOTOMETRIC, PHOTOMETRIC_MINISBLACK) ||
        !TIFFSetField(out, TIFFTAG_ORIENTATION, orientation) ||
        !TIFFSetField(out, TIFFTAG_EXTRASAMPLES, channels - 1, extras.data())) return false;

    const size_t stride = width * channels;
    bool success;
    if (tiled) success = writeTiles(in, out, width, height, channels);
    else if (floating) success = writeRows<float>(in, out, stride, height, [](uint16_t x) { return x / 65535.0f; });
    else success = writeRows<int32_t>(in, out, stride, height, [](uint16_t x) { return int32_t(x) - 32768; });
    return success && TIFFWriteDirectory(out) == 1;
}
} // namespace

extern "C" bool WriteTestTIFFs(const char *samples, const char *dest) {
    if (!samples || !dest) return false;
    try {
        const std::string icon = std::string(samples) + "/8-channel-icon.tif";
        const std::string cows = std::string(samples) + "/81-band-cows.tif";
        const std::string folder = std::string(dest) + "/";
        return encode(icon, folder + "TiledBig.tif", SAMPLEFORMAT_UINT, ORIENTATION_TOPLEFT) &&
               encode(icon, folder + "Signed32.tif", SAMPLEFORMAT_INT, ORIENTATION_BOTLEFT) &&
               encode(cows, folder + "FloatSensor81.tif", SAMPLEFORMAT_IEEEFP, ORIENTATION_RIGHTTOP);
    } catch (...) {
        return false;
    }
}
