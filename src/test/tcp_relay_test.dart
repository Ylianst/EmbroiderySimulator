import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_simulator/network/emb_protocol.dart';
import 'package:embroidery_simulator/network/emb_relay.dart';
import 'package:embroidery_simulator/network/simulator_tcp_server.dart';
import 'package:flutter_test/flutter_test.dart';

class _Machine {
  final output = StreamController<List<int>>.broadcast(sync: true);
  final memory = List<int>.generate(65536, (i) => i & 255);
  final sent = <int>[];
  int baud = 19200;
  bool running = true;
  bool silent = false;
  bool poweredOff = false;
  bool changeActualBaud = true;
  bool baudClaimAck = false;
  int repeatedBaudAnnouncements = 0;
  String baudAnnouncement = 'BOS';
  bool sessionOpen = false;
  String command = '';
  int? uploadAddress;
  final uploadData = <int>[];

  void emit(List<int> data) => output.add(data);
  void text(String text) => emit(latin1.encode(text));

  void receive(List<int> bytes) {
    if (poweredOff) throw StateError('machine powered off');
    sent.addAll(bytes);
    if (silent) return;
    if (latin1.decode(bytes) == 'EB') {
      for (var i = 0; i < repeatedBaudAnnouncements; i++) {
        text(baudAnnouncement);
      }
    }
    for (final byte in bytes) {
      if (uploadAddress != null) {
        uploadData.add(byte);
        if (uploadData.length == 256) {
          for (var i = 0; i < 256; i++) {
            memory[(uploadAddress! + i) & 65535] = uploadData[i];
          }
          uploadAddress = null;
          uploadData.clear();
          text('O');
        }
        continue;
      }
      final char = String.fromCharCode(byte);
      if (command == 'TrME' && char != 'J' && char != 'Y') command = '';
      command += char;
      emit([byte]);
      if (command == 'RF?') {
        command = '';
      } else if (command == 'TrME') {
        sessionOpen = false;
      } else if (command == 'TrMEYQ') {
        sessionOpen = true;
        command = '';
        text('O');
      } else if (command.startsWith('TrMEJ') && command.length == 7) {
        if (changeActualBaud) {
          baud = {
            '11': 19200,
            '05': 57600,
            '02': 115200,
          }[command.substring(5)]!;
        }
        command = '';
        text('BOS');
      } else if (command == 'EB') {
        command = '';
        if (baudClaimAck) text('O');
      } else if ((command.startsWith('R') || command.startsWith('N')) &&
          command.length == 7) {
        final address = int.parse(command.substring(1), radix: 16);
        final data = List<int>.generate(
          command.startsWith('R') ? 32 : 256,
          (i) => address == 0x57ff80 && i == 0
              ? (sessionOpen ? 0 : 0xb4)
              : memory[(address + i) & 65535],
        );
        if (command.startsWith('R')) {
          text(data.map((b) => b.toRadixString(16).padLeft(2, '0')).join());
        } else {
          emit(data);
        }
        command = '';
        text('O');
      } else if (command.startsWith('W') && char == '?') {
        final address = int.parse(command.substring(1, 7), radix: 16);
        final data = command.substring(7, command.length - 1);
        for (var i = 0; i < data.length; i += 2) {
          memory[(address + i ~/ 2) & 65535] = int.parse(
            data.substring(i, i + 2),
            radix: 16,
          );
        }
        command = '';
      } else if (command.startsWith('L') && command.length == 13) {
        final address = int.parse(command.substring(1, 7), radix: 16);
        final length = int.parse(command.substring(7), radix: 16);
        var sum = 0;
        for (var i = 0; i < length; i++) {
          sum += memory[(address + i) & 65535];
        }
        command = '';
        text('${sum.toRadixString(16).padLeft(8, '0')}O');
      } else if (command.startsWith('PS') && command.length == 6) {
        uploadAddress = int.parse(command.substring(2), radix: 16);
        command = '';
        text('OE');
      }
    }
    // Model a short claim window: a separate receive('E') expires before a
    // second host round trip can supply B, whereas receive('EB') succeeds.
    if (command == 'E') {
      command = '';
      text('BOS');
    }
  }
}

