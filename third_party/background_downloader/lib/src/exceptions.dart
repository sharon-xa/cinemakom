import 'dart:convert';
import 'dart:io' show Platform;

const _exceptions = {
  'TaskException': TaskException.new,
  'TaskFileSystemException': TaskFileSystemException.new,
  'TaskUrlException': TaskUrlException.new,
  'TaskConnectionException': TaskConnectionException.new,
  'TaskResumeException': TaskResumeException.new,
  'TaskHttpException': TaskHttpException.new,
};

/// Contains Exception information associated with a failed [Task]
///
/// The [exceptionType] categorizes and describes the exception
/// The [description] is typically taken from the platform-generated
/// exception message, or from the plugin. The localization is undefined
/// For the [TaskHttpException], the [httpResponseCode] is only valid if >0
/// and may offer details about the nature of the error
base class TaskException(final String description) implements Exception {
  String get exceptionType => 'TaskException';

  /// Create object from [json]
  factory TaskException.fromJson(Map<String, dynamic> json) {
    final typeString = json['type'] as String? ?? 'TaskException';
    final exceptionType = _exceptions[typeString];
    final description = json['description'] as String? ?? '';
    if (exceptionType != null) {
      final httpResponseCode =
          (json['httpResponseCode'] as num?)?.toInt() ?? -1;
      return typeString != 'TaskHttpException'
          ? exceptionType(description)
          : exceptionType(description, httpResponseCode);
    }
    return TaskException('Unknown');
  }

  /// Create object from String description of the type, and parameters
  factory TaskException.fromTypeString(
    String typeString,
    String description, [
    int httpResponseCode = -1,
  ]) {
    final exceptionType = _exceptions[typeString] ?? TaskException.new;
    return typeString != 'TaskHttpException'
        ? exceptionType(description)
        : exceptionType(description, httpResponseCode);
  }

  /// Return JSON Map representing object
  Map<String, dynamic> toJson() => {
    'type': exceptionType,
    'description': description,
  };

  /// Return JSON String representing object
  String toJsonString() => jsonEncode(toJson());

  @override
  String toString() => '$exceptionType: $description';
}

/// Exception related to the filesystem, e.g. insufficient space
/// or file not found
final class TaskFileSystemException(super.description) extends TaskException {
  @override
  String get exceptionType => 'TaskFileSystemException';
}

/// Exception related to the url, eg malformed
final class TaskUrlException(super.description) extends TaskException {
  @override
  String get exceptionType => 'TaskUrlException';
}

/// Exception related to the connection, e.g. socket exception
/// or request timeout
final class TaskConnectionException(super.description) extends TaskException {
  @override
  String get exceptionType => 'TaskConnectionException';
}

/// Exception related to an attempt to resume a task, e.g.
/// the temp filename no longer exists, or eTag has changed
final class TaskResumeException(super.description) extends TaskException {
  @override
  String get exceptionType => 'TaskResumeException';
}

/// Exception related to the HTTP response, e.g. a 403
/// response code
final class TaskHttpException(super.description, final int httpResponseCode)
    extends TaskException {
  @override
  String get exceptionType => 'TaskHttpException';

  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    'httpResponseCode': httpResponseCode,
  };

  @override
  String toString() =>
      '$exceptionType, response code $httpResponseCode: $description';
}

/// Cinemakom: whether [exception] is an HTTP answer a retry can't change: a
/// 4xx but 408 (timeout) and 429 (too many requests), or a 503 (a CDN node
/// that is down for this file). Such a failure ends a task's retries at
/// once, so the app can act on it: a fresh URL, another node, or starting
/// over (docs/DOWNLOADS.md §13, F1). Retrying them only waited (up to 17
/// minutes with 10 retries) for the same answer.
///
/// A full disk too (patch AL, docs/DOWNLOADS.md §13.56): only the user can
/// make room.
bool retryCantChange(TaskException? exception) {
  if (diskIsFull(exception)) return true;
  if (exception is! TaskHttpException) return false;
  final code = exception.httpResponseCode;
  return (code >= 400 && code < 500 && code != 408 && code != 429) ||
      code == 503;
}

/// Cinemakom (patch AL): whether [exception] is a write refused by a full
/// disk: by the error's number, as Windows says it in its own language
/// (ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL; elsewhere ENOSPC).
bool diskIsFull(TaskException? exception) =>
    exception is TaskFileSystemException &&
    !exception.description.contains('SocketException') &&
    RegExp(Platform.isWindows ? r'errno = (39|112)\b' : r'errno = 28\b')
        .hasMatch(exception.description);
