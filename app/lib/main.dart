import 'package:flutter/material.dart';
import 'features/speedtest/speed_test_screen.dart';

void main() {
  runApp(const HotworkApp());
}

class HotworkApp extends StatelessWidget {
  const HotworkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hotwork',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF1565C0), useMaterial3: true),
      home: const SpeedTestScreen(backendBaseUrl: 'https://hotwork.onrender.com'),
    );
  }
}
