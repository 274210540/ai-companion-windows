import 'package:material_ui/material_ui.dart';

import 'account_pill.dart';
import 'profiles.dart';
import 'store.dart' show Store;
import 'theme.dart';

/// Each account owns a fresh navigator, including dialogs and in-flight work.
class ProfileHost extends StatefulWidget {
  const ProfileHost({super.key, required this.manager, required this.builder});
  final ProfileManager manager;
  final Widget Function(Store) builder;
  static ProfileManager? of(BuildContext context) =>
      context.findAncestorWidgetOfExactType<ProfileHost>()?.manager;
  @override
  State<ProfileHost> createState() => _ProfileHostState();
}

class _ProfileHostState extends State<ProfileHost> {
  String? error;
  @override
  void initState() {
    super.initState();
    widget.manager.detached = () => WidgetsBinding.instance.endOfFrame;
  }

  @override
  void dispose() {
    widget.manager.detached = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final manager = widget.manager;
    return ListenableBuilder(
      listenable: manager,
      builder: (_, _) {
        final store = manager.store;
        if (store != null) {
          return KeyedSubtree(
            key: ValueKey(manager.epoch),
            child: widget.builder(store),
          );
        }
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: companionTheme(),
          home: Scaffold(
            body: Center(
              child: manager.transitioning
                  ? const CircularProgressIndicator()
                  : ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 390,
                        maxHeight: 500,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(24),
                        children: [
                          const Icon(Icons.lock_outline, size: 32),
                          const SizedBox(height: 12),
                          const Text(
                            '选择本地账户',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 20),
                          ),
                          if (error != null)
                            Text(error!, textAlign: TextAlign.center),
                          const SizedBox(height: 18),
                          for (final item in manager.listProfiles())
                            Builder(
                              builder: (ctx) => ListTile(
                                leading: Icon(
                                  item.hasPin
                                      ? Icons.lock_outline
                                      : Icons.person_outline,
                                ),
                                title: Text(item.displayName),
                                onTap: () async {
                                  final pin = item.hasPin
                                      ? await askProfilePin(
                                          ctx,
                                          '解锁账户「${item.displayName}」',
                                        )
                                      : null;
                                  if (!mounted || item.hasPin && pin == null) {
                                    return;
                                  }
                                  try {
                                    await manager.switchProfile(
                                      item.id,
                                      pin: pin,
                                    );
                                  } catch (e) {
                                    if (mounted) {
                                      setState(
                                        () => error = e is StateError
                                            ? e.message
                                            : '无法打开此账户，请检查数据目录。',
                                      );
                                    }
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}
