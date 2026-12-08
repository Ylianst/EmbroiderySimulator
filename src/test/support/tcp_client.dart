import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

class TcpTestClient {
  TcpTestClient(this.socket) {
    socket.listen(
      (bytes) {
        _buffer.addAll(bytes);
        while (_buffer.length >= 20) {
          final length = int.parse(
            ascii.decode(_buffer.sublist(12, 20)),
            radix: 16,
          );
          if (_buffer.length < 20 + length) return;
          final header = ascii.decode(_buffer.sublist(0, 20));
          _messages.add((
            type: header.substring(0, 4),
            id: header.substring(4, 12),
            data: _buffer.sublist(20, 20 + length),
          ));
          _buffer.removeRange(0, 20 + length);
        }
      },
      onError: _messages.addError,
      onDone: _messages.close,
    );
    _responses = StreamIterator(_messages.stream);
  }

  final Socket socket;
  final List<int> _buffer = [];
  final _messages =
      StreamController<({String type, String id, List<int> data})>();
  late final StreamIterator<({String type, String id, List<int> data})>
  _responses;
  int _id = 0;

  Future<({String type, String id, List<int> data})> request(
    String type, [
    String payload = '',
  ]) async {
    final id = (++_id).toRadixString(16).padLeft(8, '0');
    final length = payload.length.toRadixString(16).padLeft(8, '0');
    socket.add(ascii.encode('$type$id$length$payload'));
    expect(
      await _responses.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
      reason: 'Connection closed waiting for $type',
    );
    final response = _responses.current;
    expect(response.id, id);
    return response;
  }

  Future<void> dispose() async {
    socket.destroy();
    await _responses.cancel();
  }
}
