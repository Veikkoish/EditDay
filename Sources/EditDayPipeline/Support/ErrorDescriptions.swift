import EditDayCore
import EditDayGraphics
import EditDayMedia
import EditDayServices
import EditDayVision
import Foundation

// Readable text wherever an error ends up in a message through `localizedDescription`,
// instead of "The operation couldn't be completed. (EditDayMedia.MediaError error 0.)".

extension PipelineError: LocalizedError { public var errorDescription: String? { message } }
extension StoreError: LocalizedError { public var errorDescription: String? { PipelineError.store(self).message } }
extension MediaError: LocalizedError { public var errorDescription: String? { PipelineError.media(self).message } }
extension MediaStoreError: LocalizedError { public var errorDescription: String? { PipelineError.mediaStore(self).message } }
extension SpeechError: LocalizedError { public var errorDescription: String? { PipelineError.speech(self).message } }
extension UsageError: LocalizedError { public var errorDescription: String? { PipelineError.usage(self).message } }
extension AudioDSPError: LocalizedError { public var errorDescription: String? { PipelineError.audio(self).message } }
extension RenderError: LocalizedError { public var errorDescription: String? { PipelineError.render(self).message } }
extension GraphicsError: LocalizedError { public var errorDescription: String? { PipelineError.graphics(self).message } }
extension MotionError: LocalizedError { public var errorDescription: String? { PipelineError.motion(self).message } }
extension BlenderError: LocalizedError { public var errorDescription: String? { PipelineError.blender(self).message } }
extension PublishError: LocalizedError { public var errorDescription: String? { message } }
extension YouTubeError: LocalizedError { public var errorDescription: String? { message } }
extension SocialError: LocalizedError { public var errorDescription: String? { message } }
extension SearchError: LocalizedError { public var errorDescription: String? { message } }
extension AudioRecorderError: LocalizedError { public var errorDescription: String? { message } }
extension VisionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable(_, let message), .failed(let message): message
        }
    }
}
extension FootageIndexError: LocalizedError { public var errorDescription: String? { message } }
