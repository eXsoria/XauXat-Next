import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

// Both the Photos representation and the in-memory player may reference
// only media stored inside the selected container.
private func movieAsset(_ url: URL) -> AVURLAsset {
    AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
    ])
}

struct XauMovieInput: Sendable {
    enum Failure: Error { case tooLarge, unreadable }
    let movie: XauVideoData
    let seconds: Int
    let poster: CGImage

    static func read(_ url: URL?) -> Result<Self, Failure> {
        do {
            guard let url, url.isFileURL else { return .failure(.unreadable) }
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
                return .failure(.unreadable)
            }
            guard size <= XauPickedAttachment.maxBytes else { return .failure(.tooLarge) }
            let reader = try FileHandle(forReadingFrom: url)
            defer { try? reader.close() }
            guard let bytes = try reader.read(upToCount: XauPickedAttachment.maxBytes + 1),
                  bytes.count == size, let movie = XauVideoData(bytes) else { return .failure(.unreadable) }
            return prepare(movie, asset: movieAsset(url))
        } catch { return .failure(.unreadable) }
    }

    static func read(bytes: Data) -> Result<Self, Failure> {
        guard let movie = XauVideoData(bytes) else { return .failure(.unreadable) }
        let reader = MovieReader(movie)
        return withExtendedLifetime(reader) { prepare(movie, asset: reader.asset()) }
    }

    private static func prepare(_ movie: XauVideoData, asset: AVURLAsset) -> Result<Self, Failure> {
        do {
            let duration = asset.duration.seconds
            guard duration.isFinite, duration > 0, duration <= 86_400, asset.isPlayable,
                  !asset.hasProtectedContent, !asset.tracks(withMediaType: .video).isEmpty else {
                return .failure(.unreadable)
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 480)
            let poster = try generator.copyCGImage(at: .zero, actualTime: nil)
            return .success(Self(movie: movie, seconds: Int(duration), poster: poster))
        } catch { return .failure(.unreadable) }
    }

    @MainActor func selected() -> XauPickedAttachment? {
        guard let thumbnail = XauPickedAttachment.photo(UIImage(cgImage: poster))?.preview else { return nil }
        let suffix = movie.quickTime ? "mov" : "mp4"
        return XauPickedAttachment(name: "VID_\(UUID().uuidString).\(suffix)", kind: "video",
                                   data: movie.bytes, preview: thumbnail, duration: seconds)
    }
}

/// Serve exactly the selected bytes to AVPlayer, without writing the decoded
/// file to an app directory or resolving a sender-provided path.
private final class MovieReader: NSObject, AVAssetResourceLoaderDelegate {
    private let movie: XauVideoData
    private let source: URL
    private let queue = DispatchQueue(label: "pt.exsoria.xauxat.next.movie")

    init(_ movie: XauVideoData) {
        self.movie = movie
        source = URL(string: movie.quickTime ? "xau-video://local/clip.mov" : "xau-video://local/clip.mp4")!
        super.init()
    }

    func asset() -> AVURLAsset {
        let asset = movieAsset(source)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func makePlayer() -> AVPlayer {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset()))
        player.allowsExternalPlayback = false
        return player
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == source, request.dataRequest != nil || request.contentInformationRequest != nil else {
            return false
        }
        if let info = request.contentInformationRequest {
            info.contentType = movie.quickTime ? UTType.quickTimeMovie.identifier : UTType.mpeg4Movie.identifier
            info.contentLength = Int64(movie.bytes.count)
            info.isByteRangeAccessSupported = true
        }
        if let data = request.dataRequest {
            guard let bytes = movie.slice(requested: data.requestedOffset, length: data.requestedLength,
                                          current: data.currentOffset, untilEnd: data.requestsAllDataToEndOfResource) else {
                request.finishLoading(with: CocoaError(.fileReadCorruptFile))
                return true
            }
            if !bytes.isEmpty { data.respond(with: bytes) }
        }
        request.finishLoading()
        return true
    }
}

struct XauMoviePlayer: UIViewControllerRepresentable {
    let data: Data

    final class Coordinator {
        fileprivate var reader: MovieReader?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = false
        if let movie = XauVideoData(data) {
            let reader = MovieReader(movie)
            context.coordinator.reader = reader
            controller.player = reader.makePlayer()
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        controller.player?.pause()
        controller.player?.replaceCurrentItem(with: nil)
        controller.player = nil
        coordinator.reader = nil
    }
}
