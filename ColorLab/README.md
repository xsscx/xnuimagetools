# XNU Color Lab

Color Lab runs on iPhone and iPad with iOS 17 or later. On an Apple Silicon
Mac with Xcode 16 or newer, open `XNU Image Tools.xcworkspace`, select
**ColorLab**, choose a simulator and click **Run**. For a physical device,
select your development team in **Signing & Capabilities**.

The first build needs internet access. Xcode fetches iccDEV's
`ci-cpu-gpu-support` branch and libtiff, then builds the libraries for
the selected SDK. If CMake 3.24 or newer is missing, Xcode downloads and
verifies a private copy. Downloads are cached in Derived Data. The ignored
`Dependencies` folder holds the libraries, headers, profiles and licenses.

To build against a local iccDEV checkout, set `ICCDEV_ROOT` to its absolute
path and run `ColorLab/prepare.sh` from the repository root.

## Studio

Tap ICC, select Assign and tap Next to compare how profiles interpret the
same RGB numbers. Proof converts sRGB v4 to the selected profile and back to
Apple sRGB, so similar gamuts can look identical. The default target is the
iccDEV D65 matrix profile. Select the rendering intent and ICC interpolation
independently of the creative LUT. The selected intent controls both forward
profiles in Proof. The return to Apple sRGB always uses Relative. Assign uses
the selected intent directly. Changing intent shows the active transform and
compares the new RGB8 pixels to the previous intent for the same settings.
Some intents use the same tables. Direct skips the extra proof or assignment.
Moving a slider from ICC shows Edit.

Drag the divider or tap the grid for source, ICC, edit and 12x absolute RGB
difference views. Mean and maximum differences use unamplified RGB8 values.
Exposure is applied in linear light.

## Files and export

- Open an image from Photos or Files. ImageIO reads the first image, including
  PNG, JPEG, HEIC, HEIF or AVIF where supported. The preview uses 8-bit sRGB
  over white. For original multi-channel TIFF data, use Files.
- Import a bidirectional RGB ICC or ICM proof profile. An RGB-to-RGB DeviceLink
  or a 3D Cube runs after conversion, before adjustments. Importing one replaces
  the previous LUT. Cube supports 2 through 65 nodes per axis, input domain
  bounds and normalized RGB outputs. Video-range Cube, arbitrary tag editing
  and desktop XML or JSON configurations are outside this app.
- Select PNG, TIFF or JPEG under Export. Photos and file sharing use the
  selected Source, ICC, Edit or Delta panel. Compare and the grid export
  the edit. Tap a grid tile to select it. The save button and confirmation
  name the panel. Color Lab requests add-only Photos permission on demand.
- Delta saves the displayed RGB difference in sRGB. For each channel the
  value is the absolute difference between source and edited RGB8 codes,
  multiplied by 12 and clipped at 255. UInt16 and Float32 TIFF preserve
  those same steps. Choose PNG or TIFF for a lossless diagnostic image.
- The report records the selected panel, export hashes and working profile.
  Photos can update metadata such as JPEG EXIF when importing the file.
  Use Share > Edited TIFF > Save to Files for precision work or if Photos
  cannot import the selected TIFF. Color Lab verifies the
  embedded ICC bytes before sharing. JPEG is lossy. The report's edited pixel
  hash describes the pixels before compression. Files can reopen a render JSON
  to restore controls and the panel. Load referenced profiles or LUTs separately.
- Save adjustments as ICC writes a new ICC.2 RGB DeviceLink for the sliders
  alone. Reapply it with neutral sliders and the same interpolation. The app
  reopens the link with iccDEV and checks sampled nodes before sharing.

## Spectrum

Tap **Spectrum** to explore the bundled TIFFs offline. The first view pairs
the D50 composite with channel 41 (580 nm). Tap either image to move the
probe. Tap the scope beside the pixel coordinates for single-pixel steps.
Coordinates start at (0, 0) in the upper left. Drag the plot or slider to
change channels, or use the stepper for one channel at a time.

The graph and numeric readout use the original unsigned 16-bit codes divided
by 65535. The gray preview rounds to 8 bits. RGB8 shows the composite's
sRGB v4 codes. For display, iccDEV converts them to Apple sRGB using relative
colorimetric intent in both Spectrum and Studio. Source exports retain the
original composite codes and profile. The 81-band sample spans 380 to 780 nm in 5 nm steps. Its
last five channels are identical. Try channels 1, 21, 41 and 61.

Tap the sample name for the reconstructed 36-band cows (10 nm spacing)
or the 8-channel icon. The icon's bars show stored hybrid components that
jointly reconstruct a spectrum. The 6-channel overprint and 5-channel shirt
open directly in Studio on their last ink channel. See the
[sample sources and credits](Samples/Sources.txt).

**Share TIFF** in Spectrum shares the original multichannel file. **Open in
Studio** selects the gray channel and **Open composite** selects the D50
image. Both reset Studio edits and select Source, Direct, a 960-pixel
long-edge limit and Float32 RGB TIFF export. Switching tabs alone preserves
edits.

### Open your own TIFF in Spectrum

