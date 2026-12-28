import ClawCore
import ClawTestSupport
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization
import Testing

@testable import ClawHTTP

// MARK: - Streaming loopback server

/// Writes a head and a burst of chunks, then ends the response. The gate opens once the last write
/// has actually left, so a test can wait for the whole burst to be in flight instead of guessing.
private final class BurstingHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart

  typealias OutboundOut = HTTPServerResponsePart

  private let written: AsyncGate
  private let chunkCount: Int
  private let chunkBytes: Int

  init(written: AsyncGate, chunkCount: Int, chunkBytes: Int) {
    self.written = written
    self.chunkCount = chunkCount
    self.chunkBytes = chunkBytes
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    guard case .end = unwrapInboundIn(data) else {
      return
    }

    let headers = HTTPHeaders([("content-type", "text/event-stream")])
    context.write(
      wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))),
      promise: nil
    )
    for chunkIndex in 0..<chunkCount {
      var buffer = context.channel.allocator.buffer(capacity: chunkBytes)
      buffer.writeString(BurstingServer.chunkText(index: chunkIndex, bytes: chunkBytes))
      context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    }
    let finalWrite = context.eventLoop.makePromise(of: Void.self)
    context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: finalWrite)
    finalWrite.futureResult.whenComplete { [written] _ in
      written.open()
    }
  }
}

private final class BurstingServer: @unchecked Sendable {
  private let group: MultiThreadedEventLoopGroup
  private let channel: Channel
  let written: AsyncGate
  let port: Int

  /// Chunks are fixed width so a test can state the expected transfer exactly, and carry their index
  /// so a dropped or reordered one shows up as a mismatch rather than a byte count that still adds up.
  static func chunkText(index: Int, bytes: Int) -> String {
    let marker = "data:\(index);"
    return marker.count >= bytes
      ? String(marker.prefix(bytes)) : marker + String(repeating: "-", count: bytes - marker.count)
  }

  static func expectedBody(chunkCount: Int, chunkBytes: Int) -> Data {
    Data(
      (0..<chunkCount).map { index in
        chunkText(index: index, bytes: chunkBytes)
      }.joined().utf8
    )
  }

  private init(group: MultiThreadedEventLoopGroup, channel: Channel, written: AsyncGate) {
    self.group = group
    self.channel = channel
    self.written = written
    port = channel.localAddress?.port ?? 0
  }

  func url() -> String {
    "http://127.0.0.1:\(port)/stream"
  }

  static func start(chunkCount: Int, chunkBytes: Int) async throws -> BurstingServer {
    let written = AsyncGate()
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let bootstrap = ServerBootstrap(group: group).serverChannelOption(
      ChannelOptions.backlog,
      value: 16
    ).childChannelInitializer { channel in
      channel.pipeline.configureHTTPServerPipeline().flatMap {
        channel.pipeline.addHandler(
          BurstingHandler(written: written, chunkCount: chunkCount, chunkBytes: chunkBytes)
        )
      }
    }
    let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
    return BurstingServer(group: group, channel: channel, written: written)
  }

  func close() async throws {
    try await channel.close().get()
    try await group.shutdownGracefully()
  }
}

private func withBurstingServer<Result>(
  chunkCount: Int = 1,
  chunkBytes: Int = 24,
  _ operation: (_ server: BurstingServer) async throws -> Result
) async throws -> Result {
  let server = try await BurstingServer.start(chunkCount: chunkCount, chunkBytes: chunkBytes)
  do {
    let result = try await operation(server)
    try await server.close()
    return result
  } catch {
    try? await server.close()
    throw error
  }
}

// MARK: - Executor streaming tests

@Suite(.serialized)
struct AsyncHTTPExecutorStreamingTests {
  private func streaming(
    maximumUnreadBytes: Int = 4 * 1024 * 1024,
    errorBytes: Int = 64 * 1024
  ) -> HTTPResponseBodyPolicy {
    .streaming(maximumUnreadBytes: maximumUnreadBytes, errorBytes: errorBytes)
  }

  private func streamRequest(
    url: String,
    policy: HTTPResponseBodyPolicy,
    timeoutSeconds: Int = 30,
    beginHandoff: (@Sendable () throws -> Void)? = nil
  ) -> HTTPRequest {
    HTTPRequest(
      method: .post,
      url: url,
      headers: [:],
      body: Data("{}".utf8),
      timeout: .seconds(timeoutSeconds),
      responseBodyPolicy: policy,
      beginHandoff: beginHandoff
    )
  }

