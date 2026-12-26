import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/session_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/user_provider.dart';
import '../theme/trace_colors.dart';

class AccountSettingsScreen extends ConsumerStatefulWidget {
  const AccountSettingsScreen({super.key});

  @override
  ConsumerState<AccountSettingsScreen> createState() =>
      _AccountSettingsScreenState();
}

class _AccountSettingsScreenState extends ConsumerState<AccountSettingsScreen> {
  final TextEditingController _usernameController = TextEditingController();
  bool _controllerInitialized = false;
  bool _isSavingUsername = false;
  bool _isResetting = false;
  bool _checkingSession = true;
  bool _hasActiveOrRejoinSession = true;

  @override
  void initState() {
    super.initState();
    Future.microtask(_refreshSessionLock);
  }

  @override
  void dispose() {
    _usernameController.dispose();
    super.dispose();
  }

  Future<void> _refreshSessionLock() async {
    final sessionState = ref.read(sessionProvider);
    final locked = await SessionNotifier.hasActiveOrValidRejoinSession(
      sessionState,
    );
    if (!mounted) return;
    setState(() {
      _hasActiveOrRejoinSession = locked;
      _checkingSession = false;
    });
  }

  Future<void> _saveUsername(String currentUsername) async {
    final nextName = _usernameController.text.trim();
    if (nextName.isEmpty) {
      _showSnack('Username cannot be empty.');
      return;
    }
    if (nextName == currentUsername) {
      _showSnack('Username is already "$currentUsername".');
      return;
    }
    setState(() => _isSavingUsername = true);
    try {
      await ref.read(userProvider.notifier).claimIdentity(nextName);
      if (mounted) _showSnack('Username updated.');
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().contains('USERNAME_TAKEN')
          ? 'That username is already taken.'
          : 'Could not update username. Please try again.';
      _showSnack(msg, isError: true);
    } finally {
      if (mounted) setState(() => _isSavingUsername = false);
    }
  }

