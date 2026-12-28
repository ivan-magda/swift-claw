import AsyncHTTPClient
import ClawCore
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization
import Testing

#if canImport(Network)
  import Network
#endif

@testable import ClawHTTP

// MARK: - Loopback harness

/// A scripted response for one request path.
struct ScriptedResponse: Sendable {
  let status: HTTPResponseStatus
  let headers: [(String, String)]
  let body: String

  init(status: HTTPResponseStatus, headers: [(String, String)] = [], body: String = "") {
    self.status = status
    self.headers = headers
    self.body = body
  }
}

/// What the server actually saw on the wire, which is the only witness to what the executor sent.
struct ReceivedRequest: Sendable, Equatable {
  let method: String
  let uri: String
  let headers: [String: [String]]
  let body: Data

  func values(for name: String) -> [String] {
    headers[name.lowercased()] ?? []
  }
}

/// Lock-backed rather than an actor so the handler records before it writes the response: by the
/// time a test holds the result, the record is already there and no gate is needed to see it.
final class RequestRecorder: Sendable {
  private let state = Mutex<[ReceivedRequest]>([])

  var received: [ReceivedRequest] {
    state.withLock { current in
      current
    }
  }

  func append(_ request: ReceivedRequest) {
    state.withLock { current in
      current.append(request)
    }
  }
}

/// A minimal HTTP/1.1 server: records each request and answers it with the scripted response for
/// its URI (or 404). Bound to 127.0.0.1 on an ephemeral port.
final class ScriptedHTTPServer: @unchecked Sendable {
  private let group: MultiThreadedEventLoopGroup
  private let channel: Channel
  let recorder: RequestRecorder
  let port: Int

  private init(group: MultiThreadedEventLoopGroup, channel: Channel, recorder: RequestRecorder) {
    self.group = group
    self.channel = channel
    self.recorder = recorder
    port = channel.localAddress?.port ?? 0
  }

  func url(_ path: String) -> String {
    "http://127.0.0.1:\(port)\(path)"
  }

  // Async bind/shutdown only: NIO's blocking `wait()`/`syncShutdownGracefully()` would park a Swift
  // concurrency cooperative thread, and enough of those in flight starve the pool and deadlock the
  // whole run on low-core hosts (CI runners). `get()` and the async `shutdownGracefully` never block.
  static func start(routes: [String: ScriptedResponse]) async throws -> ScriptedHTTPServer {
    let recorder = RequestRecorder()
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let bootstrap = ServerBootstrap(group: group).serverChannelOption(
      ChannelOptions.socketOption(.so_reuseaddr),
      value: 1
    ).childChannelInitializer { channel in
      channel.pipeline.configureHTTPServerPipeline().flatMap {
        channel.pipeline.addHandler(ScriptedHandler(routes: routes, recorder: recorder))
      }
    }
    let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
    return ScriptedHTTPServer(group: group, channel: channel, recorder: recorder)
  }

  func close() async throws {
    try await channel.close().get()
    try await group.shutdownGracefully()
  }
}

private final class ScriptedHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart

  typealias OutboundOut = HTTPServerResponsePart

  private let routes: [String: ScriptedResponse]
  private let recorder: RequestRecorder
  private var head: HTTPRequestHead?
  private var body = Data()

  init(routes: [String: ScriptedResponse], recorder: RequestRecorder) {
    self.routes = routes
    self.recorder = recorder
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    switch unwrapInboundIn(data) {
    case .head(let requestHead):
      head = requestHead
      body = Data()
    case .body(var buffer):
      if let bytes = buffer.readBytes(length: buffer.readableBytes) {
        body.append(contentsOf: bytes)
      }
    case .end:
      guard let requestHead = head else {
        return
      }
      var collected: [String: [String]] = [:]
      for header in requestHead.headers {
        collected[header.name.lowercased(), default: []].append(header.value)
      }
      recorder.append(
        ReceivedRequest(
          method: requestHead.method.rawValue,
          uri: requestHead.uri,
          headers: collected,
          body: body
        )
      )
      respond(context: context, uri: requestHead.uri)
    }
  }

  private func respond(context: ChannelHandlerContext, uri: String) {
    let scripted = routes[uri] ?? ScriptedResponse(status: .notFound, body: "missing")

    var responseHeaders = HTTPHeaders()
    responseHeaders.add(name: "content-length", value: "\(scripted.body.utf8.count)")
    for (name, value) in scripted.headers {
      responseHeaders.add(name: name, value: value)
    }
    context.write(
      wrapOutboundOut(
        .head(
          HTTPResponseHead(version: .http1_1, status: scripted.status, headers: responseHeaders)
        )
      ),
      promise: nil
    )
    context.write(
      wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(string: scripted.body)))),
      promise: nil
    )
    context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
  }
}

