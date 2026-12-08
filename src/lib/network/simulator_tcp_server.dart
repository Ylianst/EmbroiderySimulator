import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'emb_protocol.dart';
import 'emb_relay.dart';

/// Loopback-only raw TCP relay. The byte callbacks must connect to real SCI1,
/// and [baudRate] must report SCI1's current divisor-derived baud rate.
///
/// Bind failures are reported through [error] and [onChanged], not thrown.
/// Port zero is supported for service tests; user settings should use 1..65535.
class SimulatorTcpServer {
  SimulatorTcpServer({
    required this.receive,
    required Stream<List<int>> transmitted,
    required this.baudRate,
    required this.machineRunning,
    this.onChanged,
  }) {
    _serialSubscription = transmitted.listen(
      _transmitted.add,
      onError: (Object error, StackTrace stack) {
        if (!_disposed) {
          _recordError('SCI stream failed: $error');
          _transmitted.addError(error, stack);
        }
      },
      onDone: () {
        if (!_disposed) {
          _recordError('SCI stream closed');
          unawaited(_transmitted.close());
        }
      },
    );
  }

  final void Function(List<int>) receive;
  final int Function() baudRate;
  final bool Function() machineRunning;
  final void Function()? onChanged;
  final _transmitted = StreamController<List<int>>.broadcast(sync: true);
  late final StreamSubscription<List<int>> _serialSubscription;

  ServerSocket? _server;
  StreamSubscription<Socket>? _accept;
  _ClientSession? _session;
  Future<void> _lifecycle = Future<void>.value();
  bool _disposed = false;
  int _port = 0;
  String? _error;

  bool get listening => _server != null;
  int get port => _port;
  String? get client => _session?.peer;
  String? get error => _error;

  Future<void> start(int port) {
    if (_disposed) throw StateError('TCP relay is disposed');
    RangeError.checkValueInInterval(port, 0, 65535, 'port');
    return _lifecycle = _lifecycle.then((_) async {
      await _stop();
      if (_disposed) return;
      _port = port;
      _error = null;
      try {
        final server = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
          shared: false,
        );
        if (_disposed) {
          await server.close();
          return;
        }
        _server = server;
        _port = server.port;
        _accept = server.listen(
          _connect,
          onError: (Object error) {
            _recordError('TCP listener failed: $error');
            unawaited(_shutdownAfterListenerFailure());
          },
          onDone: () {
            if (identical(_server, server)) {
              _recordError('TCP listener closed unexpectedly');
              unawaited(_shutdownAfterListenerFailure());
            }
          },
        );
      } on SocketException catch (error) {
        _recordError('Cannot listen on 127.0.0.1:$port: $error');
      }
      onChanged?.call();
    });
  }

  Future<void> _shutdownAfterListenerFailure() {
    return _lifecycle = _lifecycle.then((_) => _stop(clearError: false));
  }

  Future<void> stop() {
    return _lifecycle = _lifecycle.then((_) => _stop());
  }

  Future<void> _stop({bool clearError = true}) async {
    final server = _server;
    _server = null;
    final accept = _accept;
    _accept = null;
    // Cancel serial work synchronously before waiting for socket shutdown.
    final session = _session;
    final closing = session?.close();
    await accept?.cancel();
    await server?.close();
    await closing;
    if (identical(_session, session)) _session = null;
    if (clearError) _error = null;
    onChanged?.call();
  }

  void _connect(Socket socket) {
    if (_disposed || !listening || _session != null) {
      if (!_disposed && listening) {
        _recordError('A relay client is already connected');
      }
      socket.destroy();
      return;
    }
    socket.setOption(SocketOption.tcpNoDelay, true);
    final session = _ClientSession(this, socket);
    _session = session;
    session.listen();
    onChanged?.call();
  }

  Future<void> _disconnect(_ClientSession session, String? reason) async {
    if (reason != null) _recordError(reason);
    await session.close();
    if (identical(_session, session)) {
      _session = null;
      onChanged?.call();
    }
  }

  void _recordError(String message) {
    _error = message;
    onChanged?.call();
  }

  void _clearError() {
    if (_error == null) return;
    _error = null;
    onChanged?.call();
  }

  /// Stops accepting and cancels pending serial reads immediately.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_session?.close());
    unawaited(stop());
    unawaited(_serialSubscription.cancel());
    unawaited(_transmitted.close());
  }
}

class _CallbackLink implements EmbLink {
  _CallbackLink(this.server, this.received, this.isClosed);
  final SimulatorTcpServer server;
  @override
  final Stream<int> received;
  final bool Function() isClosed;

  @override
  void write(List<int> data) {
    if (isClosed()) throw StateError('relay client disconnected');
    if (!server.machineRunning()) {
      throw StateError('machine is paused or powered off');
    }
    server.receive(data);
  }
}

class _ClientSession {
  _ClientSession(this.server, this.socket)
    : peer = '${socket.remoteAddress.address}:${socket.remotePort}' {
    _link = _CallbackLink(server, _serial.stream, () => _closed);
    _newStack();
  }

  static const _maxBuffered = 131112;
  static const _maxQueued = 64;
  static const _maxQueuedBytes = 262144;
  final SimulatorTcpServer server;
  final Socket socket;
  final String peer;
  final _serial = StreamController<int>.broadcast(sync: true);
  final List<int> _buffer = [];
  final Queue<EmbMessage> _queue = Queue<EmbMessage>();
  final Set<String> _ids = {};
  late final _CallbackLink _link;
  late EmbSerialStack _stack;
  late EmbRelay _relay;
  StreamSubscription<Uint8List>? _incoming;
  StreamSubscription<List<int>>? _outgoing;
  Future<void> _processing = Future<void>.value();
  Future<void>? _closing;
  Future<void>? _stackCancellation;
  Timer? _pauseMonitor;
  int _queuedBytes = 0;
  bool _closed = false;
  bool _busy = false;
  bool _needsSync = true;
  bool _stackDead = false;

