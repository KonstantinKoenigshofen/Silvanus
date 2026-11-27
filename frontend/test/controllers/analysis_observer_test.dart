import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/controllers/analysis_observer.dart';
import 'package:frontend/models/recording.dart';

Recording _recording(
  String id,
  String status, {
  String? current,
  String? completed,
}) => Recording.fromJson({
  'id': id,
  'status': status,
  'current_analysis_attempt_id': current,
  'last_completed_analysis_attempt_id': completed,
});

class _Polls {
  final responses = <Completer<List<Recording>>>[];

  Future<void> load(void Function(List<Recording>) reconcile) async {
    final response = Completer<List<Recording>>();
    responses.add(response);
    reconcile(await response.future);
  }
}

void main() {
  testWidgets('ein gemeinsamer Poll schützt später registrierte Versuche', (
    tester,
  ) async {
    final polls = _Polls();
    final observer = AnalysisObserver(pollRecordings: polls.load);
    try {
      observer.discover([_recording('a', 'queued', current: 'alt')]);
      await tester.pump(const Duration(seconds: 2));
      final first = polls.responses.single;

      observer.observe('a', analysisAttemptId: 'neu');
      observer.observe('b', analysisAttemptId: 'b1');
      await tester.pump(const Duration(seconds: 6));
      expect(polls.responses, hasLength(1));

      first.complete([_recording('a', 'done', completed: 'alt')]);
      await tester.pump();
      expect(observer.isPending('a'), isTrue);
      expect(observer.isPending('b'), isTrue);

      await tester.pump(const Duration(seconds: 2));
      expect(polls.responses, hasLength(2));
      polls.responses.last.complete([
        _recording('a', 'failed', completed: 'folge'),
        _recording('b', 'done', completed: 'b1'),
      ]);
      await tester.pump();

      expect(observer.hasObservations, isFalse);
      await tester.pump(const Duration(seconds: 6));
      expect(polls.responses, hasLength(2));
    } finally {
      observer.dispose();
    }
  });

  testWidgets('Legacy-Wiederholung wartet auf processing und einen Endstatus', (
    tester,
  ) async {
    final polls = _Polls();
    final observer = AnalysisObserver(pollRecordings: polls.load);
    try {
      observer.observe('a', reanalyze: true);
      observer.discover([_recording('a', 'queued')]);

      for (final status in ['failed', 'processing', 'done']) {
        await tester.pump(const Duration(seconds: 2));
        polls.responses.last.complete([_recording('a', status)]);
        await tester.pump();
        expect(observer.isPending('a'), status != 'done');
      }
      expect(polls.responses, hasLength(3));
    } finally {
      observer.dispose();
    }
  });

  testWidgets('Entfernen und Schließen räumen den gemeinsamen Timer auf', (
    tester,
  ) async {
    final polls = _Polls();
    final observer = AnalysisObserver(pollRecordings: polls.load);
    try {
      observer.discover([
        _recording('a', 'queued', current: 'a1'),
        _recording('b', 'processing', current: 'b1'),
      ]);
      observer.forget('a');
      expect(observer.isPending('a'), isFalse);
      expect(observer.isPending('b'), isTrue);

      await tester.pump(const Duration(seconds: 2));
      observer.forget('b');
      polls.responses.single.complete([_recording('b', 'processing')]);
      await tester.pump(const Duration(seconds: 4));
      expect(observer.hasObservations, isFalse);
      expect(polls.responses, hasLength(1));

      observer.observe('c');
      await tester.pump(const Duration(seconds: 2));
      expect(polls.responses, hasLength(2));
      observer.dispose();
      polls.responses.last.complete([_recording('c', 'processing')]);
      observer.observe('d');
      await tester.pump(const Duration(seconds: 4));
      expect(observer.hasObservations, isFalse);
      expect(polls.responses, hasLength(2));
    } finally {
      observer.dispose();
    }
  });
}
