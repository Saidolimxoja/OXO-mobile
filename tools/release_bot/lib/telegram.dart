import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

const _apiHost = 'api.telegram.org';
const _pollTimeoutSeconds = 50;
const _pollSlackSeconds = 15;
const _requestTimeout = Duration(seconds: 30);
const _uploadTimeout = Duration(minutes: 10);
const forbiddenCode = 403;

class TelegramException implements Exception {
  TelegramException(this.code, this.description);

  final int code;
  final String description;

  @override
  String toString() => 'Telegram error $code: $description';
}

class TelegramUpdate {
  TelegramUpdate({
    required this.updateId,
    required this.chatId,
    required this.chatType,
    required this.fromId,
    required this.text,
  });

  final int updateId;
  final int chatId;
  final String chatType;
  final int? fromId;
  final String? text;

  bool get isPrivateChat => chatType == 'private';
}

class TelegramClient {
  TelegramClient(this._token, {http.Client? client}) : _client = client ?? http.Client();

  final String _token;
  final http.Client _client;

  Uri _uri(String method) => Uri.https(_apiHost, '/bot$_token/$method');

  Future<List<TelegramUpdate>> getUpdates({required int offset}) async {
    final response = await _client.post(_uri('getUpdates'), body: {
      'offset': '$offset',
      'timeout': '$_pollTimeoutSeconds',
      'allowed_updates': jsonEncode(['message']),
    }).timeout(const Duration(seconds: _pollTimeoutSeconds + _pollSlackSeconds));

    final result = _unwrap(response) as List;
    return [
      for (final raw in result.cast<Map<String, dynamic>>())
        if (raw['message'] is Map<String, dynamic>) _parseUpdate(raw),
    ];
  }

  Future<void> sendMessage(Object chatId, String html) async {
    final response = await _client.post(_uri('sendMessage'), body: {
      'chat_id': '$chatId',
      'text': html,
      'parse_mode': 'HTML',
      'disable_web_page_preview': 'true',
    }).timeout(_requestTimeout);
    _unwrap(response);
  }

  /// Uploads [file] and returns its Telegram `file_id`, which re-sends it without uploading again.
  Future<String> sendDocument(Object chatId, File file) async {
    final request = http.MultipartRequest('POST', _uri('sendDocument'))
      ..fields['chat_id'] = '$chatId'
      ..files.add(await http.MultipartFile.fromPath('document', file.path, filename: p.basename(file.path)));

    final streamed = await _client.send(request).timeout(_uploadTimeout);
    final message = _unwrap(await http.Response.fromStream(streamed).timeout(_uploadTimeout)) as Map<String, dynamic>;
    return (message['document'] as Map<String, dynamic>)['file_id'] as String;
  }

  /// Sends an already uploaded file by its `file_id`.
  Future<void> sendDocumentById(Object chatId, String fileId) async {
    final response = await _client.post(_uri('sendDocument'), body: {
      'chat_id': '$chatId',
      'document': fileId,
    }).timeout(_requestTimeout);
    _unwrap(response);
  }

  TelegramUpdate _parseUpdate(Map<String, dynamic> raw) {
    final message = raw['message'] as Map<String, dynamic>;
    final chat = message['chat'] as Map<String, dynamic>;
    final from = message['from'] as Map<String, dynamic>?;

    return TelegramUpdate(
      updateId: raw['update_id'] as int,
      chatId: chat['id'] as int,
      chatType: chat['type'] as String,
      fromId: from?['id'] as int?,
      text: message['text'] as String?,
    );
  }

  Object? _unwrap(http.Response response) {
    final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (body['ok'] != true) {
      throw TelegramException(
        (body['error_code'] as int?) ?? response.statusCode,
        '${body['description']}',
      );
    }
    return body['result'];
  }
}
