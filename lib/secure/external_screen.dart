/// Counts the app's own trips to other screens (the phone's photo picker,
/// file picker, "delete these files?" question), so leaving the app for
/// them doesn't lock a secure project.
class ExternalScreen {
  ExternalScreen._();

  static int _open = 0;

  /// True while one of the app's own pickers or questions is showing.
  static bool get showing => _open > 0;

  /// Runs [work] (which shows another screen) with locking held off.
  static Future<T> run<T>(Future<T> Function() work) async {
    _open++;
    try {
      return await work();
    } finally {
      // Coming back reports "resumed" a moment after the answer arrives.
      Future<void>.delayed(const Duration(seconds: 1), () => _open--);
    }
  }
}
