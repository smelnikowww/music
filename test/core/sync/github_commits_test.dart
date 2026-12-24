import 'package:flutter_test/flutter_test.dart';
import 'package:music/core/sync/git_client.dart';
import 'package:music/core/sync/github_commits.dart';

void main() {
  test('GitHubRepoSlug parses SSH, HTTPS and SSH URL forms', () {
    expect(
      GitHubRepoSlug.tryParse('git@github.com:smelnikowww/music.git')?.owner,
      'smelnikowww',
    );
    expect(
      GitHubRepoSlug.tryParse('git@github.com:smelnikowww/music.git')?.name,
      'music',
    );
    expect(
      GitHubRepoSlug.tryParse('https://github.com/user/repo.git')?.name,
      'repo',
    );
    expect(
      GitHubRepoSlug.tryParse('ssh://git@github.com/user/repo/')?.owner,
      'user',
    );
    expect(GitHubRepoSlug.tryParse('https://gitlab.com/user/repo.git'), isNull);
    expect(GitHubRepoSlug.tryParse('https://github.com/only-owner'), isNull);
    expect(GitHubRepoSlug.tryParse(''), isNull);
  });

  test(
    'parseGitHubCommitList parses newest-first commits and skips bad rows',
    () {
      final commits = parseGitHubCommitList([
        {
          'sha': 'abcdef1234567890',
          'commit': {
            'message': 'Add music\n\nLong body',
            'author': {'name': 'Alice', 'date': '2026-12-20T12:30:45Z'},
          },
        },
        {'sha': 'broken'},
        {
          'sha': '0123456789abcdef',
          'commit': {
            'message': 'Previous commit',
            'author': {'name': 'Bob', 'date': '2026-12-19T08:05:04Z'},
          },
        },
      ]);
      expect(commits, hasLength(2));
      expect(commits.first.shortSha, 'abcdef1');
      expect(commits.first.subject, 'Add music');
      expect(commits.first.author, 'Alice');
      expect(commits.first.date.isUtc, isTrue);
      expect(commits.last.subject, 'Previous commit');
      expect(parseGitHubCommitList([], limit: 1), isEmpty);
      expect(parseGitHubCommitList([].sublist(0), limit: 1), isEmpty);
      expect(
        () => parseGitHubCommitList({'message': 'not a list'}),
        throwsA(isA<GitException>()),
      );
    },
  );
}
