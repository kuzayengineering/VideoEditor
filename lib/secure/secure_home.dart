import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_services.dart';
import '../data/project_store.dart';
import '../model/project.dart';
import '../ui/editor_screen.dart';
import 'library_screen.dart';
import 'lock.dart';
import 'secure_import.dart';
import 'vault.dart';

/// Saves a secure project into the vault (encrypted) instead of the normal
/// project folder.
class SecureProjectStore extends ProjectStore {
  SecureProjectStore(this.vault) : super(Directory(vault.workRoot));

  final SecureVault vault;

  @override
  Future<void> save(Project project) => vault.saveProject(project);

  @override
  Future<Project?> load(String id) => vault.loadProject(id);

  @override
  Future<List<ProjectSummary>> list() async => const [];

  @override
  Future<void> delete(String id) => vault.deleteProject(id);
}

/// The secure area: passcode first (set it up the first time), then the
/// secure projects and the secure library. Leaving it locks it again.
class SecureHomeScreen extends StatefulWidget {
  const SecureHomeScreen({super.key, required this.vault});

  final SecureVault vault;

  @override
  State<SecureHomeScreen> createState() => _SecureHomeScreenState();
}

class _SecureHomeScreenState extends State<SecureHomeScreen> {
  SecureVault get vault => widget.vault;
  late bool _setUp = vault.isSetUp;
  bool _open = false;

  @override
  void dispose() {
    SecureLock.stop();
    vault.lock();
    unawaited(vault.crypto.secureWindow(false));
    super.dispose();
  }

  Future<void> _unlocked() async {
    SecureLock.start(vault);
    await vault.crypto.secureWindow(true);
    if (!mounted) return;
    setState(() {
      _setUp = true;
      _open = true;
    });
    // A secure project still open when the app last stopped: tidy it.
    final engine = AppServices.of(context).engine;
    try {
      await withProgress(
        context,
        'Tidying up…',
        (_) => vault.tidyLeftovers(engine),
      );
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _create(String passcode) async {
    try {
      await withProgress(context, 'Setting up…', (_) => vault.setUp(passcode));
      await _unlocked();
    } catch (e) {
      if (mounted) showSecureError(context, 'Could not set it up', e);
    }
  }

  Future<void> _newProject() async {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name = await askName(
      context,
      'New secure project',
      'Secure ${now.year}-${two(now.month)}-${two(now.day)}',
    );
    if (name == null || !mounted) return;
    final project = Project.empty(
      id: 's${now.microsecondsSinceEpoch}',
      name: name,
    );
    await vault.saveProject(project);
    if (mounted) await _openProject(project.id);
  }

  Future<void> _openProject(String id) async {
    final services = AppServices.of(context);
    final engine = services.engine;
    Project? project;
    try {
      project = await withProgress(context, 'Opening…', (say) async {
        final p = await vault.loadProject(id);
        if (p == null) throw Exception('The project could not be read.');
        try {
          await vault.openProject(p, onStatus: say);
        } catch (_) {
          // Don't leave half of it readable.
          try {
            await vault.closeProject(p, engine);
          } catch (_) {}
          rethrow;
        }
        return p;
      });
    } catch (e) {
      if (mounted) showSecureError(context, 'Could not open it', e);
      return;
    }
    if (!mounted) return;
    final closed = await Navigator.of(context).push<Project>(
      MaterialPageRoute(
        builder: (_) => AppScope(
          services: AppServices(
            engine: engine,
            store: SecureProjectStore(vault),
          ),
          child: EditorScreen(project: project!),
        ),
      ),
    );
    if (!mounted) return;
    final last = closed ?? await vault.loadProject(id) ?? project!;
    if (!mounted) return;
    try {
      await withProgress(
        context,
        'Encrypting and tidying up…',
        (say) => vault.closeProject(last, engine, onStatus: say),
      );
    } catch (e) {
      if (mounted) showSecureError(context, 'Could not tidy up', e);
    }
    if (mounted) setState(() {});
  }

  Future<void> _projectMenu(SecureProjectInfo p) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final name = await askName(context, 'Rename', p.name);
      if (name != null) await vault.renameProject(p.id, name);
    } else if (action == 'delete') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete "${p.name}"?'),
          content: const Text(
            'The project and its own files (voice-overs, reversed copies) '
            'are deleted for good. Videos in the secure library stay.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (yes == true) await vault.deleteProject(p.id);
    }
    if (mounted) setState(() {});
  }

