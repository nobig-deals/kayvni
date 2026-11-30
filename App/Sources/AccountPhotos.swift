import AppKit
import NodCore
import SwiftUI
import UniformTypeIdentifiers

/// A photo the owner picks for an account, shown in the account switcher instead of the coloured initial.
/// Kept as a small square PNG next to the database, one file per account id.
extension AppModel {
    private var photoDir: URL { rulesURL.deletingLastPathComponent().appending(path: "photos") }

    func loadPhotos() {
        var found: [Int64: NSImage] = [:]
        for account in accounts {
            guard let id = account.id, let image = NSImage(contentsOf: photoDir.appending(path: "\(id).png")) else { continue }
            found[id] = image
        }
        photos = found
    }

    /// Crops the picture to a centred square and stores it at 160 px, enough for a sharp 34 pt chip on Retina.
    func setPhoto(from url: URL, for id: Int64) {
        guard let image = NSImage(contentsOf: url), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            undo = Undo(message: "Tenhle soubor se jako obrázek otevřít nedá.")
            return
        }
        let side = min(cg.width, cg.height)
        let square = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) ?? cg
        let px = 160
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(square, in: CGRect(x: 0, y: 0, width: px, height: px))
        guard let out = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(at: photoDir, withIntermediateDirectories: true)
        try? png.write(to: photoDir.appending(path: "\(id).png"))
        photos[id] = NSImage(data: png)
    }

    func removePhoto(for id: Int64) {
        try? FileManager.default.removeItem(at: photoDir.appending(path: "\(id).png"))
        photos[id] = nil
    }

    /// Asks for a picture with the standard open panel.
    func pickPhoto(for id: Int64) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Vyber fotku nebo logo pro přepínač účtů"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.setPhoto(from: url, for: id)
        }
    }
}

/// An account's chip: its photo, or the first letter on the account colour.
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    let account: Account
    var size: CGFloat = 34

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29)
        if let id = account.id, let photo = model.photos[id] {
            Image(nsImage: photo).resizable().scaledToFill().frame(width: size, height: size).clipShape(shape)
        } else {
            Text(String(account.name.prefix(1))).font(.system(size: size * 0.41, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size).background(Color(css: account.color), in: shape)
        }
    }
}

/// The photo row in Settings → Účty: the current chip, pick, drop or remove a picture.
struct AccountPhotoPicker: View {
    @Environment(AppModel.self) private var model
    let account: Account
    @State private var dropping = false

    var body: some View {
        let id = account.id ?? 0
        LabeledContent {
            HStack(spacing: 10) {
                AccountAvatar(account: account, size: 30)
                    .overlay { if dropping { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.accent, lineWidth: 2).padding(-3) } }
                    .dropDestination(for: URL.self) { urls, _ in
                        guard let url = urls.first else { return false }
                        model.setPhoto(from: url, for: id)
                        return true
                    } isTargeted: { dropping = $0 }
                Button("Vybrat…") { model.pickPhoto(for: id) }
                if model.photos[id] != nil { Button("Odebrat") { model.removePhoto(for: id) } }
            }
        } label: {
            Text("Fotka v přepínači účtů")
            Text("Obrázek sem můžeš i přetáhnout.")
        }
    }
}
