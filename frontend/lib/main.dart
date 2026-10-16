
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const SilvanusApp());
}

class SilvanusApp extends StatelessWidget {
  const SilvanusApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Silvanus',
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String status = 'Noch nicht verbunden';

  Future<void> checkBackend() async {
    setState(() {
      status = 'Verbinde...';
    });

    try {
      final response = await http
          .get(Uri.parse('http://127.0.0.1:8000/health'))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }

      final data = jsonDecode(response.body);

      if (!mounted) return;

      setState(() {
        status = data['status'] == 'ok'
            ? 'Backend erfolgreich verbunden!'
            : 'Unerwartete Antwort';
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        status = 'Verbindung fehlgeschlagen: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Silvanus'),
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(status),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: checkBackend,
              child: const Text('Backend prüfen'),
            ),
          ],
        ),
      ),
    );
  }
}