class _Peer {
  _Peer(this.socket) {
    iterator = StreamIterator(messages.stream);
    subscription = socket.listen(
      (data) {
        buffer.addAll(data);
        while (true) {
          final frame = EmbProtocol.decode(buffer);
          if (frame == null) break;
          buffer.removeRange(0, frame.totalLength);
          messages.add(frame);
        }
      },
      onDone: () => messages.close(),
      onError: (Object error) {
        messages.addError(error);
        unawaited(messages.close());
      },
    );
    unawaited(socket.done.then<void>((_) {}, onError: (Object error) {}));
  }

  final Socket socket;
  final buffer = <int>[];
  final messages = StreamController<EmbMessage>();
  late final StreamIterator<EmbMessage> iterator;
  late final StreamSubscription<Uint8List> subscription;
  int id = 0;

  Uint8List frame(String type, [String text = '']) => EmbProtocol.encodeText(
    type,
    (++id).toRadixString(16).padLeft(8, '0'),
    text,
  );

  Future<EmbMessage> next() async {
    expect(await iterator.moveNext().timeout(const Duration(seconds: 3)), true);
    return iterator.current;
  }

  Future<EmbMessage> request(String type, [String text = '']) async {
    socket.add(frame(type, text));
    return next();
  }

  Future<void> close() async {
    socket.destroy();
    await iterator.cancel();
    await subscription.cancel();
    unawaited(messages.close());
  }
}

