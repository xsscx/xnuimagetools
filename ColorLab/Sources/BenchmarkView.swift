import SwiftUI

struct BenchmarkView: View {
    @Bindable var lab: Lab

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("CPU and Metal").font(.title2.bold())
                    Text("""
                         Compare iccDEV on one and four CPU threads with Metal on the same eight-channel lookup table.
                         """)
                        .font(.subheadline).foregroundStyle(.secondary)
                    Picker("Timed passes", selection: $lab.repeats) {
                        Text("1 pass").tag(1)
                        Text("3 passes").tag(3)
                        Text("5 passes").tag(5)
                    }
                    .pickerStyle(.segmented)
                    .disabled(lab.measuring)
                    .onChange(of: lab.repeats) { _, _ in
                        lab.results = nil
                        lab.benchmarkError = nil
                    }
                    if lab.measuring {
                        ProgressView("Measuring throughput").frame(maxWidth: .infinity)
                    } else {
                        Button(action: lab.run) {
                            Text("Run benchmark").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                .panel()
                if let error = lab.benchmarkError {
                    Text(error).foregroundStyle(.red).panel()
                }
                if let results = lab.results {
                    HStack {
                        Text("Throughput").font(.headline)
                        Spacer()
                        ShareLink(item: lab.benchmarkURL) {
                            Label("Report", systemImage: "square.and.arrow.up")
                        }
                    }
                    Text("""
                         \(results.metalDevice) / \(results.simulator ? "Simulator" : "Device")
                         iccDEV \(results.libraryVersion) / 8CLR NEON \(results.appleNeon)
                         """)
                        .font(.footnote).foregroundStyle(.secondary)
                    let fastest = results.rows.map(\.medianMpxPerSec).max() ?? 0
                    ForEach(results.rows, id: \.name) { row in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(row.name).font(.headline)
                                Spacer()
                                Text(row.status.uppercased()).font(.caption.bold())
                                    .foregroundStyle(row.status == "pass" ? .green :
                                                        row.status == "fail" ? .red : .secondary)
                            }
                            if row.medianMpxPerSec > 0 {
                                Text("\(row.medianMpxPerSec, specifier: "%.2f") Mpx/s")
                                    .font(.title3.bold().monospacedDigit())
                                ProgressView(value: row.medianMpxPerSec, total: max(1, fastest))
                                    .tint(row.name.contains("Metal") ? .teal : .indigo)
                                Text("""
                                     Range \(row.minMpxPerSec, specifier: "%.2f") to \
                                     \(row.maxMpxPerSec, specifier: "%.2f") Mpx/s
                                     """)
                                Text("\(row.pixels) pixels / \(row.checksum)").monospacedDigit()
                            }
                            Text(row.detail).foregroundStyle(.secondary)
                        }
                        .font(.footnote).panel()
                    }
                }
                Text("""
                     One warm-up precedes each measurement. Rates are medians. CPU times include Apply. \
                     Metal times include encoding, submission and completion with buffers already in memory. \
                     The matrix round trip is a separate CPU reference.
                     """)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 660)
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
    }
}