func withScriptedServer<Result>(
  routes: [String: ScriptedResponse],
  _ operation: (_ server: ScriptedHTTPServer) async throws -> Result
) async throws -> Result {
  let server = try await ScriptedHTTPServer.start(routes: routes)
  do {
    let result = try await operation(server)
    try await server.close()
    return result
  } catch {
    try? await server.close()
    throw error
  }
}

/// Accepts and reads a request, then never answers: the only way out is the request deadline.
private final class SilentHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {}
}

/// Closes the connection the moment a request arrives, so the client loses it before any head.
private final class CloseAfterRequestHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = HTTPServerRequestPart

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    guard case .end = unwrapInboundIn(data) else {
      return
    }
    context.close(promise: nil)
  }
}

/// A loopback server whose child pipeline the caller chooses, for the transport edges a scripted
/// response cannot express: a peer that never answers, or one that hangs up before the head.
final class BehaviourHTTPServer: @unchecked Sendable {
  enum Behaviour: Sendable {
    case neverResponds
    case closesBeforeHead
  }

  private let group: MultiThreadedEventLoopGroup
  private let channel: Channel
  let port: Int

  private init(group: MultiThreadedEventLoopGroup, channel: Channel) {
    self.group = group
    self.channel = channel
    port = channel.localAddress?.port ?? 0
  }

  func url(_ path: String) -> String {
    "http://127.0.0.1:\(port)\(path)"
  }

  static func start(behaviour: Behaviour) async throws -> BehaviourHTTPServer {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let bootstrap = ServerBootstrap(group: group).serverChannelOption(
      ChannelOptions.backlog,
      value: 16
    ).childChannelInitializer { channel in
      channel.pipeline.configureHTTPServerPipeline().flatMap {
        switch behaviour {
        case .neverResponds:
          return channel.pipeline.addHandler(SilentHandler())
        case .closesBeforeHead:
          return channel.pipeline.addHandler(CloseAfterRequestHandler())
        }
      }
    }
    let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
    return BehaviourHTTPServer(group: group, channel: channel)
  }

  func close() async throws {
    try await channel.close().get()
    try await group.shutdownGracefully()
  }
}

func withBehaviourServer<Result>(
  _ behaviour: BehaviourHTTPServer.Behaviour,
  _ operation: (_ server: BehaviourHTTPServer) async throws -> Result
) async throws -> Result {
  let server = try await BehaviourHTTPServer.start(behaviour: behaviour)
  do {
    let result = try await operation(server)
    try await server.close()
    return result
  } catch {
    try? await server.close()
    throw error
  }
}

/// `HTTPClient.syncShutdown()` is unavailable from async contexts and a `defer` cannot `await`; this
/// guarantees `shutdown()` on every exit path (AHC's `deinit` precondition-fails in debug builds if
/// a client is dropped un-shut-down).
func withHTTPClient<Result>(
  configuration: HTTPClient.Configuration = HTTPClient.Configuration(),
  _ operation: (_ client: HTTPClient) async throws -> Result
) async throws -> Result {
  let client = HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
  do {
    let result = try await operation(client)
    try await client.shutdown()
    return result
  } catch {
    try? await client.shutdown()
    throw error
  }
}

