extension Task where Failure == Never {
    /// Waits for the task to be done, but no longer than `limit`. The task
    /// itself is left to go on.
    package func wait(atMost limit: Duration) async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: limit)
            signal.finish()
        }
        Task<Void, Never> {
            _ = await self.value
            signal.finish()
        }
        for await _ in done {}
        timer.cancel()
    }
}
