import Darwin
import Foundation

enum ID3TrackMetadataContainer: Equatable, Sendable {
    case none
    case mpeg
    case wave
    case aiff
    case trueAudio
    case flac
    case nativeMetadata
    case unsafeID3Carrier

    var supportsSelectiveWriting: Bool {
        switch self {
        case .mpeg, .wave, .aiff, .trueAudio, .flac:
            return true
        case .none, .nativeMetadata, .unsafeID3Carrier:
            return false
        }
    }
}

enum ID3TrackMetadataWriter {
    private struct Operation {
        let field: PTID3MetadataField
        let action: PTID3PatchAction
        let value: String?
        var data: Data? = nil
    }

    private struct WriteError: LocalizedError {
        let detail: String

        var errorDescription: String? {
            detail
        }
    }

    static func probe(_ url: URL) -> ID3TrackMetadataContainer {
        let kind = url.path.withCString(PTID3ProbeContainerAtPath)
        switch kind.rawValue {
        case PTID3ContainerKindMPEG.rawValue:
            return .mpeg
        case PTID3ContainerKindWAVE.rawValue:
            return .wave
        case PTID3ContainerKindAIFF.rawValue:
            return .aiff
        case PTID3ContainerKindTrueAudio.rawValue:
            return .trueAudio
        case PTID3ContainerKindUnsafeID3Carrier.rawValue:
            return .unsafeID3Carrier
        case PTID3ContainerKindFLAC.rawValue:
            return .flac
        case PTID3ContainerKindNativeMetadata.rawValue:
            return .nativeMetadata
        default:
            return .none
        }
    }

    static func write(_ patch: TrackMetadataPatch, to url: URL) throws {
        let pending = operations(for: patch)
        guard !pending.isEmpty else { return }

        let allocatedValues: [UnsafeMutablePointer<CChar>?] = pending.map { operation in
            guard let value = operation.value else { return nil }
            return value.withCString { strdup($0) }
        }
        defer {
            for value in allocatedValues {
                free(value)
            }
        }

        let allocatedData: [UnsafeMutablePointer<UInt8>?] = pending.map { operation in
            guard let data = operation.data, !data.isEmpty else { return nil }
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: buffer, count: data.count)
            return buffer
        }
        defer { allocatedData.forEach { $0?.deallocate() } }

        var operations = pending.indices.map { index in
            PTID3MetadataOperation(
                field: pending[index].field,
                action: pending[index].action,
                value: allocatedValues[index].map { UnsafePointer<CChar>($0) },
                data: allocatedData[index].map { UnsafePointer<UInt8>($0) },
                dataSize: pending[index].data?.count ?? 0
            )
        }
        var errorBuffer = [CChar](repeating: 0, count: 1_024)

        let didWrite = url.path.withCString { path in
            operations.withUnsafeMutableBufferPointer { operationBuffer in
                errorBuffer.withUnsafeMutableBufferPointer { error in
                    PTID3WriteMetadataAtPath(
                        path,
                        operationBuffer.baseAddress,
                        operationBuffer.count,
                        error.baseAddress,
                        error.count
                    )
                }
            }
        }
        guard didWrite else {
            let detail = errorBuffer.withUnsafeBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress,
                      baseAddress.pointee != 0 else {
                    return "TagLib could not save the ID3v2 tag."
                }
                return String(cString: baseAddress)
            }
            throw WriteError(detail: detail)
        }
    }

    private static func operations(
        for patch: TrackMetadataPatch
    ) -> [Operation] {
        var result: [Operation] = []
        append(patch.title, field: PTID3MetadataFieldTitle, to: &result)
        append(patch.artist, field: PTID3MetadataFieldArtist, to: &result)
        append(patch.album, field: PTID3MetadataFieldAlbum, to: &result)
        append(patch.albumArtist, field: PTID3MetadataFieldAlbumArtist, to: &result)
        append(patch.composer, field: PTID3MetadataFieldComposer, to: &result)
        append(patch.genre, field: PTID3MetadataFieldGenre, to: &result)
        append(patch.releaseDate, field: PTID3MetadataFieldReleaseDate, to: &result)
        append(patch.trackNumber, field: PTID3MetadataFieldTrackNumber, to: &result)
        append(patch.trackTotal, field: PTID3MetadataFieldTrackTotal, to: &result)
        append(patch.discNumber, field: PTID3MetadataFieldDiscNumber, to: &result)
        append(patch.discTotal, field: PTID3MetadataFieldDiscTotal, to: &result)
        append(patch.bpm, field: PTID3MetadataFieldBPM, to: &result)
        appendCompilation(patch.compilation, to: &result)
        append(patch.comment, field: PTID3MetadataFieldComment, to: &result)
        if patch.removeEmbeddedLyrics {
            result.append(Operation(field: PTID3MetadataFieldEmbeddedLyrics,
                                    action: PTID3PatchActionRemove, value: nil))
        }
        if patch.removeEmbeddedArtwork {
            result.append(Operation(field: PTID3MetadataFieldEmbeddedArtwork,
                                    action: PTID3PatchActionRemove, value: nil))
        }
        if let lyrics = patch.embeddedLyrics {
            result.append(Operation(field: PTID3MetadataFieldEmbeddedLyrics,
                                    action: PTID3PatchActionSet, value: lyrics))
        }
        if let artwork = patch.embeddedArtwork {
            let mime = artwork.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            result.append(Operation(field: PTID3MetadataFieldEmbeddedArtwork,
                                    action: PTID3PatchActionSet, value: mime, data: artwork))
        }
        return result
    }

    private static func append(
        _ patch: MetadataPatchValue<String>,
        field: PTID3MetadataField,
        to operations: inout [Operation]
    ) {
        switch patch {
        case .unchanged:
            break
        case .set(let value):
            operations.append(
                Operation(
                    field: field,
                    action: PTID3PatchActionSet,
                    value: value
                )
            )
        case .remove:
            operations.append(
                Operation(
                    field: field,
                    action: PTID3PatchActionRemove,
                    value: nil
                )
            )
        }
    }

    private static func append(
        _ patch: MetadataPatchValue<Int>,
        field: PTID3MetadataField,
        to operations: inout [Operation]
    ) {
        switch patch {
        case .unchanged:
            break
        case .set(let value):
            operations.append(
                Operation(
                    field: field,
                    action: PTID3PatchActionSet,
                    value: String(value)
                )
            )
        case .remove:
            operations.append(
                Operation(
                    field: field,
                    action: PTID3PatchActionRemove,
                    value: nil
                )
            )
        }
    }

    private static func appendCompilation(
        _ patch: MetadataPatchValue<Bool>,
        to operations: inout [Operation]
    ) {
        switch patch {
        case .unchanged:
            break
        case .set(true):
            operations.append(
                Operation(
                    field: PTID3MetadataFieldCompilation,
                    action: PTID3PatchActionSet,
                    value: "1"
                )
            )
        case .set(false), .remove:
            operations.append(
                Operation(
                    field: PTID3MetadataFieldCompilation,
                    action: PTID3PatchActionRemove,
                    value: nil
                )
            )
        }
    }
}
