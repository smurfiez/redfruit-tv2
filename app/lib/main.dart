import 'package:flutter/material.dart';

void main() {
  runApp(const RedfruitApp());
}

class RedfruitApp extends StatelessWidget {
  const RedfruitApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Redfruit TV',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFFF375F)),
      ),
      home: const Scaffold(
        body: Center(child: Text('Redfruit TV')),
      ),
    );
  }
}