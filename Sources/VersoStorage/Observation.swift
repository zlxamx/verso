// GRDB ValueObservation → AsyncStream（契约 §0.2）：写事务提交后自动重算并推送，去重；订阅方取消即停止。

import GRDB

extension LibraryDatabase {
  func observe<T: Equatable & Sendable>(
    _ label: String, _ fetch: @escaping @Sendable (Database) throws -> T
  ) -> AsyncStream<T> {
    let observation = ValueObservation.tracking(fetch).removeDuplicates()
    let writer = self.writer
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let cancellable = observation.start(
        in: writer, scheduling: .async(onQueue: .global(qos: .userInitiated)),
        onError: { error in
          // 观察出错（库被关闭等）只结束流，不抛给界面
          continuation.finish()
        },
        onChange: { value in continuation.yield(value) })
      continuation.onTermination = { _ in cancellable.cancel() }
    }
  }
}
