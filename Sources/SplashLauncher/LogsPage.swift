import SwiftUI

/// Splash's server output, with auto-scroll, Copy and Clear.
///
/// Long sessions can accumulate hundreds of thousands of characters; rendering the whole
/// buffer as one Text view eventually stalls the layout and shows blank. Only the tail is
/// rendered (Copy still copies the full log).
struct LogsPage: View {
    @ObservedObject var controller: SplashProcessController
    @State private var followLogs = true
    private let logEndID = "log-end"
    /// Lines kept in the rendered view; the full buffer stays available for Copy.
    private let renderedLineLimit = 2000

    /// Tail of the log, at most `renderedLineLimit` lines.
    private var renderedLogs: String {
        guard !controller.logs.isEmpty else { return "" }
        let lines = controller.logs.components(separatedBy: "\n")
        guard lines.count > renderedLineLimit else { return controller.logs }
        return lines.suffix(renderedLineLimit).joined(separator: "\n")
    }

    var body: some View {
        Panel("Server output", symbol: "terminal") {
            HStack(spacing: 10) {
                Text("Startup details and server activity").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Toggle("Auto-scroll", isOn: $followLogs)
                    .toggleStyle(.checkbox)
                    .help("Keep the newest output in view. Turn off to read earlier lines while Splash is busy.")
                CopyButton(text: controller.logs,
                           help: "Copy the server output to the clipboard. API keys are already redacted.") { copied in
                    Text(copied ? "Copied" : "Copy")
                }
                .disabled(controller.logs.isEmpty)
                Button("Clear logs") { controller.clearLogs() }.disabled(controller.logs.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(controller.logs.isEmpty ? "No activity yet. Server output will appear here after you start Splash." : renderedLogs)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
                        Color.clear.frame(height: 1).id(logEndID)
                    }
                }
                .onAppear { proxy.scrollTo(logEndID, anchor: .bottomLeading) }
                .onChange(of: controller.logs) {
                    if followLogs { proxy.scrollTo(logEndID, anchor: .bottomLeading) }
                }
                .onChange(of: followLogs) {
                    if followLogs { proxy.scrollTo(logEndID, anchor: .bottomLeading) }
                }
            }
            .frame(minHeight: 240, maxHeight: .infinity)
            .background(SplashTheme.inset, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
