import 'package:flutter/material.dart';
import 'package:flutter_frontend/features/quiz/presentation/quiz_waiting_screen.dart';
import 'package:flutter_frontend/features/quiz/data/quiz_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_frontend/features/quiz/presentation/quiz_play_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_frontend/features/quiz/data/quiz_repository.dart';
import 'package:flutter_frontend/features/quiz/data/quiz_socket_service.dart';
import 'package:flutter_frontend/features/quiz/providers/quiz_providers.dart';

class Repository extends Fake implements QuizRepository {
  int fetches = 0;

  @override
  Future<MyQuizDetail> getMyQuizById(String quizId) async {
    fetches++;
    throw Exception('offline');
  }

  @override
  Future<String?> getSocketToken() async => 'token';
}

class Socket extends Fake implements QuizSocketService {
  final answers = <String>[];
  @override
  void submitAnswer({
    required String questionId,
    required List<String> selectedOptionIds,
  }) {
    answers.addAll(selectedOptionIds);
  }

  int joins = 0;
  int connections = 0;
  late JsonCallback joined;
  late JsonCallback update;
  late VoidCallback0 lost;

  @override
  bool isConnected = false;
  @override
  void disconnect() => isConnected = false;
  @override
  void joinQuiz(String quizId) => joins++;

  @override
  void connect({
    required String token,
    required VoidCallback0 onConnect,
    required void Function(String) onConnectError,
    required VoidCallback0 onDisconnect,
    required JsonCallback onQuizJoined,
    required JsonCallback onJoinQuizError,
    required JsonCallback onRuntimeUpdated,
    required JsonCallback onLeaderboardUpdated,
    required JsonCallback onQuestionResults,
    required JsonCallback onFinalResults,
    required JsonCallback onAnswerSubmitted,
    required JsonCallback onAnswerSubmissionError,
  }) {
    connections++;
    joined = onQuizJoined;
    update = onRuntimeUpdated;
    lost = onDisconnect;
    isConnected = true;
    onConnect();
  }
}

