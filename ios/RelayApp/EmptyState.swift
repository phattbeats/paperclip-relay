import SwiftUI

/// Stand-in for `ContentUnavailableView`, which is iOS 17 and later.
/// This app targets iOS 16, so the empty state is hand-rolled.
struct EmptyState: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray")
                .font(.system(size: 30, weight: .medium))
                .foregroundColor(RelayDesign.accent)
                .frame(width: 64, height: 64)
                .background(RelayDesign.accentSoft, in: Circle())
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
