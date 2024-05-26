/*
 * Copyright (c) International Color Consortium.
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Redistribution and use in source and binary forms, with or without modification,
 * are permitted provided that the following conditions are met:
 *
 *     1. Redistributions of source code must retain the above copyright notice,
 *        this list of conditions and the following disclaimer.
 *
 *     2. Redistributions in binary form must reproduce the above copyright
 *        notice, this list of conditions and the following disclaimer in the
 *        documentation and/or other materials provided with the distribution.
 *
 *     3. Neither the name of International Color Consortium (ICC) nor the names of
 *        its contributors may be used to endorse or promote products derived from
 *        this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR
 * ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
 * LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
 * ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

// CPU workloads and checksums follow iccDEV's ios-benchapply/BenchApplyHost.mm.
#import "Benchmark.h"
#import <Metal/Metal.h>
#import <TargetConditionals.h>

#include "BenchTimer.h"
#include "IccCmm.h"
#include "IccCmmThread.h"
#include "IccProfLibVer.h"
#include "PackedGpuProfile.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <exception>
#include <limits>
#include <memory>
#include <vector>

namespace {

constexpr unsigned matrixPixels = 65536, clutPixels = 1048576;
constexpr unsigned matrixSeed = 20260907, clutSeed = 20260820;
constexpr unsigned matrixHash = 0x97803a50, clutHash = 0xa6eced7f;
// Allow up to eight float32 ULPs at 1.0 across eight weighted terms.
constexpr double tolerance = 8.0 * std::numeric_limits<float>::epsilon();

NSString *stringOrDefault(NSString *value, NSString *fallback)
{
    return value ? value : fallback;
}

NSString *hexHash(unsigned value)
{
    return [NSString stringWithFormat:@"0x%08x", value];
}

NSMutableDictionary *newRow(NSString *name, unsigned pixels, unsigned seed, unsigned expected)
{
    return [@{@"name": name, @"pixels": @(pixels), @"seed": @(seed),
              @"expectedChecksum": hexHash(expected), @"checksum": @"",
              @"medianMpxPerSec": @0, @"minMpxPerSec": @0, @"maxMpxPerSec": @0,
              @"status": @"fail", @"detail": @""} mutableCopy];
}

void recordStats(NSMutableDictionary *row, const BenchStats &stats, unsigned hash)
{
    row[@"medianMpxPerSec"] = @(stats.medianMpxPerSec);
    row[@"minMpxPerSec"] = @(stats.minMpxPerSec);
    row[@"maxMpxPerSec"] = @(stats.maxMpxPerSec);
    row[@"checksum"] = hexHash(hash);
}

NSString *prepare(CIccCmm &cmm, bool isMatrix)
{
    NSString *profile = isMatrix ? @"sRGB_D65_MAT" : @"RGB8";
    NSString *path = [NSBundle.mainBundle pathForResource:profile ofType:@"icc"];
    if (!path)
        return [NSString stringWithFormat:@"Missing %@.icc in app bundle.", profile];

    const auto intent = isMatrix ? icRelativeColorimetric : icPerceptual;
    icStatusCMM status = cmm.AddXform(path.fileSystemRepresentation, intent, icInterpLinear);
    if (isMatrix && status == icCmmStatOk)
        status = cmm.AddXform(path.fileSystemRepresentation, intent, icInterpLinear);
    if (status == icCmmStatOk)
        status = cmm.Begin();
    if (status != icCmmStatOk)
        return [NSString stringWithFormat:@"%@.icc: %s", profile, CIccCmm::GetStatusText(status)];
    if (cmm.GetSourceSpace() != icSigRgbData || cmm.GetSourceSamples() != 3 ||
        cmm.GetDestSpace() != (isMatrix ? icSigRgbData : icSig8colorData) ||
        cmm.GetDestSamples() != (isMatrix ? 3 : 8))
        return [NSString stringWithFormat:@"Unexpected channel layout in %@.icc.", profile];
    return nil;
}

bool measureCPU(NSMutableDictionary *row, CIccCmm &cmm, int threads, int repeats,
                const std::vector<float> &input, std::vector<float> &output)
{
    row[@"threads"] = @(threads);
    const unsigned pixels = static_cast<unsigned>(input.size() / 3);
    icStatusCMM status = icCmmStatOk;
    const BenchStats stats = icBenchRun([&] {
        if (status == icCmmStatOk)
            status = cmm.Apply(output.data(), input.data(), pixels);
    }, pixels, repeats);
    if (status != icCmmStatOk) {
        row[@"detail"] = [NSString stringWithFormat:@"Apply failed: %s", CIccCmm::GetStatusText(status)];
        return false;
    }
    recordStats(row, stats, icBenchChecksum(output.data(), output.size()));
    const bool matches = [row[@"checksum"] isEqualToString:row[@"expectedChecksum"]];
    row[@"status"] = matches ? @"pass" : @"fail";
    row[@"detail"] = matches ? @"Matches the iccBenchApply reference."
        : [NSString stringWithFormat:@"Expected %@.", row[@"expectedChecksum"]];
    return matches;
}

void compareMetal(NSMutableDictionary *row, const float *values, const std::vector<float> &reference)
{
    size_t nonFinite = 0, differing = 0, outside = 0;
    double maxDiff = 0;
    for (size_t i = 0; i < reference.size(); ++i) {
        if (std::memcmp(&values[i], &reference[i], sizeof(float)) != 0)
            ++differing;
        if (!std::isfinite(values[i]) || !std::isfinite(reference[i])) {
            ++nonFinite;
            continue;
        }
        const double delta = std::abs(static_cast<double>(values[i]) - reference[i]);
        maxDiff = std::max(maxDiff, delta);
        if (delta > tolerance)
            ++outside;
    }
    const bool passed = !nonFinite && !outside;
    row[@"comparedSamples"] = @(reference.size());
    row[@"differingSamples"] = @(differing);
    row[@"nonFiniteSamples"] = @(nonFinite);
    row[@"outsideTolerance"] = @(outside);
    row[@"maxAbsDiff"] = @(maxDiff);
    row[@"tolerance"] = @(tolerance);
    row[@"exactMatch"] = @(differing == 0);
    row[@"status"] = passed ? @"pass" : @"fail";
    if (nonFinite)
        row[@"detail"] = [NSString stringWithFormat:@"%zu non-finite samples.", nonFinite];
    else if (!differing)
        row[@"detail"] = @"Bit-for-bit match with the verified CPU result.";
    else
        row[@"detail"] = [NSString stringWithFormat:@"Max error %.3g, limit %.3g. %zu outside limit.",
                          maxDiff, tolerance, outside];
}

NSString *metalBuildFailure(NSString *stage, NSError *diagnostic)
{
    if (!diagnostic)
        return [NSString stringWithFormat:@"%@ failed.", stage];
    if ([diagnostic.domain isEqualToString:MTLLibraryErrorDomain] &&
        diagnostic.code == MTLLibraryErrorCompileWarning)
        return [NSString stringWithFormat:@"%@ stopped. Warning treated as an error.\n%@",
                stage, diagnostic.localizedDescription];
    return [NSString stringWithFormat:@"%@ failed.\n%@", stage, diagnostic.localizedDescription];
}

// Prepare resident shared buffers once. Each timed pass includes command encoding,
// submission and completion. Compilation, upload and verification stay outside it.
NSString *measureMetal(NSMutableDictionary *row, id<MTLDevice> device, CIccCmm &cmm, int repeats,
                       const std::vector<float> &input, const std::vector<float> &reference)
{
    PackedGpuTable table;
    if (!GetPackedGpuTable(cmm, table))
        return @"Expected a single RGB to 8CLR trilinear DeviceLink table.";

    NSURL *url = [NSBundle.mainBundle URLForResource:@"Interpolate.metal" withExtension:@"txt"];
    if (!url)
        return @"Missing Interpolate.metal.txt in app bundle.";
    NSError *error = nil;
    NSString *source = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:&error];
    if (!source)
        return stringOrDefault(error.localizedDescription, @"Cannot read Metal source.");
    MTLCompileOptions *options = [MTLCompileOptions new];
    if (@available(iOS 18.0, *)) {
        options.mathMode = MTLMathModeSafe;
        options.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsPrecise;
    } else {
        options.fastMathEnabled = NO;
    }
    // Metal may return a library without reporting warnings through NSError.
    // MSL requires C++11-style attributes, so C++98 compatibility is inapplicable.
    NSString *strictSource = [@"#pragma clang diagnostic error \"-Weverything\"\n"
                               "#pragma clang diagnostic ignored \"-Wc++98-compat\"\n"
                               "#line 1 \"Interpolate.metal.txt\"\n" stringByAppendingString:source];
    NSError *compileDiagnostic = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:strictSource options:options error:&compileDiagnostic];
    if (!library || compileDiagnostic)
        return metalBuildFailure(@"Metal shader compilation", compileDiagnostic);
    id<MTLFunction> function = [library newFunctionWithName:@"interpolate8"];
    if (!function)
        return @"Metal function interpolate8 is missing.";
    NSError *pipelineDiagnostic = nil;
    id<MTLComputePipelineState> pipeline =
        [device newComputePipelineStateWithFunction:function error:&pipelineDiagnostic];
    if (!pipeline || pipelineDiagnostic)
        return metalBuildFailure(@"Metal pipeline creation", pipelineDiagnostic);
    id<MTLCommandQueue> queue = [device newCommandQueue];
    const NSUInteger grid = table.grid;
    const NSUInteger bytes = grid * grid * grid * 8 * sizeof(float);
    id<MTLBuffer> lut = [device newBufferWithBytes:table.values length:bytes options:MTLResourceStorageModeShared];
    id<MTLBuffer> rgb = [device newBufferWithBytes:input.data() length:input.size() * sizeof(float)
                                          options:MTLResourceStorageModeShared];
    id<MTLBuffer> output = [device newBufferWithLength:reference.size() * sizeof(float)
                                               options:MTLResourceStorageModeShared];
    if (!queue || !lut || !rgb || !output)
        return @"Cannot allocate Metal command queue or shared buffers.";

    const NSUInteger width = std::min<NSUInteger>(256, pipeline.maxTotalThreadsPerThreadgroup);
    const MTLSize groups = MTLSizeMake((clutPixels + width - 1) / width, 1, 1);
    const uint32_t params[] = {table.grid, clutPixels};
    NSString *failure = nil;
    const BenchStats stats = icBenchRun([&] {
        if (failure)
            return;
        id<MTLCommandBuffer> command = [queue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
        if (!encoder) {
            failure = @"Cannot create Metal compute encoder.";
            return;
        }
        [encoder setComputePipelineState:pipeline];
        [encoder setBuffer:lut offset:0 atIndex:0];
        [encoder setBuffer:rgb offset:0 atIndex:1];
        [encoder setBuffer:output offset:0 atIndex:2];
        [encoder setBytes:params length:sizeof(params) atIndex:3];
        [encoder dispatchThreadgroups:groups threadsPerThreadgroup:MTLSizeMake(width, 1, 1)];
        [encoder endEncoding];
        [command commit];
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted)
            failure = stringOrDefault(command.error.localizedDescription, @"Metal command did not complete.");
    }, clutPixels, repeats);
    if (failure)
        return failure;

    const auto *values = static_cast<const float *>(output.contents);
    row[@"grid"] = @(grid);
    row[@"threadsPerThreadgroup"] = @(width);
    row[@"timing"] = @"Encode through completion, resident shared buffers";
    recordStats(row, stats, icBenchChecksum(values, reference.size()));
    compareMetal(row, values, reference);
    return nil;
}

void runCLUT(NSMutableDictionary *single, NSMutableDictionary *multi,
             NSMutableDictionary *metal, id<MTLDevice> device, int repeats)
{
    CIccCmm cmm(icSigUnknownData, icSigUnknownData, true);
    NSString *failure = prepare(cmm, false);
    if (failure) {
        single[@"detail"] = failure;
        multi[@"detail"] = failure;
        metal[@"detail"] = failure;
        return;
    }
    std::vector<float> input(clutPixels * 3), reference(clutPixels * 8);
    icBenchFill(input.data(), clutPixels, 3, clutSeed);
    const bool verified = measureCPU(single, cmm, 1, repeats, input, reference);
    {
        std::unique_ptr<CIccThreadedCmm> threaded(CIccThreadedCmm::Attach(&cmm, 4, false));
        if (threaded) {
            std::vector<float> output(reference.size());
            measureCPU(multi, *threaded, threaded->GetNumThreads(), repeats, input, output);
        } else {
            multi[@"detail"] = @"Cannot attach four-thread CPU transform.";
        }
    }
    if (!device || !verified) {
        metal[@"status"] = @"skipped";
        metal[@"detail"] = !device ? @"No Metal device available." : @"CPU reference did not verify.";
        return;
    }
    failure = measureMetal(metal, device, cmm, repeats, input, reference);
    if (failure)
        metal[@"detail"] = failure;
}

NSData *benchmark(int repeats, NSError **error)
{
    NSMutableDictionary *matrix = newRow(@"Matrix / CPU", matrixPixels, matrixSeed, matrixHash);
    NSMutableDictionary *single = newRow(@"8CLR / CPU", clutPixels, clutSeed, clutHash);
    NSMutableDictionary *multi = newRow(@"8CLR / CPU x4", clutPixels, clutSeed, clutHash);
    NSMutableDictionary *metal = newRow(@"8CLR / Metal", clutPixels, clutSeed, clutHash);
    CIccCmm cmm(icSigRgbData, icSigRgbData, true);
    NSString *failure = prepare(cmm, true);
    if (failure) {
        matrix[@"detail"] = failure;
    } else {
        std::vector<float> input(matrixPixels * 3), output(matrixPixels * 3);
        icBenchFill(input.data(), matrixPixels, 3, matrixSeed);
        measureCPU(matrix, cmm, 1, repeats, input, output);
    }
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    runCLUT(single, multi, metal, device, repeats);
    NSArray *rows = @[matrix, single, multi, metal];
    NSString *status = @"pass";
    for (NSDictionary *row in rows) {
        if ([row[@"status"] isEqualToString:@"fail"]) {
            status = @"fail";
            break;
        }
        if ([row[@"status"] isEqualToString:@"skipped"])
            status = @"skipped";
    }
#ifdef LAB_APPLE_NEON
    NSString *neon = LAB_APPLE_NEON ? @"ON" : @"OFF";
#else
    NSString *neon = @"unknown";
#endif
    NSDictionary *report = @{
        @"rows": rows, @"status": status, @"repeats": @(repeats), @"warmups": @1,
        @"date": [[NSISO8601DateFormatter new] stringFromDate:[NSDate date]],
        @"libraryVersion": @ICCPROFLIBVER, @"appleNeon": neon,
        @"system": NSProcessInfo.processInfo.operatingSystemVersionString,
        @"simulator": @(TARGET_OS_SIMULATOR != 0), @"metalDevice": stringOrDefault(device.name, @"Unavailable"),
        @"checksumAlgorithm": @"FNV-1a over float32 bytes"
    };
    return [NSJSONSerialization dataWithJSONObject:report
        options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:error];
}

} // namespace

@implementation LabBenchmark

+ (NSData *)runWithRepeats:(NSInteger)repeats error:(NSError **)error
{
    NSString *message = @"Select 1, 3 or 5 timed passes.";
    if (repeats == 1 || repeats == 3 || repeats == 5) {
        try {
            return benchmark(static_cast<int>(repeats), error);
        } catch (const std::exception &exception) {
            message = [NSString stringWithFormat:@"Benchmark failed: %s", exception.what()];
        }
    }
    if (error)
        *error = [NSError errorWithDomain:@"ColorLab.Benchmark" code:1
                                 userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

@end