void main() {
  testWidgets(
    'Retry rejoins immediately, ignores stale callbacks and preserves the answer',
    (tester) async {
      final socket = Socket();
      final controller = QuizRuntimeController(
        'quiz',
        Repository(),
        socket: socket,
      );
      await controller.connectAndJoin();
      final snapshot = {
        'data': {
          'phase': 'QUESTION',
          'version': 5,
          'remainingTime': 30000,
          'serverTime': 1000,
          'nextDeadline': 31000,
          'question': {
            'id': 'q',
            'questionText': 'Pick one',
            'durationMs': 30000,
            'options': [
              {'id': 'a', 'optionText': 'Choice A'},
            ],
          },
          'selectedOptionIds': ['a'],
        },
      };
      socket.joined(snapshot);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            quizRuntimeControllerProvider(
              'quiz',
            ).overrideWith((ref) => controller),
            myQuizDetailProvider(
              'quiz',
            ).overrideWith((ref) => Future.error('offline')),
          ],
          child: const MaterialApp(home: QuizPlayScreen(quizId: 'quiz')),
        ),
      );
      final oldDisconnect = socket.lost;
      socket.isConnected = false;
      oldDisconnect();
      await tester.pump();
      expect(find.text('Connection lost'), findsOneWidget);
      expect(
        find.text('Please check your internet connection and try again.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(socket.connections, 2);
      expect(socket.joins, 2);
      expect(find.text('Reconnecting to quiz…'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(socket.connections, 2);
      socket.joined(snapshot);
      oldDisconnect();
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Pick one'), findsOneWidget);
      expect(controller.state.submissionStatus, SubmissionStatus.submitted);
      expect(controller.state.selectedOptionId, 'a');
      expect(socket.connections, 2);
      expect(socket.answers, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('waiting screen lets the player retry before the next poll', (
    tester,
  ) async {
    final repository = Repository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [quizRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(home: QuizWaitingScreen(quizId: 'quiz')),
      ),
    );
    await tester.pump();
    expect(repository.fetches, 1);
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(repository.fetches, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'missing submit acknowledgement checks server without resubmitting',
    (tester) async {
      final socket = Socket();
      final controller = QuizRuntimeController(
        'quiz',
        Repository(),
        socket: socket,
      );
      await controller.connectAndJoin();
      final data = <String, dynamic>{
        'phase': 'QUESTION',
        'version': 2,
        'serverTime': 0,
        'nextDeadline': 30000,
        'question': {'id': 'q'},
      };
      socket.joined({'data': data});
      controller.selectOption('a');
      controller.submitSelectedAnswer();
      await tester.pump(const Duration(seconds: 3));
      expect(socket.joins, 2);
      socket.joined({
        'data': {
          ...data,
          'selectedOptionIds': ['a'],
        },
      });
      expect(controller.state.submissionStatus, SubmissionStatus.submitted);
      expect(socket.answers, ['a']);
      controller.dispose();
    },
  );

  for (final submit in [false, true]) {
    testWidgets(
      submit
          ? 'Submit Answer sends one answer'
          : 'timeout leaves a selection unsubmitted',
      (tester) async {
        final socket = Socket();
        final controller = QuizRuntimeController(
          'quiz',
          Repository(),
          socket: socket,
        );
        await controller.connectAndJoin();
        socket.joined({
          'data': {
            'phase': 'QUESTION',
            'remainingTime': 1000,
            'questionIndex': 0,
            'totalQuestions': 1,
            'question': {
              'id': 'q',
              'questionText': 'Pick one',
              'durationMs': 1000,
              'options': [
                {'id': 'a', 'optionText': 'Choice A'},
              ],
            },
          },
        });
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              quizRuntimeControllerProvider(
                'quiz',
              ).overrideWith((ref) => controller),
              myQuizDetailProvider(
                'quiz',
              ).overrideWith((ref) => Future.error('offline')),
            ],
            child: const MaterialApp(home: QuizPlayScreen(quizId: 'quiz')),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Choice A'));
        await tester.pump();
        expect(socket.answers, isEmpty);
        expect(find.text('Submit Answer'), findsOneWidget);
        if (submit) {
          await tester.tap(find.text('Submit Answer'));
          await tester.pump();
          expect(socket.answers, ['a']);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(socket.answers, submit ? ['a'] : isEmpty);
        if (!submit) {
          expect(find.text('Time’s up. No answer submitted.'), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'expired phase rejoins, replaces a silent socket and ignores stale snapshots',
    (tester) async {
      final socket = Socket();
      final controller = QuizRuntimeController(
        'quiz',
        Repository(),
        socket: socket,
      );
      await controller.connectAndJoin();
      final expired = {
        'data': {
          'phase': 'LEADERBOARD',
          'version': 4,
          'nextDeadline': 100,
          'serverTime': 200,
        },
      };
      socket.joined(expired);
      await tester.pump(const Duration(seconds: 2));
      expect(socket.joins, 2);
      await tester.pump(const Duration(seconds: 4));
      expect(controller.state.connectionStatus, SocketConnectionStatus.error);
      await tester.pump(const Duration(seconds: 3));
      expect(socket.connections, 2);
      final answer = {
        'data': {
          'phase': 'QUESTION',
          'version': 5,
          'question': {'id': 'q'},
          'selectedOptionIds': ['a'],
        },
      };
      socket.joined(answer);
      socket.update(expired);
      expect(controller.state.runtime?.question?.id, 'q');
      expect(controller.state.selectedOptionId, 'a');
      expect(controller.state.submissionStatus, SubmissionStatus.submitted);
      final beforeResume = socket.joins;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(socket.joins, beforeResume + 1);
      socket.joined(answer);
      socket.isConnected = false;
      socket.lost();
      await tester.pump(const Duration(seconds: 3));
      expect(socket.connections, 3);
      socket.joined(answer);
      expect(controller.state.submissionStatus, SubmissionStatus.submitted);
      socket.update({
        'data': {
          'phase': 'QUESTION',
          'version': 7,
          'question': {'id': 'next'},
        },
      });
      expect(controller.state.selectedOptionId, isNull);
      expect(controller.state.submissionStatus, SubmissionStatus.none);
      controller.leaveQuiz();
      controller.dispose();
    },
  );
}
