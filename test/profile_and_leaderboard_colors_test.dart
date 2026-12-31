import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_frontend/app/theme.dart';
import 'package:flutter_frontend/config/app_config.dart';
import 'package:flutter_frontend/features/auth/data/auth_models.dart';
import 'package:flutter_frontend/features/auth/data/register_profile_request.dart';
import 'package:flutter_frontend/features/auth/data/update_profile_request.dart';
import 'package:flutter_frontend/features/auth/presentation/complete_profile_screen.dart';
import 'package:flutter_frontend/features/auth/providers/auth_provider.dart';
import 'package:flutter_frontend/features/auth/providers/auth_state.dart';
import 'package:flutter_frontend/features/quiz/data/quiz_models.dart';
import 'package:flutter_frontend/features/quiz/data/quiz_repository.dart';
import 'package:flutter_frontend/features/quiz/presentation/quiz_results_screen.dart';
import 'package:flutter_frontend/features/quiz/providers/quiz_providers.dart';
import 'package:flutter_frontend/shared/enums/auth_status.dart';

class _RecordingAuthNotifier extends StateNotifier<AuthState>
    implements AuthNotifier {
  _RecordingAuthNotifier()
    : super(const AuthState(status: AuthStatus.profileIncomplete));

  String? lastCollegeName;
  String? lastRollNumber;
  int completeProfileCalls = 0;

  @override
  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  @override
  Future<void> completeProfile({
    required String fullName,
    required String gender,
    String? collegeName,
    String? rollNumber,
    required String email,
  }) async {
    completeProfileCalls++;
    lastCollegeName = collegeName;
    lastRollNumber = rollNumber;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoRepository implements QuizRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FinishedQuiz extends QuizRuntimeController {
  _FinishedQuiz(QuizRuntimeState finished) : super('quiz-1', _NoRepository()) {
    state = finished;
  }
}

class _SignedIn extends StateNotifier<AuthState> implements AuthNotifier {
  _SignedIn(UserModel user)
    : super(AuthState(status: AuthStatus.authenticated, user: user));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Optional college & roll number models', () {
    test('UserModel.fromJson allows null and empty college/roll fields', () {
      final user = UserModel.fromJson({
        'id': 'u1',
        'firebaseUid': 'fb1',
        'email': 'general@example.com',
        'phone': null,
        'fullName': 'General User',
        'gender': 'Female',
        'collegeName': null,
        'rollNumber': '   ',
        'role': 'STUDENT',
        'approved': true,
        'blocked': false,
      });

      expect(user.collegeName, isNull);
      expect(user.rollNumber, isNull);
    });

    test('RegisterProfileRequest omits null college/roll fields', () {
      const req = RegisterProfileRequest(
        fullName: 'General User',
        gender: 'Female',
        email: 'general@example.com',
      );
      final json = req.toJson();
      expect(json.containsKey('collegeName'), isFalse);
      expect(json.containsKey('rollNumber'), isFalse);
    });

    test('UpdateProfileRequest sends null when college/roll cleared', () {
      const req = UpdateProfileRequest(
        fullName: 'General User',
        gender: 'Female',
        collegeName: null,
        rollNumber: '',
        email: 'general@example.com',
      );
      final json = req.toJson();
      expect(json['collegeName'], isNull);
      expect(json['rollNumber'], isNull);
    });
  });

  group('CompleteProfileScreen college student checkbox', () {
    testWidgets('hides college and roll fields until checkbox is ticked', (
      tester,
    ) async {
      final notifier = _RecordingAuthNotifier();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [authProvider.overrideWith((ref) => notifier)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CompleteProfileScreen(),
          ),
        ),
      );

      expect(find.text('I am a college student'), findsOneWidget);
      expect(find.text('College Name'), findsNothing);
      expect(find.text('Roll Number'), findsNothing);

      // Tick the college student checkbox
      await tester.tap(find.text('I am a college student'));
      await tester.pumpAndSettle();

      expect(find.text('College Name'), findsOneWidget);
      expect(find.text('Roll Number'), findsOneWidget);

      // Untick the checkbox — fields disappear again
      await tester.tap(find.text('I am a college student'));
      await tester.pumpAndSettle();

      expect(find.text('College Name'), findsNothing);
      expect(find.text('Roll Number'), findsNothing);
    });

    testWidgets('submits without college/roll when checkbox is unticked', (
      tester,
    ) async {
      final notifier = _RecordingAuthNotifier();
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [authProvider.overrideWith((ref) => notifier)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const CompleteProfileScreen(),
          ),
        ),
      );

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Full Name'),
        'Ruchi Sharma',
      );

      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Email Address'),
        'ruchi@example.com',
      );

      await tester.ensureVisible(find.text('Complete Registration'));
      await tester.tap(find.text('Complete Registration'));
      await tester.pumpAndSettle();

      // Confirm submission sheet
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();

      expect(notifier.completeProfileCalls, 1);
      expect(notifier.lastCollegeName, isNull);
      expect(notifier.lastRollNumber, isNull);
    });
  });

  group('Light theme leaderboard podium readability', () {
    testWidgets('uses high-contrast gold and silver colors in light theme', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final user = UserModel(
        id: 'u-me',
        firebaseUid: 'fb-me',
        email: 'me@example.com',
        phone: null,
        fullName: 'Test Player',
        gender: 'Female',
        role: 'STUDENT',
        approved: true,
        blocked: false,
      );

      const runtimeState = QuizRuntimeState(
        connectionStatus: SocketConnectionStatus.connected,
        leaderboard: [
          LeaderboardEntry(
            rank: 1,
            userId: 'u1',
            fullName: 'G Chandana',
            profileImage: null,
            totalScore: 7424,
          ),
          LeaderboardEntry(
            rank: 2,
            userId: 'u2',
            fullName: 'Rakshitha Gandla',
            profileImage: null,
            totalScore: 6817,
          ),
          LeaderboardEntry(
            rank: 3,
            userId: 'u3',
            fullName: 'RISHIKA DATTI',
            profileImage: null,
            totalScore: 6175,
          ),
        ],
        myFinalResult: FinalResult(
          rank: 27,
          totalScore: 1724,
          totalParticipants: 39,
        ),
        totalParticipants: 39,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _SignedIn(user)),
            quizRuntimeControllerProvider(
              'quiz-1',
            ).overrideWith((ref) => _FinishedQuiz(runtimeState)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const QuizResultsScreen(quizId: 'quiz-1'),
          ),
        ),
      );

      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final goldName = tester.widget<Text>(find.text('G Chandana').first);
      expect(
        goldName.style?.color,
        AppConfig.accentOnSurface(false, AppConfig.rankGold),
      );
      expect(goldName.style?.color, isNot(AppConfig.rankGold));

      final silverScore = tester.widget<Text>(find.text('6817 pts'));
      final expectedSilver = AppConfig.accentOnSurface(
        false,
        AppConfig.rankSilver,
      );
      expect(
        silverScore.style?.color?.toARGB32(),
        isNot(AppConfig.rankSilver.toARGB32()),
      );
      expect(
        (silverScore.style?.color?.a ?? 0),
        greaterThan(0.85),
      );
      expect(
        silverScore.style?.color?.withValues(alpha: 1),
        expectedSilver,
      );
    });
  });
}
