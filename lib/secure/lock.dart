import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'external_screen.dart';
import 'vault.dart';

/// Shortest passcode allowed.
const minPasscodeLength = 6;

/// Asks for the passcode again whenever the app is left (another app, the
/// home screen, the screen turned off) while the secure area is open.
/// Work keeps going underneath: exports, reversing, encrypting.
class SecureLock with WidgetsBindingObserver {
  SecureLock._(this.vault);

  final SecureVault vault;

  /// The app's navigator, to put the lock screen on top of everything.
  static final navigatorKey = GlobalKey<NavigatorState>();

  static SecureLock? _current;
  bool _locked = false;

  /// Starts watching (when the secure area is unlocked).
  static void start(SecureVault vault) {
    if (_current != null) return;
    final lock = SecureLock._(vault);
    _current = lock;
    WidgetsBinding.instance.addObserver(lock);
  }

  /// Stops watching (when the secure area is left).
  static void stop() {
    final lock = _current;
    if (lock == null) return;
    WidgetsBinding.instance.removeObserver(lock);
    _current = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    if (_locked || ExternalScreen.showing) return;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    _locked = true;
    nav
        .push(
          PageRouteBuilder<void>(
            // Covers everything, but leaves the editor's video preview in
            // place (see KeepBehindRoute).
            opaque: false,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => _LockScreen(vault: vault),
          ),
        )
        .whenComplete(() => _locked = false);
  }
}

class _LockScreen extends StatelessWidget {
  const _LockScreen({required this.vault});

  final SecureVault vault;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: Scaffold(
      body: SafeArea(
        child: PasscodeForm(
          title: 'Locked',
          message:
              'Enter your passcode to carry on. Anything that was exporting '
              'or processing kept going.',
          action: 'Unlock',
          check: vault.checkPasscode,
          onDone: (_) => Navigator.of(context).pop(),
        ),
      ),
    ),
  );
}

/// A passcode entry: one field, or two (typed twice) when [confirm] is set.
/// [check] tells whether a passcode is accepted.
class PasscodeForm extends StatefulWidget {
  const PasscodeForm({
    super.key,
    required this.title,
    required this.message,
    required this.action,
    required this.onDone,
    this.check,
    this.confirm = false,
  });

  final String title;
  final String message;
  final String action;
  final Future<bool> Function(String passcode)? check;
  final bool confirm;
  final void Function(String passcode) onDone;

  @override
  State<PasscodeForm> createState() => _PasscodeFormState();
}

class _PasscodeFormState extends State<PasscodeForm> {
  final _first = TextEditingController();
  final _second = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final code = _first.text;
    if (code.length < minPasscodeLength) {
      setState(() => _error = 'Use at least $minPasscodeLength digits.');
      return;
    }
    if (widget.confirm && code != _second.text) {
      setState(() => _error = 'The two passcodes are different.');
      return;
    }
    final check = widget.check;
    if (check != null) {
      setState(() {
        _busy = true;
        _error = null;
      });
      bool ok;
      try {
        ok = await check(code);
      } catch (e) {
        ok = false;
        if (mounted) setState(() => _error = 'Could not check it: $e');
      }
      if (!mounted) return;
      setState(() => _busy = false);
      if (!ok) {
        setState(() => _error ??= 'Wrong passcode.');
        _first.clear();
        return;
      }
    }
    widget.onDone(code);
  }

  InputDecoration _decoration(String label) =>
      InputDecoration(labelText: label, border: const OutlineInputBorder());

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                Icons.lock_outline,
                size: 48,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(widget.message, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              TextField(
                controller: _first,
                autofocus: true,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: _decoration('Passcode'),
                onSubmitted: (_) => widget.confirm ? null : _submit(),
              ),
              if (widget.confirm) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _second,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: _decoration('Passcode again'),
                  onSubmitted: (_) => _submit(),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(widget.action),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