func withExecutor<Result>(
  configuration: HTTPClient.Configuration = HTTPClient.Configuration(),
  _ operation: (_ executor: AsyncHTTPExecutor) async throws -> Result
) async throws -> Result {
  try await withHTTPClient(configuration: configuration) { client in
    try await operation(AsyncHTTPExecutor(client: client))
  }
}

/// A handoff refusal a test can recognise by identity, standing in for the caller's own typed
/// refusal when its exposure ledger has already observed cancellation.
struct HandoffRefusal: Error, Equatable {}

/// Counts handoff invocations, because "exactly once" is the property under test and a boolean
/// could not tell one call from two.
final class HandoffCounter: Sendable {
  private let count = Mutex(0)

  var value: Int {
    count.withLock { current in
      current
    }
  }

  /// A handoff that refuses the attempt, as a caller's ledger does when it has already observed
  /// cancellation.
  var refusingCallback: @Sendable () throws -> Void {
    { [self] in
      record()
      throw HandoffRefusal()
    }
  }

  private func record() {
    count.withLock { current in
      current += 1
    }
  }
}

// MARK: - Tests

@Suite(.serialized)
struct AsyncHTTPExecutorGeneralRequestTests {
  private func buffered(
    successBytes: Int = 1024 * 1024,
    errorBytes: Int = 1024 * 1024
  ) -> HTTPResponseBodyPolicy {
    .buffered(successBytes: successBytes, errorBytes: errorBytes)
  }

  @Test(.timeLimit(.minutes(1)))
  func successBodyBeyondTheSuccessCapFailsRatherThanArrivingShort() async throws {
    // given
    try await withScriptedServer(
      routes: [
        "/big": ScriptedResponse(status: .ok, body: String(repeating: "a", count: 4096)),
      ]
    ) { server in
      // when
      let failure = await #expect(throws: HTTPTransportFailure.self) {
        try await withExecutor { executor in
          try await executor.execute(
            HTTPRequest(
              method: .get,
              url: server.url("/big"),
              headers: [:],
              body: nil,
              timeout: .seconds(5),
              responseBodyPolicy: buffered(successBytes: 128, errorBytes: 4096)
            )
          )
        }
      }

      // then — handing back the first 128 bytes would be indistinguishable from a whole payload, so
      // the over-cap 2xx is reported as the malformed response it is, naming the cap it stopped at
      #expect(failure?.disposition == .mayHaveBeenSent)
      #expect(failure?.safeMessage.contains("128") == true)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func handoffRefusalPreventsABufferedSubmission() async throws {
    // given — the caller's ledger has already observed cancellation and refuses the attempt
    let counter = HandoffCounter()
    let routes = ["/rpc": ScriptedResponse(status: .ok, body: "{}")]
    try await withScriptedServer(routes: routes) { server in
      // when
      await #expect(throws: HandoffRefusal.self) {
        try await withExecutor { executor in
          try await executor.execute(
            HTTPRequest(
              method: .post,
              url: server.url("/rpc"),
              headers: [:],
              body: Data("{}".utf8),
              timeout: .seconds(5),
              responseBodyPolicy: buffered(),
              beginHandoff: counter.refusingCallback
            )
          )
        }
      }

      // then — the refusal comes back untouched and nothing was sent
      #expect(counter.value == 1)
      #expect(server.recorder.received.isEmpty)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func closeBeforeHeadIsMayHaveBeenSent() async throws {
    // given — the peer took the request and hung up; whether it acted on it is unknowable
    try await withBehaviourServer(.closesBeforeHead) { server in
      // when
      let failure = await #expect(throws: HTTPTransportFailure.self) {
        try await withExecutor { executor in
          try await executor.execute(
            HTTPRequest(
              method: .post,
              url: server.url("/rpc"),
              headers: [:],
              body: Data("{}".utf8),
              timeout: .seconds(5),
              responseBodyPolicy: buffered()
            )
          )
        }
      }

      // then — an unknown pre-head failure never claims to be clean
      #expect(failure?.disposition == .mayHaveBeenSent)
    }
  }
}
