// lib/main.dart
import 'package:flutter/material.dart';
import 'app_shell.dart';

import 'cubeGame/cube_game.dart' as cube;

void main() => runApp(const MyWebApp());

class MyWebApp extends StatelessWidget {
  const MyWebApp({super.key});

  // CONTENT: edit this list only to change what appears in the nav.
  // Add a new page = add one line here.
  static final List<NavItemSpec> navItems = [
    NavItemSpec(
      id: 'home',
      label: 'Home',
      icon: Icons.home_outlined,
      builder: (_) => const HelloPage(),
    ),
    NavItemSpec(
      id: 'cube',
      label: 'Cube Game',
      icon: Icons.grid_4x4_outlined,
      builder: (_) => const cube.GameScreen(),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Website",
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true),
      home: AppShell(items: navItems),
    );
  }
}

class HelloPage extends StatelessWidget {
  const HelloPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text(
        "Hi I'm hello.",
        textAlign: TextAlign.center,
      ),
    );
  }
}