Future<void> _until(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('condition did not become true');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late _Machine machine;
  late SimulatorTcpServer server;
  final peers = <_Peer>[];
  int changes = 0;

  Future<_Peer> connect() async {
    final peer = _Peer(
      await Socket.connect(InternetAddress.loopbackIPv4, server.port),
    );
    peers.add(peer);
    return peer;
  }

  setUp(() async {
    machine = _Machine();
    changes = 0;
    server = SimulatorTcpServer(
      receive: machine.receive,
      transmitted: machine.output.stream,
      baudRate: () => machine.baud,
      machineRunning: () => machine.running,
      onChanged: () => changes++,
    );
    await server.start(0);
    expect(server.listening, true);
    expect(server.port, greaterThan(0));
  });

  tearDown(() async {
    await server.stop();
    server.dispose();
    for (final peer in peers) {
      await peer.close();
    }
    peers.clear();
    await machine.output.close();
  });

  test(
    'split/coalesced framing, metadata, actual baud and JSON validation',
    () async {
      final peer = await connect();
      final config = peer.frame('GCFG');
      peer.socket.add(config.sublist(0, 3));
      await peer.socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      peer.socket.add([...config.sublist(3), ...peer.frame('STAT')]);
      var reply = await peer.next();
      expect(reply.type, 'RCFG');
      expect(reply.requestId, '00000001');
      var metadata = jsonDecode(reply.payloadText) as Map<String, dynamic>;
      expect(metadata['baudRate'], 19200);
      expect(metadata['baudChange'], true);
      expect(metadata['firmwareUpload'], false);
      expect(metadata['firmwareSnapshotBanks'], false);
      expect((await peer.next()).type, 'RSTA');
      expect(machine.sent, isEmpty);

      machine.baud = 4800;
      reply = await peer.request('GCFG');
      metadata = jsonDecode(reply.payloadText) as Map<String, dynamic>;
      expect(metadata['baudRate'], 4800);
      for (final invalid in [
        'not json',
        '[]',
        '{"baudRate":"19200"}',
        '{"baudRate":115200}',
        '{"serialPort":7}',
        '{"other":1}',
      ]) {
        expect((await peer.request('SCFG', invalid)).type, 'ERRO');
      }
      expect((await peer.request('SCFG', '{}')).type, 'RCFG');
      expect((await peer.request('GCFG', 'extra')).type, 'ERRO');
      expect((await peer.request('READ', '000000extra')).type, 'ERRO');
      expect((await peer.request('BAUD', '38400')).type, 'ERRO');
      expect((await peer.request('FWRD', 'S')).type, 'ERRO');
      expect(machine.sent, isEmpty);
      expect(server.error, isNotNull);
      expect(changes, greaterThan(1));
    },
  );

  test('serial reads, writes, raw binary, checksum and page upload', () async {
    final peer = await connect();
    peer.socket.add([
      ...peer.frame('WRIT', '000010DEADBEEF'),
      ...peer.frame('READ', '000010'),
      ...peer.frame('LRED', '000000'),
      ...peer.frame('CSUM', '000010000004'),
    ]);
    expect((await peer.next()).type, 'WACK');
    final read = await peer.next();
    expect(read.type, 'RDAT');
    expect(read.payloadText.toUpperCase().startsWith('DEADBEEF'), true);
    final large = await peer.next();
    expect(large.type, 'LDAT');
    expect(large.payload.length, 256);
    expect(large.payload.sublist(16, 20), [0xde, 0xad, 0xbe, 0xef]);
    expect((await peer.next()).payloadText, '00000338');
    final page = List<int>.generate(256, (i) => 255 - i);
    peer.socket.add(
      EmbProtocol.encode('UPLD', 'ABCDEF01', [
        ...ascii.encode('0100'),
        ...page,
      ]),
    );
    expect((await peer.next()).type, 'UACK');
    expect(machine.memory.sublist(0x100, 0x200), page);
    expect(latin1.decode(machine.sent).startsWith('RF?W000010'), true);
  });

  test(
    'sessions and all supported baud changes require serial handshakes',
    () async {
      final peer = await connect();
      expect((await peer.request('SOPE')).type, 'SACK');
      expect(machine.sessionOpen, true);
      expect((await peer.request('SCLO')).type, 'SACK');
      expect(machine.sessionOpen, false);
      for (final rate in [115200, 57600, 19200]) {
        machine.baudClaimAck = rate == 57600;
        machine.repeatedBaudAnnouncements = rate == 115200 ? 3 : 0;
        expect((await peer.request('BAUD', '$rate')).type, 'BACK');
        expect(machine.baud, rate);
        final config = await peer.request('GCFG');
        expect(jsonDecode(config.payloadText)['baudRate'], rate);
      }
      final sent = latin1.decode(machine.sent);
      expect(sent, contains('TrMEJ02EBRF?'));
      expect(sent, contains('TrMEJ05EBRF?'));
      expect(sent, contains('TrMEJ11EBRF?'));
      machine.changeActualBaud = false;
      expect((await peer.request('BAUD', '115200')).type, 'ERRO');
      expect(
        jsonDecode((await peer.request('GCFG')).payloadText)['baudRate'],
        19200,
      );
      machine.changeActualBaud = true;
      machine.repeatedBaudAnnouncements = 1;
      machine.baudAnnouncement = 'BOX';
      expect((await peer.request('BAUD', '115200')).type, 'ERRO');
    },
  );

  test(
    'pause rejects immediately; pausing an active read cancels the waiter',
    () async {
      final peer = await connect();
      machine.running = false;
      expect((await peer.request('READ', '000000')).type, 'ERRO');
      expect(machine.sent, isEmpty);
      final status = jsonDecode((await peer.request('STAT')).payloadText);
      expect(status['connected'], false);
      expect(status['listening'], true);
      machine.running = true;
      expect((await peer.request('RSET')).type, 'RACK');
      machine.silent = true;
      peer.socket.add(peer.frame('READ', '000000'));
      await _until(() => machine.sent.last == 0x52);
      machine.running = false;
      final watch = Stopwatch()..start();
      expect((await peer.next()).type, 'ERRO');
      expect(watch.elapsedMilliseconds, lessThan(500));
      machine.running = true;
      machine.silent = false;
      expect((await peer.request('READ', '000000')).type, 'RDAT');
    },
  );

  test('powered-off receive callback returns a real error', () async {
    final peer = await connect();
    machine.poweredOff = true;
    expect((await peer.request('READ', '000000')).type, 'ERRO');
    expect(server.error, contains('powered off'));
    machine.poweredOff = false;
    expect((await peer.request('RSET')).type, 'RACK');
  });

  test(
    'SCI stream error cancels work without an unhandled stream error',
    () async {
      final peer = await connect();
      machine.silent = true;
      peer.socket.add(peer.frame('READ', '000000'));
      await _until(() => machine.sent.isNotEmpty);
      machine.output.addError(StateError('SCI disconnected'));
      await _until(() => server.client == null);
      expect(server.error, contains('SCI disconnected'));
      expect(server.listening, true);
      machine.silent = false;
      final replacement = await connect();
      expect((await replacement.request('RSET')).type, 'RACK');
    },
  );

  test(
    'one client, disconnect cancellation and no queued request leakage',
    () async {
      final first = await connect();
      await _until(() => server.client != null);
      final originalClient = server.client;
      final second = await connect();
      expect(await second.iterator.moveNext(), false);
      expect(server.client, originalClient);
      expect(server.error, contains('already connected'));
      machine.silent = true;
      first.socket.add([
        ...first.frame('READ', '000000'),
        ...first.frame('WRIT', '00001000'),
      ]);
      await _until(() => machine.sent.isNotEmpty);
      first.socket.destroy();
      final watch = Stopwatch()..start();
      await _until(() => server.client == null);
      expect(watch.elapsedMilliseconds, lessThan(500));
      final oldSent = machine.sent.length;
      machine.emit(ascii.encode('stale previous response'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(machine.sent.length, oldSent);
      machine.silent = false;
      final third = await connect();
      expect((await third.request('GCFG')).requestId, '00000001');
      expect((await third.request('READ', '000000')).type, 'RDAT');
      expect(machine.memory[16], 16);
    },
  );

  test(
    'stop/rebind cancels active request; bind failure is observable',
    () async {
      final peer = await connect();
      machine.silent = true;
      peer.socket.add(peer.frame('READ', '000000'));
      await _until(() => machine.sent.isNotEmpty);
      final port = server.port;
      await server.stop().timeout(const Duration(milliseconds: 500));
      expect(server.listening, false);
      expect(server.client, isNull);
      expect(server.error, isNull);
      machine.silent = false;
      await server.start(port);
      expect(server.listening, true);
      final replacement = await connect();
      expect((await replacement.request('RSET')).type, 'RACK');
      await server.stop();
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      try {
        await server.start(port);
        expect(server.listening, false);
        expect(server.error, contains('Cannot listen'));
      } finally {
        await blocker.close();
      }
      await server.start(port);
      expect(server.listening, true);
      expect(server.error, isNull);
    },
  );

  test(
    'malformed/oversized frames and request floods close the client',
    () async {
      final malformed = [
        'READnot-anid000000006000000',
        'read0000000100000000',
        'READ00000001ZZZZZZZZ',
        'READ0000000100010001',
      ];
      for (final header in malformed) {
        final peer = await connect();
        peer.socket.add(ascii.encode(header));
        expect(await peer.iterator.moveNext(), false);
        await _until(() => server.client == null);
        expect(server.error, contains('Invalid relay frame'));
      }
      final duplicate = await connect();
      duplicate.socket.add([
        ...EmbProtocol.encodeText('GCFG', '00000001', ''),
        ...EmbProtocol.encodeText('GCFG', '00000001', ''),
      ]);
      expect(await duplicate.iterator.moveNext(), false);
      await _until(() => server.client == null);
      expect(server.error, contains('duplicate'));
      final flood = await connect();
      flood.socket.add([for (var i = 0; i < 65; i++) ...flood.frame('GCFG')]);
      expect(await flood.iterator.moveNext(), false);
      await _until(() => server.client == null);
      expect(server.error, contains('queue limit'));
    },
  );

  test('stop and dispose cannot leave a pending start listening', () async {
    final reservation = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final port = reservation.port;
    await reservation.close();
    final starting = server.start(port);
    final stopping = server.stop();
    await Future.wait([starting, stopping]);
    expect(server.listening, false);
    final restarting = server.start(port);
    await Future<void>.delayed(Duration.zero);
    server.dispose();
    await restarting;
    await server.stop();
    expect(server.listening, false);
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await probe.close();
  });

  test('reader disposal immediately cancels a pending serial wait', () async {
    final bytes = StreamController<int>();
    final stack = EmbSerialStack(_SilentLink(bytes.stream), maxRetries: 0);
    final pending = stack.read('000000');
    final expectation = expectLater(
      pending,
      throwsA(isA<EmbMachineException>()),
    );
    await Future<void>.delayed(Duration.zero);
    await stack.dispose();
    await expectation.timeout(const Duration(milliseconds: 100));
    await bytes.close();
  });
}

class _SilentLink implements EmbLink {
  _SilentLink(this.received);
  @override
  final Stream<int> received;
  @override
  void write(List<int> data) {}
}
