import Foundation

// Both boundaries are bounded independently. Skipping an intermediate preview
// is safe because each backend record contains the cumulative generated text.
// Keep the actual preceding token with it for the value-change display.
struct ModelStream {
    struct Input {
        let run:ModelRun
        let previous:ModelRun?
    }
    struct Output {
        let snapshot:ModelSnapshot
        let previous:ModelRun?
    }
    private let source:AsyncThrowingStream<Input,Error>.Continuation
    let frames:AsyncThrowingStream<Output,Error>
    private let projection:Task<Void,Never>

    init(_ folder:ModelDirectory) {
        let (incoming,writer)=AsyncThrowingStream<Input,Error>.makeStream(bufferingPolicy:.bufferingNewest(1))
        let (ready,publisher)=AsyncThrowingStream<Output,Error>.makeStream(bufferingPolicy:.bufferingNewest(1))
        source=writer
        frames=ready
        projection=Task.detached(priority:.userInitiated) {
            do {
                for try await input in incoming {
                    try Task.checkCancellation()
                    let snapshot=ModelSnapshot(folder,input.run)
                    try Task.checkCancellation()
                    if case .terminated=publisher.yield(Output(snapshot:snapshot,previous:input.previous)){break}
                }
                // Termination follows the last complete frame, even if the
                // consumer has not yet had time to read that frame.
                publisher.finish()
            } catch {publisher.finish(throwing:error)}
        }
    }
    func send(_ run:ModelRun,previous:ModelRun?)throws {
        if case .terminated=source.yield(Input(run:run,previous:previous)){throw CancellationError()}
    }
    func finish(_ result:Result<Void,Error>) {
        switch result {
        case .success:source.finish()
        case .failure(let error):source.finish(throwing:error)
        }
    }
    func cancel() {
        projection.cancel()
        source.finish()
    }
}