  void _newStack() {
    _stack = EmbSerialStack(_link, maxRetries: 0);
    _relay = EmbRelay(
      _stack,
      actualBaudRate: server.baudRate,
      machineRunning: server.machineRunning,
      isListening: () => server.listening,
      lastError: () => server.error,
      describeLink: () => 'simulator:SCI1',
    );
    _stackDead = false;
  }

  void listen() {
    _outgoing = server._transmitted.stream.listen(
      (data) {
        if (!_closed) {
          for (final byte in data) {
            _serial.add(byte);
          }
        }
      },
      onError: (Object error) => _fail('SCI stream failed: $error'),
      onDone: () => _fail('SCI stream closed'),
    );
    _incoming = socket.listen(
      _onData,
      onError: (Object error) => _fail('TCP client failed: $error'),
      onDone: () {
        if (!_closed) _fail('TCP client disconnected');
      },
    );
    // Socket.done can fail independently of the input subscription.
    unawaited(
      socket.done.then<void>(
        (_) {},
        onError: (Object error) {
          if (!_closed) _fail('TCP output failed: $error');
        },
      ),
    );
  }

  void _fail(String message) {
    if (!_closed) unawaited(server._disconnect(this, message));
  }

  void _onData(Uint8List data) {
    if (_closed) return;
    if (_buffer.length + data.length > _maxBuffered) {
      _fail('TCP receive buffer limit exceeded');
      return;
    }
    _buffer.addAll(data);
    try {
      while (_buffer.isNotEmpty) {
        final message = EmbProtocol.decode(_buffer);
        if (message == null) break;
        _buffer.removeRange(0, message.totalLength);
        final idKey = message.requestId.toUpperCase();
        if (!_ids.add(idKey)) {
          throw EmbFormatException('duplicate outstanding request ID');
        }
        if (_ids.length > _maxQueued ||
            _queuedBytes + message.totalLength > _maxQueuedBytes) {
          throw EmbFormatException('TCP request queue limit exceeded');
        }
        _queuedBytes += message.totalLength;
        _queue.add(message);
      }
    } on EmbFormatException catch (error) {
      _fail('Invalid relay frame: $error');
      return;
    }
    if (!_busy && _queue.isNotEmpty) {
      _busy = true;
      _processing = _drain();
    }
  }

  static bool _isSerial(String type) => const {
    EmbType.read,
    EmbType.largeRead,
    EmbType.write,
    EmbType.upload,
    EmbType.checksum,
    EmbType.sessionOpen,
    EmbType.sessionClose,
    EmbType.baud,
    EmbType.reset,
  }.contains(type);

  Future<void> _drain() async {
    try {
      while (!_closed && _queue.isNotEmpty) {
        final message = _queue.removeFirst();
        Uint8List response;
        try {
          EmbRelay.validatePayload(message);
          if (_stackDead) {
            await _stackCancellation;
            if (_closed) break;
            _newStack();
          }
          if (_isSerial(message.type) && server.machineRunning()) {
            _pauseMonitor = Timer.periodic(const Duration(milliseconds: 10), (
              _,
            ) {
              if (!server.machineRunning() && !_stackDead) {
                _stackDead = true;
                _needsSync = true;
                _stackCancellation = _stack.dispose();
              }
            });
            if (_needsSync) {
              await _stack.resync();
              _needsSync = false;
            }
          }
          if (_closed) break;
          response = await _relay.handle(message);
        } on EmbFormatException catch (error) {
          response = EmbProtocol.errorResponse(
            message.requestId,
            '$error',
            EmbError.invalidParameters,
          );
        } on EmbMachineException catch (error) {
          response = EmbProtocol.errorResponse(
            message.requestId,
            '$error',
            message.type == EmbType.baud
                ? EmbError.baudChangeFailed
                : error.timedOut
                ? EmbError.machineTimeout
                : EmbError.machineError,
          );
        } catch (error) {
          response = EmbProtocol.errorResponse(
            message.requestId,
            '$error',
            EmbError.machineError,
          );
        } finally {
          _pauseMonitor?.cancel();
          _pauseMonitor = null;
        }
        if (_closed) break;
        final decoded = EmbProtocol.decode(response)!;
        if (decoded.type == EmbType.error) {
          final details =
              jsonDecode(utf8.decode(decoded.payload)) as Map<String, dynamic>;
          server._recordError('${message.type}: ${details['error']}');
          if (_isSerial(message.type)) _needsSync = true;
        } else if (_isSerial(message.type)) {
          server._clearError();
        }
        socket.add(response);
        // Bound output as well as input if a client stops reading.
        await socket.flush().timeout(const Duration(seconds: 2));
        _queuedBytes -= message.totalLength;
        _ids.remove(message.requestId.toUpperCase());
      }
    } catch (error) {
      if (!_closed) _fail('TCP request processing failed: $error');
    } finally {
      _busy = false;
    }
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _buffer.clear();
    _queue.clear();
    _ids.clear();
    _queuedBytes = 0;
    _pauseMonitor?.cancel();
    _pauseMonitor = null;
    final cancellation = _stack.dispose();
    socket.destroy();
    return _closing = _finishClose(cancellation);
  }

  Future<void> _finishClose(Future<void> cancellation) async {
    await cancellation;
    await _incoming?.cancel();
    await _outgoing?.cancel();
    await _processing;
    await _serial.close();
  }
}
