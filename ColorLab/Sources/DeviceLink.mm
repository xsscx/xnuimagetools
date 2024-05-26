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

#import "DeviceLink.h"
#include "IccCmm.h"
#include "IccIO.h"
#include "IccProfile.h"
#include "IccTagBasic.h"
#include "IccTagLut.h"
#include "IccTagMPE.h"
#include "IccMpeBasic.h"
#include <cmath>
#include <memory>
#include <stdexcept>

namespace {
void attach(CIccProfile &profile, icSignature signature, std::unique_ptr<CIccTag> tag)
{
    if (!profile.AttachTag(signature, tag.get()))
        throw std::runtime_error("Could not add a DeviceLink tag.");
    tag.release(); // The profile now owns this tag.
}

void verify(CIccMemIO &bytes, const float *table, int grid, bool tetrahedral)
{
    CIccCmm cmm(icSigRgbData, icSigRgbData, true);
    const auto interpolation = tetrahedral ? icInterpTetrahedral : icInterpLinear;
    if (cmm.AddXform(bytes.GetData(), static_cast<icUInt32Number>(bytes.GetLength()),
                     icPerceptual, interpolation) != icCmmStatOk ||
        cmm.Begin() != icCmmStatOk || cmm.GetSourceSamples() != 3 || cmm.GetDestSamples() != 3)
        throw std::runtime_error("Could not reopen the exported RGB DeviceLink.");

    const int nodes[] = {0, grid / 3, grid / 2, grid - 1};
    const float scale = float(grid - 1);
    for (int r : nodes)
        for (int g : nodes)
            for (int b : nodes) {
                const float input[] = {r / scale, g / scale, b / scale};
                const float *expected = table + 3 * ((r * grid + g) * grid + b);
                float result[3] = {};
                if (cmm.Apply(result, input) != icCmmStatOk)
                    throw std::runtime_error("Could not apply the exported DeviceLink.");
                for (int c = 0; c < 3; ++c)
                    if (!std::isfinite(result[c]) || std::abs(result[c] - expected[c]) > 1e-5f)
                        throw std::runtime_error("The exported DeviceLink changed the RGB lookup table.");
            }
}
} // namespace

NSData *LabMakeDeviceLink(const float *table, int grid, bool tetrahedral)
{
    if (!table || grid < 2 || grid > 65)
        throw std::runtime_error("Expected a DeviceLink grid between 2 and 65.");

    // Follow iccFromCube's ICC.2 profile layout. The editor already uses ICC axis order.
    CIccProfile profile;
    profile.InitHeader();
    profile.m_Header.version = icVersionNumberV5;
    profile.m_Header.deviceClass = icSigLinkClass;
    profile.m_Header.colorSpace = profile.m_Header.pcs = icSigRgbData;
    profile.m_Header.creator = 0;

    const size_t side = static_cast<size_t>(grid);
    const size_t samples = 3 * side * side * side;
    auto lut = std::make_unique<CIccCLUT>(3, 3);
    if (!lut->Init(static_cast<icUInt8Number>(grid)))
        throw std::runtime_error("Could not allocate the DeviceLink table.");
    float *data = lut->GetData(0);
    for (size_t i = 0; i < samples; ++i) {
        if (!std::isfinite(table[i]) || table[i] < 0 || table[i] > 1)
            throw std::runtime_error("The DeviceLink requires normalized RGB values.");
        data[i] = table[i];
    }
    auto element = std::make_unique<CIccMpeCLUT>();
    element->SetCLUT(lut.release());
    auto pipeline = std::make_unique<CIccTagMultiProcessElement>(3, 3);
    pipeline->Attach(element.get());
    element.release();
    attach(profile, icSigAToB0Tag, std::move(pipeline));

    auto description = std::make_unique<CIccTagMultiLocalizedUnicode>();
    description->SetText("ColorLab - Creative adjustments only (sRGB to sRGB)");
    attach(profile, icSigProfileDescriptionTag, std::move(description));
    auto copyright = std::make_unique<CIccTagMultiLocalizedUnicode>();
    copyright->SetText("Copyright retained by the creator of these adjustments.");
    attach(profile, icSigCopyrightTag, std::move(copyright));

    // Float32 LUT plus space for the header, directory and fixed text tags.
    CIccMemIO bytes;
    if (!bytes.Alloc(samples * sizeof(float) + 4096, true) || !profile.Write(&bytes) ||
        bytes.GetLength() != profile.m_Header.size)
        throw std::runtime_error("Could not encode the RGB DeviceLink.");
    verify(bytes, table, grid, tetrahedral);
    return [NSData dataWithBytes:bytes.GetData() length:bytes.GetLength()];
}