  Future<void> _confirmAndResetIdentity() async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Reset Identity?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: const Text(
          'This removes your Trace identity from this device and deletes the '
          'server record. You will need to pick a new username.',
          style: TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Color(0xFF7A9BC0)),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Reset Identity',
              style: TextStyle(
                color: TraceColors.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() => _isResetting = true);
    try {
      await ref.read(userProvider.notifier).resetIdentity();
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil('/identity', (_) => false);
    } catch (e) {
      if (!mounted) return;
      _showSnack(
        e.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isResetting = false);
    }
  }

  Future<void> _confirmAndDiscardSavedSession() async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Discard saved session?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
        ),
        content: const Text(
          'This removes the saved rejoin session from this device so you can '
          'edit your username or reset your identity.',
          style: TextStyle(color: Color(0xFF7A9BC0), fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Color(0xFF7A9BC0)),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Discard',
              style: TextStyle(
                color: TraceColors.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await SessionNotifier.discardSavedSession();
    await _refreshSessionLock();
    if (mounted) _showSnack('Saved session discarded.');
  }

  void _showSnack(String message, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(color: isError ? Colors.redAccent : Colors.white),
        ),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(userProvider).valueOrNull;
    final settings = ref.watch(settingsProvider);

    ref.listen<SessionState>(sessionProvider, (_, _) {
      _refreshSessionLock();
    });

    if (user != null && !_controllerInitialized) {
      _usernameController.text = user.username;
      _controllerInitialized = true;
    }

    final sessionState = ref.watch(sessionProvider);
    final isActivelyInSession = sessionState.status == SessionStatus.waiting ||
        sessionState.status == SessionStatus.tracking ||
        sessionState.status == SessionStatus.loading ||
        sessionState.status == SessionStatus.disconnected;
    final canDiscardSavedSession =
        !_checkingSession && _hasActiveOrRejoinSession && !isActivelyInSession;

    final identityLocked =
        _checkingSession || _hasActiveOrRejoinSession || _isResetting;

    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        elevation: 0,
        title: const Text(
          'Account & Settings',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionCard(
                title: 'Identity',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (user != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          'Trace ID: ${user.traceId}',
                          style: const TextStyle(
                            color: Color(0xFF7A9BC0),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    TextField(
                      controller: _usernameController,
                      enabled: !identityLocked && !_isSavingUsername,
                      maxLength: 100,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'Username',
                        labelStyle: const TextStyle(color: Color(0xFF7A9BC0)),
                        counterText: '',
                        filled: true,
                        fillColor: const Color(0xFF0F172A),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Color(0xFF1E3A5F),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: (identityLocked ||
                              _isSavingUsername ||
                              user == null)
                          ? null
                          : () => _saveUsername(user.username),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: TraceColors.neonTeal,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: _isSavingUsername
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.black,
                              ),
                            )
                          : const Text(
                              'Save Username',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                    if (_hasActiveOrRejoinSession && !_checkingSession)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Finish or leave your active session to change username or reset identity.',
                              style: TextStyle(
                                color: Color(0xFFFFC857),
                                fontSize: 12,
                              ),
                            ),
                            if (canDiscardSavedSession) ...[
                              const SizedBox(height: 8),
                              TextButton.icon(
                                onPressed: _confirmAndDiscardSavedSession,
                                style: TextButton.styleFrom(
                                  foregroundColor: TraceColors.accent,
                                  padding: EdgeInsets.zero,
                                ),
                                icon: const Icon(
                                  Icons.link_off_rounded,
                                  size: 16,
                                ),
                                label: const Text('Discard saved session'),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _sectionCard(
                title: 'Preferences',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Default map theme',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<MapThemePreference>(
                      segments: const [
                        ButtonSegment(
                          value: MapThemePreference.light,
                          label: Text('Light'),
                        ),
                        ButtonSegment(
                          value: MapThemePreference.dark,
                          label: Text('Dark'),
                        ),
                        ButtonSegment(
                          value: MapThemePreference.system,
                          label: Text('System'),
                        ),
                      ],
                      selected: {settings.mapThemePreference},
                      onSelectionChanged: (sel) => ref
                          .read(settingsProvider.notifier)
                          .setMapThemePreference(sel.first),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'How are you travelling?',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<TravelMode>(
                      segments: const [
                        ButtonSegment(
                          value: TravelMode.walking,
                          icon: Icon(Icons.directions_walk, size: 18),
                          label: Text('Walking'),
                        ),
                        ButtonSegment(
                          value: TravelMode.driving,
                          icon: Icon(Icons.directions_car, size: 18),
                          label: Text('Driving'),
                        ),
                      ],
                      selected: {settings.defaultTravelMode},
                      onSelectionChanged: (sel) => ref
                          .read(settingsProvider.notifier)
                          .setDefaultTravelMode(sel.first),
                    ),
                    const SizedBox(height: 16),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: TraceColors.neonTeal,
                      title: const Text(
                        'Low-battery GPS throttling',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: const Text(
                        'Slows foreground Android GPS updates from 1s to 5s at or below 15% battery.',
                        style: TextStyle(
                          color: Color(0xFF7A9BC0),
                          fontSize: 12,
                        ),
                      ),
                      value: settings.batteryAwarePolling,
                      onChanged: (val) => ref
                          .read(settingsProvider.notifier)
                          .setBatteryAwarePolling(val),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: identityLocked ? null : _confirmAndResetIdentity,
                icon: _isResetting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: TraceColors.accent,
                        ),
                      )
                    : const Icon(Icons.delete_forever_rounded),
                label: const Text('Reset Identity'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: TraceColors.accent,
                  side: BorderSide(
                    color: identityLocked
                        ? Colors.white24
                        : TraceColors.accent.withValues(alpha: 0.7),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionCard({required String title, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E3A5F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Color(0xFF7A9BC0),
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}