Tap **Spectrum > Files** and select a .tif or .tiff. The viewer keeps an
in-memory copy for this session, including when you switch tabs. Canceling
or failing to open a file keeps the previous selection. The share button
offers the original TIFF. Studio renders a separate RGB copy in temporary
storage. **Stretch channel preview** maps the sampled minimum and maximum
to black and white for inspection. It leaves the readout, plot and Studio
export on the original scale.

The first 2D image must have 2 to 4096 stored channels per pixel. Supported
layouts include strips and tiles, interleaved and separate planes, and
classic TIFF and BigTIFF with supported compression. A stack of single-band
pages requires conversion to a multichannel image first. Spectral or hybrid
ICC data can enable a color composite. Other files show raw channels.
Wavelengths require a matching device spectral range or an identity mapping
to a spectral range. Channel count alone cannot establish a wavelength.

The preview keeps at most 64 MiB of samples and a 2048-pixel long edge.
Large files are sampled at pixel centers along both spatial axes, retaining
all channels. Pixel coordinates refer to the oriented source. When reduced,
the fine controls step through the preview grid. The probe shows stored
codes. Integer plots use the positive maximum for scaling. Floating-point
plots use the stored values. The gray display clips outside 0 to 1 unless
stretched. Non-finite preview values and values outside Float32 range are
unsupported. See the file and decode limits below.

For a repeatable local check, copy a TIFF into the app's Documents/Inputs
directory and launch with `--spectrum-file image.tif`.

## TIFF and spectral viewing

TIFF opens in Direct mode. The native reader uses the first 2D image, honors
orientation and samples pixel centers up to the selected long edge. It accepts
8/16/32-bit integer and 16/32/64-bit floating samples in supported layouts.
Conversion uses Float32, so Float64 and large integers can lose precision.
Some ordinary TIFFs use ImageIO. Limits include a 128 MiB file, 64 MiB decoded
strip or tile and a 2 GiB cumulative decode budget.

For a profiled spectral TIFF, iccDEV converts the embedded source (including
a matching hybrid v5 subprofile) with absolute intent to the bundled sRGB v4
profile with relative intent. The TIFF panel identifies the source, working
range and preview clipping. Use **Inspect one channel** to view stored samples
as gray. The channel number indexes the file. A hybrid channel can encode
many wavelengths. No spectrum is inferred from unlabeled bands.

Choose **Export > TIFF** for RGB8, unsigned RGB16 or Float32 RGB. For extended
values use Direct with neutral adjustments and no external LUT. Integer
outputs clip to the unit range. Exports contain rendered RGB at the selected
size. Keep the original TIFF for all bands, metadata and full resolution.

The sample writes to `Documents/Preview`. Interactive photo and image imports
use temporary storage. For repeatable local QA, copy inputs to
`Documents/Inputs` in the app container and launch with
`--open photo.tiff look.cube`. The app reads the named files in order and
writes to `Documents/Preview`. Use the JSON report as the completion marker.

## XCTest

Open the workspace, select **ColorLab** and a fresh English-language iPhone
or iPad simulator, then press **Command-U**. Use the Test navigator to run a
single case. The tests use the included samples and render the Sunset chart.
No personal images or preloaded Files folders are needed.

The **build-and-test** workflow runs the full Debug suite on a fresh iPhone
and a fresh iPad simulator. Tests run serially within each job to keep Photos,
Files and clipboard operations separate. Each job checks for missing, skipped
or failed cases. Download the corresponding **ColorLab-XCTest** artifact and
open `ColorLab.xcresult` in Xcode to inspect screenshots, metrics and failures.
Results and logs are retained for 14 days.

The simulator-only Photos and Files cases reset the app's Photos permission,
add images to Photos, save files, and copy an ICC profile and a JSON report.
Use a disposable simulator with clipboard sharing disabled if you want to
keep the Mac clipboard unchanged. The test helper LabReceiver provides local
Files samples and checks the pasted ICC against the report. The gesture
case opens the GitHub project link and returns to Color Lab.

For device tests, select your signing team for **ColorLab**, **ColorLabUITests**
and **LabReceiver**. The helper is a test dependency only. Tests relaunch
Color Lab and discard unsaved edits. Use the gesture, Spectrum or performance
cases for profiling. Set
`LAB_PROFILE_SECONDS` under **Run > Arguments > Environment Variables** to
pause at the profiling checkpoints for Instruments. The shared Test action
inherits the Run environment.

## Benchmark

Run the benchmark in the app or launch with `--benchmark`. The CPU runs the
iccDEV matrix round trip and the RGB to 8CLR DeviceLink on one and four threads.
The latter uses the NEON build. Metal processes the same trilinear table and
input as the single-threaded DeviceLink. Only this stage runs on the GPU.

The benchmark compiles `Interpolate.metal.txt` at runtime. A shader compiler
or pipeline warning fails the Metal row before GPU work begins. The app and
`Documents/Benchmark.json` show the diagnostic alongside the CPU results.

`Documents/Benchmark.json` records timed passes after one warm-up, hashes and
the Metal comparison. CPU rows require the upstream checksums. Metal reports
both bit equality and an absolute error limit of eight float32 epsilons.
Unavailable Metal is marked skipped. Compare device results separately from
simulator timings. Metal timing includes encoding through completion with
resident buffers, excluding pipeline compilation and initial upload.