  Future<void> _changePasscode() async {
    String? old;
    final done = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Change passcode')),
          body: StatefulBuilder(
            builder: (context, setInner) => old == null
                ? PasscodeForm(
                    key: const ValueKey('old'),
                    title: 'Current passcode',
                    message: 'Enter the passcode you use now.',
                    action: 'Next',
                    check: vault.checkPasscode,
                    onDone: (code) => setInner(() => old = code),
                  )
                : PasscodeForm(
                    key: const ValueKey('new'),
                    title: 'New passcode',
                    message: 'At least $minPasscodeLength digits, typed twice.',
                    action: 'Change',
                    confirm: true,
                    onDone: (code) async {
                      final ok = await vault.changePasscode(old!, code);
                      if (context.mounted) Navigator.pop(context, ok);
                    },
                  ),
          ),
        ),
      ),
    );
    if (done == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Passcode changed.')));
    }
  }

  static String _when(int ms) {
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)}';
  }

  @override
  Widget build(BuildContext context) {
    if (!_setUp) {
      return Scaffold(
        appBar: AppBar(title: const Text('Secure projects')),
        body: PasscodeForm(
          title: 'Choose a passcode',
          message:
              'Secure projects and their videos are kept encrypted inside '
              'the app, and open only with this passcode.\n\n'
              'Write it down somewhere safe: if it is forgotten, nobody '
              'can get them back, not even with a new version of the app.',
          action: 'Set passcode',
          confirm: true,
          onDone: _create,
        ),
      );
    }
    if (!_open) {
      return Scaffold(
        appBar: AppBar(title: const Text('Secure projects')),
        body: PasscodeForm(
          title: 'Secure projects',
          message: 'Enter your passcode.',
          action: 'Unlock',
          check: vault.unlock,
          onDone: (_) => _unlocked(),
        ),
      );
    }
    final projects = vault.projects;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Secure projects'),
        actions: [
          IconButton(
            tooltip: 'Lock',
            icon: const Icon(Icons.lock_outline),
            onPressed: () => Navigator.pop(context),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'passcode') _changePasscode();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'passcode', child: Text('Change passcode')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newProject,
        icon: const Icon(Icons.add),
        label: const Text('New secure project'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 88),
        children: [
          Card(
            margin: const EdgeInsets.all(12),
            child: ListTile(
              leading: const Icon(Icons.enhanced_encryption_outlined),
              title: const Text('Secure library'),
              subtitle: Text(
                '${vault.items.length} encrypted videos and sounds',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => SecureLibraryScreen(
                      vault: vault,
                      engine: AppServices.of(context).engine,
                    ),
                  ),
                );
                if (mounted) setState(() {});
              },
            ),
          ),
          if (projects.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No secure projects yet. Videos you add to one are encrypted '
                'into the secure library; the project needs the passcode to '
                'open, and locks whenever you leave the app.',
                textAlign: TextAlign.center,
              ),
            ),
          for (final p in projects)
            ListTile(
              leading: const Icon(Icons.movie_edit),
              title: Text(p.name),
              subtitle: Text(
                '${p.items.length} ${p.items.length == 1 ? 'video' : 'videos'}'
                ' · ${_when(p.modifiedMs)}',
              ),
              trailing: IconButton(
                icon: const Icon(Icons.more_vert),
                onPressed: () => _projectMenu(p),
              ),
              onTap: () => _openProject(p.id),
            ),
        ],
      ),
    );
  }
}
