# Vendored Swift-Atem

The `Atem` library from [Dev1an/Swift-Atem](https://github.com/Dev1an/Swift-Atem) at tag `2.0.0-alpha.2`, the only release with media pool support. The DocC catalogue and the example executables are left out.

Local changes:

- **Misaligned memory access.** Current Swift traps on these in debug builds:
  - `Messages/Message.swift`: `Message.Title.init(string:)` builds the `UInt32` from the four bytes instead of reading the string literal through a rebound pointer. It crashed when the first message handler was registered.
  - `Utilities/IntOperators.swift`: `FixedWidthInteger.init(from:)` uses `loadUnaligned`, and `UnsafeMutableBufferPointer.write(_:at:)` uses `storeBytes`. Every incoming message was parsed through the read.
  - `MediaTransferManager.swift`: uses `loadUnaligned` when scanning for run-length markers.
- **Still colour conversion** (`MediaConverter/422 ABLARL YUV.swift`), now BT.709 studio range throughout:
  - The decoder (`rgba(from:)`) mixed 8-bit and 10-bit values when computing green, so pure red came back with green at 68. It's now the exact inverse of the encoder.
  - The encoder scaled chroma by 4 instead of 896/255, which oversaturated uploaded stills by about 14%.

- **Switcher model selection.** In `Switcher.swift`, `Switcher.init` takes an `initialState` (the message payloads sent to each controller that connects); the built-in state (`initialMessages`) is now public. A client is now dropped only once 500 packets are unacknowledged, up from 50, because larger switchers such as the Constellation 8K send about 80 packets of initial state before the first acknowledgement.

- **Packet filling.** In `Connection.swift`, a new packet starts when the current one is full. It used to compare the whole outgoing buffer with 1420 bytes, so after the first packet every message got its own. A new controller of a switcher with many changed messages (an 8K once ATEM Software Control has set its cameras) then had more than 500 packets and was dropped at once.

- **Message trace.** In `MessageHandler.swift`, setting the `ATEM_TRACE` environment variable prints the title and first 16 data bytes of every incoming message to standard error (read once at startup).

- **Messages by title.** `SwitcherConnections` gains `when(title:_:)`, for handlers of messages that have no `Message` type, and `send(title:data:)`. `ConnectionState` gains `send(title:data:)`.
- **Watching and replaying messages.** `ContextualMessageHandler` gains `observer`, called with every message that has a title handler just before that handler, and `handle(title:data:in:)`. `SwitcherConnections` exposes them as `observe(_:)` and `receive(title:data:from:)`, which macros use to record commands and run them.
- **Clip frame upload.** `Controller.uploadClipFrame(clip:frame:data:uncompressedSize:name:)` uploads into store `clip + 1`, like `uploadStill` does into store 0, for the simulator's checks.
- **Macro upload.** `Do.StartDataTransfer.Mode` gains `writeMacro` (768), which ATEM Software Control uses to upload a macro into store 0xffff, and an unknown mode now fails to parse instead of crashing. `Controller.uploadMacro(index:data:name:description:)` uploads one, for the simulator's checks.
- **Current state on connect.** `SwitcherConnections.sendOnConnect(_:)` supplies the message payloads sent to each controller that connects, in place of the fixed initial state.

Drop this folder and go back to the upstream package once a release includes equivalent fixes.
- **Windows sockets.** SwiftNIO's Windows sockets close on `WSAEWOULDBLOCK` (apple/swift-nio#3708), so:
  - `HandlerWithTimer` and its subclasses send through `Datagrams` (an event loop and a send function) instead of a `ChannelHandlerContext`, and take datagrams in `received(_:from:)`.
  - `Utilities/UDPEndpoint.swift` binds the switcher's and controller's socket: a NIO datagram channel (with SwiftNIO's portable `SO_REUSEADDR` option), or on Windows `Utilities/WinsockUDP.swift`, a blocking Winsock socket read on a thread of its own, with an 8 MB receive buffer and `SIO_UDP_CONNRESET` off.
  - `Switcher.channel` is replaced by `started`, `closed` and `close()`; `Controller.channel` is gone.
- **UDP timing.** With the `ATEM_UDP_STATS` environment variable set, `Utilities/UDPStats.swift` prints each socket's traffic, handling time, event loop wait and timer lateness once a second.
- **Channel errors.** `HandlerWithTimer` prints errors that reach it (`channel error: …`) before passing them on; NIO otherwise closes the channel without saying why.
