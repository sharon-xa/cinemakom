/// What went wrong with an API call, in a form the UI can map to a message.
enum ApiErrorKind {
  /// No connection, DNS failure, TLS error, connection reset.
  network,

  /// Connect, send or receive took longer than [ApiClient.timeout].
  timeout,

  /// The server answered with a non-2xx status.
  http,

  /// The body could not be decoded as JSON.
  invalidResponse,

  /// The request was cancelled by the caller.
  cancelled,

  /// Not sent, or cut short: the device has no network (`Reachability`).
  offline,

  /// Not sent, or cut short: Cinemana can't be reached on this network.
  unreachable;

  /// No answer came from Cinemana: trying again later can help by itself.
  bool get isConnection =>
      this == network ||
      this == timeout ||
      this == offline ||
      this == unreachable;
}

class ApiException implements Exception {
  const ApiException(
    this.kind, {
    this.statusCode,
    this.message,
    this.path,
    this.connecting = false,
  });

  final ApiErrorKind kind;
  final int? statusCode;

  /// The server's `{msg}` text when it sent one, otherwise a short description.
  final String? message;

  /// The endpoint path, for logs.
  final String? path;

  /// A [ApiErrorKind.timeout] before the server was even connected to.
  final bool connecting;

  bool get isConnection => kind.isConnection;

  /// The server answered that it has no such title (docs/API.md §2): asking
  /// again can't help.
  bool get isNoRecord => kind == ApiErrorKind.http && statusCode == 400;

  @override
  String toString() {
    final status = statusCode == null ? '' : ' $statusCode';
    return 'ApiException(${kind.name}$status, $path): ${message ?? ''}';
  }
}
