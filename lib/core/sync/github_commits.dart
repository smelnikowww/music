import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'git_client.dart';
import 'git_models.dart';

class GitHubRepoSlug {
  const GitHubRepoSlug(this.owner, this.name);

  final String owner;
  final String name;

  static GitHubRepoSlug? tryParse(String remoteUrl) {
    final trimmed = remoteUrl.trim();
    if (trimmed.isEmpty) return null;
    String path;
    final scp = RegExp(
      r'^(?:[^@/\s]+@)?github\.com:(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (scp != null) {
      path = scp.group(1)!;
    } else {
      final uri = Uri.tryParse(trimmed);
      if (uri == null ||
          (uri.scheme != 'https' &&
              uri.scheme != 'http' &&
              uri.scheme != 'ssh') ||
          uri.host.toLowerCase() != 'github.com') {
        return null;
      }
      path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('.git')) {
      path = path.substring(0, path.length - 4);
    }
    final parts = path.split('/');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      return null;
    }
    return GitHubRepoSlug(parts[0], parts[1]);
  }
}

Future<List<GitCommit>> fetchGitHubCommits({
  required String owner,
  required String repo,
  required String branch,
  String? token,
  int limit = 50,
  GitProgressCallback? onProgress,
  HttpClient? httpClient,
}) async {
  final safeLimit = limit.clamp(1, 100);
  final client = httpClient ?? HttpClient();
  final ownsClient = httpClient == null;
  try {
    onProgress?.call(
      const GitProgress(stage: 'Получение истории коммитов из GitHub…'),
    );
    final uri = Uri.https('api.github.com', '/repos/$owner/$repo/commits', {
      'sha': branch,
      'per_page': '$safeLimit',
    });
    final request = await client
        .getUrl(uri)
        .timeout(const Duration(seconds: 30));
    request.headers.set(HttpHeaders.userAgentHeader, 'MusicApp');
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github+json',
    );
    request.headers.set('X-GitHub-Api-Version', '2022-11-28');
    if (token != null && token.trim().isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${token.trim()}',
      );
    }
    final response = await request.close().timeout(const Duration(seconds: 30));
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw GitException(
        GitErrorCode.authFailed,
        'Не удалось авторизоваться в GitHub при загрузке истории коммитов.',
        stderr: 'HTTP ${response.statusCode}',
      );
    }
    if (response.statusCode == 404) {
      throw GitException(
        GitErrorCode.branchMissing,
        'Репозиторий или ветка $branch не найдены в GitHub.',
        stderr: 'HTTP 404',
      );
    }
    if (response.statusCode != 200) {
      throw GitException(
        GitErrorCode.network,
        'GitHub вернул ошибку ${response.statusCode} при загрузке истории коммитов.',
        stderr: body.length > 500 ? body.substring(0, 500) : body,
      );
    }
    return parseGitHubCommitList(jsonDecode(body), limit: safeLimit);
  } on GitException {
    rethrow;
  } on TimeoutException {
    throw const GitException(
      GitErrorCode.network,
      'Не удалось получить историю коммитов из GitHub: превышено время ожидания.',
    );
  } on SocketException catch (error) {
    throw GitException(
      GitErrorCode.network,
      'Не удалось подключиться к GitHub для загрузки истории коммитов.',
      stderr: error.toString(),
    );
  } on HttpException catch (error) {
    throw GitException(
      GitErrorCode.network,
      'Ошибка сети при загрузке истории коммитов из GitHub.',
      stderr: error.toString(),
    );
  } finally {
    if (ownsClient) client.close(force: true);
  }
}

List<GitCommit> parseGitHubCommitList(dynamic decoded, {int limit = 50}) {
  if (decoded is! List) {
    throw const GitException(
      GitErrorCode.commandFailed,
      'Не удалось разобрать историю коммитов GitHub.',
    );
  }
  final safeLimit = limit.clamp(1, 100);
  final commits = <GitCommit>[];
  for (final raw in decoded) {
    if (raw is! Map) continue;
    final sha = raw['sha']?.toString() ?? '';
    final commit = raw['commit'];
    if (sha.isEmpty || commit is! Map) continue;
    final author = commit['author'];
    final authorName = author is Map ? (author['name']?.toString() ?? '') : '';
    final dateRaw = author is Map ? author['date']?.toString() : null;
    final date = dateRaw == null ? null : DateTime.tryParse(dateRaw);
    if (date == null) continue;
    final message = commit['message']?.toString() ?? '';
    final subject = message.split(RegExp(r'\r?\n')).first.trim();
    commits.add(
      GitCommit(
        sha: sha,
        shortSha: sha.length > 7 ? sha.substring(0, 7) : sha,
        author: authorName,
        date: date.toUtc(),
        subject: subject,
      ),
    );
    if (commits.length >= safeLimit) break;
  }
  return commits;
}
