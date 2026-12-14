/// Cinemana's health according to Shabakaty's public status page.
///
/// The values mirror Statuspage's component statuses, from best to worst.
enum ServiceHealth {
  operational,
  degradedPerformance,
  underMaintenance,
  partialOutage,
  majorOutage,

  /// The status page couldn't be read, or doesn't list Cinemana. Says nothing
  /// about the connection: the page can be slow while the internet works.
  unknown,

  /// The status page couldn't be read, and its name couldn't even be looked
  /// up: nothing gets through.
  noInternet;

  /// Whether the UI should say the problem is on Cinemana's side.
  bool get isDown =>
      this == partialOutage || this == majorOutage || this == underMaintenance;
}
