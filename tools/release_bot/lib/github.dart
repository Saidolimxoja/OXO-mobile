import 'dart:convert';

import 'package:http/http.dart' as http;

const _apiHost = 'api.github.com';
const _apiVersion = '2022-11-28';
const _requestTimeout = Duration(seconds: 30);
const _pageSize = 100;
const _recentPullsPageSize = 30;

class GithubException implements Exception {
  GithubException(this.statusCode, this.path);

  final int statusCode;
  final String path;

  bool get isNoAccess => statusCode == 403 || statusCode == 404;

  @override
  String toString() => 'GitHub $path failed with HTTP $statusCode';
}

class PullRequest {
  PullRequest({
    required this.number,
    required this.title,
    required this.body,
    required this.headRef,
    required this.htmlUrl,
    required this.mergedAt,
  });

  final int number;
  final String title;
  final String? body;
  final String headRef;
  final String htmlUrl;
  final DateTime? mergedAt;

  factory PullRequest.fromJson(Map<String, dynamic> json) => PullRequest(
        number: json['number'] as int,
        title: json['title'] as String,
        body: json['body'] as String?,
        headRef: (json['head'] as Map<String, dynamic>)['ref'] as String,
        htmlUrl: json['html_url'] as String,
        mergedAt: json['merged_at'] == null ? null : DateTime.parse(json['merged_at'] as String),
      );
}

class GithubClient {
  GithubClient({required this.token, required this.owner, http.Client? client})
      : _client = client ?? http.Client();

  final String token;
  final String owner;
  final http.Client _client;

  Future<Object?> _get(String path, [Map<String, String>? query]) async {
    final response = await _client.get(
      Uri.https(_apiHost, path, query),
      headers: {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': _apiVersion,
      },
    ).timeout(_requestTimeout);

    if (response.statusCode != 200) throw GithubException(response.statusCode, path);
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  /// Commit messages in `base...head`, all pages.
  Future<List<String>> compareCommitMessages(String repo, String base, String head) async {
    final messages = <String>[];
    for (var page = 1;; page++) {
      final json = await _get('/repos/$owner/$repo/compare/$base...$head', {
        'per_page': '$_pageSize',
        'page': '$page',
      }) as Map<String, dynamic>;

      final commits = (json['commits'] as List).cast<Map<String, dynamic>>();
      messages.addAll(commits.map((c) => (c['commit'] as Map<String, dynamic>)['message'] as String));
      if (commits.length < _pageSize) return messages;
    }
  }

  Future<PullRequest> getPull(String repo, int number) async =>
      PullRequest.fromJson(await _get('/repos/$owner/$repo/pulls/$number') as Map<String, dynamic>);

  /// Paths of the files a PR changes, all pages.
  Future<List<String>> pullFiles(String repo, int number) async {
    final paths = <String>[];
    for (var page = 1;; page++) {
      final json = await _get('/repos/$owner/$repo/pulls/$number/files', {
        'per_page': '$_pageSize',
        'page': '$page',
      }) as List;

      final files = json.cast<Map<String, dynamic>>();
      paths.addAll(files.map((f) => f['filename'] as String));
      if (files.length < _pageSize) return paths;
    }
  }

  /// Recently updated closed PRs into [base]; callers filter by `mergedAt`.
  Future<List<PullRequest>> recentClosedPulls(String repo, String base) async {
    final json = await _get('/repos/$owner/$repo/pulls', {
      'state': 'closed',
      'base': base,
      'sort': 'updated',
      'direction': 'desc',
      'per_page': '$_recentPullsPageSize',
    }) as List;
    return json.cast<Map<String, dynamic>>().map(PullRequest.fromJson).toList();
  }
}
