import Foundation

/// The index here is in GGML storage order (first dimension contiguous).
/// The caller chooses a new URL. No project state or open file is mutated.
enum ModelWeightWriter {
    struct Result: Decodable, Sendable {
        let previous: Float
        let actual: Float
        let type: String
        let blockSize: Int
        let changed: Int
        let cloned: Bool
    }

    private struct Edit: Encodable {
        let tensor: String
        let index: Int
        let value: Float
    }

    static func write(source: URL, destination: URL, tensor: String, index: Int, value: Float,
                      executable: URL, job: LocalJob = LocalJob()) async throws -> Result {
        guard source.isFileURL, destination.isFileURL, destination.pathExtension.lowercased()=="gguf",
              source.standardizedFileURL != destination.standardizedFileURL else {
            throw Issue("请选择新的 .gguf 文件，原模型会保留")
        }
        guard index>=0, value.isFinite, !tensor.isEmpty else {throw Issue("权重位置或数值无效")}
        try Task.checkCancellation()
        let input = try JSONEncoder().encode(Edit(tensor:tensor,index:index,value:value))
        return try await Task.detached(priority:.userInitiated) {
            let bytes = try job.run(executable,args:["edit",source.path,destination.path],
                                           input:input,resources:executable.deletingLastPathComponent())
            return try JSONDecoder().decode(Result.self,from:bytes)
        }.value
    }
}