  @Test(.timeLimit(.minutes(1)))
  func slowConsumerBehindATinyUnreadCapStillReceivesEveryByte() async throws {
    // given — an unread allowance far smaller than the burst, so the producer must suspend repeatedly
    let chunkCount = 128
    let chunkBytes = 24
    try await withBurstingServer(chunkCount: chunkCount, chunkBytes: chunkBytes) { server in
      try await withExecutor { executor in
        let exchange = try await executor.openStream(
          // Room for a handful of chunks against a burst of 128: enough to force the producer to
          // park over and over, loose enough not to rest on exactly how the transport frames them.
          streamRequest(url: server.url(), policy: streaming(maximumUnreadBytes: chunkBytes * 4))
        )

        // when — the whole burst is on the wire before a single chunk is read
        await server.written.wait()
        var collected = Data()
        for try await chunk in exchange.body {
          collected.append(chunk)
        }
        let termination = await exchange.awaitTermination()

        // then — bounding the queue suspends the producer; it never costs a byte
        #expect(
          collected == BurstingServer.expectedBody(chunkCount: chunkCount, chunkBytes: chunkBytes)
        )
        #expect(termination == .completed)
      }
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func handoffRefusalPreventsAStreamingSubmission() async throws {
    // given
    let counter = HandoffCounter()
    let routes = ["/stream": ScriptedResponse(status: .ok, body: "x")]
    try await withScriptedServer(routes: routes) { server in
      // when
      await #expect(throws: HandoffRefusal.self) {
        try await withExecutor { executor in
          _ = try await executor.openStream(
            streamRequest(
              url: server.url("/stream"),
              policy: streaming(),
              beginHandoff: counter.refusingCallback
            )
          )
        }
      }

      // then
      #expect(counter.value == 1)
      #expect(server.recorder.received.isEmpty)
    }
  }
}

// MARK: - Exchange ownership tests

/// The ownership rules exercised directly, where a producer's exit can be driven rather than raced:
/// the transport tests above prove the executor builds an exchange, these prove what an exchange
/// promises whoever joins it.
@Suite(.serialized)
struct HTTPStreamExchangeOwnershipTests {
  private let head = HTTPStreamHead(statusCode: 200, headers: [:])

  @Test(.timeLimit(.minutes(1)))
  func cancelWakesAProducerSuspendedOnAFullBuffer() async throws {
    // given — capacity for one chunk and no consumer, so the second send has nowhere to go
    let filled = AsyncGate()
    let exchange = HTTPStreamExchange.make(head: head, maximumUnreadBodyBytes: 4) { sink in
      do {
        try await sink.send(Data(repeating: 0x61, count: 4))
        filled.open()
        try await sink.send(Data(repeating: 0x62, count: 4))
        return .completed
      } catch {
        return .cancelled(.mayHaveBeenSent)
      }
    }

    // when — yielding drives the producer to its suspension point rather than waiting on a clock
    await filled.wait()
    for _ in 0..<10 {
      await Task.yield()
    }
    let termination = await exchange.cancelAndAwait()

    // then — a producer parked on a full buffer is woken, not stranded: no consumer ever read
    #expect(termination == .cancelled(.mayHaveBeenSent))
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellationMidTransferKeepsChunksTheConsumerWasAlreadyOwed() async throws {
    // given — a producer still working, with a delivered chunk sitting unread behind it
    let delivered = AsyncGate()
    let release = AsyncGate()
    defer { release.open() }
    let exchange = HTTPStreamExchange.make(head: head, maximumUnreadBodyBytes: 64) { sink in
      do {
        try await sink.send(Data("first".utf8))
        delivered.open()
        await release.waitIgnoringCancellation()
        try await sink.send(Data("second".utf8))
        return .completed
      } catch {
        return .cancelled(.mayHaveBeenSent)
      }
    }
    await delivered.wait()

    // when — cancelled with the transfer in flight, not after it had already run to completion
    exchange.cancel()
    release.open()
    let termination = await exchange.awaitTermination()
    var collected = Data()
    for try await chunk in exchange.body {
      collected.append(chunk)
    }

    // then — closing bounds the producer; it does not discard what the consumer was already owed,
    // and the chunk the cancellation cut off never arrives
    #expect(collected == Data("first".utf8))
    #expect(termination == .cancelled(.mayHaveBeenSent))
  }
}
