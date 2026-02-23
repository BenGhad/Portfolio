// lib/app_shell.dart
import 'package:flutter/material.dart';

/// CONTENT MODEL: one nav item = id + label + icon + builder.
/// UI reads this list and renders a nav for it.
class NavItemSpec {
  final String id;
  final String label;
  final IconData icon;
  final WidgetBuilder builder;

  NavItemSpec({
    required this.id,
    required this.label,
    required this.icon,
    required this.builder,
  });
}

/// UI: responsive nav (wide = NavigationRail, narrow = bottom NavigationBar).
/// Keeps pages alive via IndexedStack.
class AppShell extends StatefulWidget {
  final List<NavItemSpec> items;

  const AppShell({super.key, required this.items});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;

  void _select(int i) => setState(() => _index = i.clamp(0, widget.items.length - 1));

  @override
  Widget build(BuildContext context) {
    final items = widget.items;

    final content = IndexedStack(
      index: _index,
      children: [
        for (final item in items)
          KeyedSubtree(
            key: PageStorageKey<String>(item.id),
            child: item.builder(context),
          ),
      ],
    );

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 720;

        return Scaffold(
          body: SafeArea(
            child: wide
                ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final item in items)
                      NavigationRailDestination(
                        icon: Icon(item.icon),
                        label: Text(item.label),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: content),
              ],
            )
                : Column(
              children: [
                Expanded(child: content),
                NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  destinations: [
                    for (final item in items)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.label,
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
