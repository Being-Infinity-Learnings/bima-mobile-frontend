import 'dart:async';
import 'dart:math' show Random;
import 'package:flutter/widgets.dart' show AppLifecycleListener;

/// Riverpod providers for the quiz feature.
///
/// • [myQuizzesProvider]        — Home screen "Upcoming Quizzes" list.
/// • [myQuizDetailProvider]     — one-shot detail fetch (used by the waiting
///   screen's polling loop and to bootstrap the runtime controller).
/// • [quizRuntimeControllerProvider] — owns the Socket.IO connection for a
///   single quiz attempt and is shared by the lobby / play / leaderboard /
///   results screens so the connection survives navigation between them.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/quiz_models.dart';
import '../data/quiz_repository.dart';
import '../data/quiz_socket_service.dart';

final quizRepositoryProvider = Provider<QuizRepository>((ref) {
  return QuizRepository();
});

/// Home screen upcoming-quizzes list.
final myQuizzesProvider = FutureProvider.autoDispose<List<MyQuizSummary>>((
  ref,
) {
  return ref.read(quizRepositoryProvider).getMyQuizzes();
});

/// Home screen "Recent Activity" card — just the single most recently
/// completed quiz the student has a result for (or null if they haven't
/// played any quiz yet).
final latestHistoryResultProvider = FutureProvider.autoDispose<HistoryResult?>((
  ref,
) async {
  final page = await ref
      .read(quizRepositoryProvider)
      .getMyHistory(page: 1, limit: 1);
  return page.results.isEmpty ? null : page.results.first;
});

/// One-shot fetch of a single quiz's detail + runtime snapshot.
/// The waiting screen re-reads this provider on a timer via `ref.refresh`.
final myQuizDetailProvider = FutureProvider.autoDispose
    .family<MyQuizDetail, String>((ref, quizId) {
      return ref.read(quizRepositoryProvider).getMyQuizById(quizId);
    });

// ─────────────────────────────────────────────────────────────────────────────
// Live runtime controller
// ─────────────────────────────────────────────────────────────────────────────

enum SocketConnectionStatus { idle, connecting, connected, disconnected, error }

enum SubmissionStatus { none, pending, submitted, error }

class QuizRuntimeState {
  final SocketConnectionStatus connectionStatus;
  final String? connectionError;

  final RuntimeState? runtime;
  final List<LeaderboardEntry> leaderboard;
  final QuestionResult? myQuestionResult;
  final FinalResult? myFinalResult;

  /// Exact total participant count for this quiz attempt, as reported by
  /// the backend (leaderboard size), independent of the fact that only the
  /// top 10 leaderboard entries are ever sent to the client.
  final int totalParticipants;

  /// Locally selected (not-yet-submitted) option for the current question.
  final String? selectedOptionId;
  final SubmissionStatus submissionStatus;
  final String? submissionError;

  /// Tracks which question the current selection/submission belongs to so
  /// we can reset state cleanly when a new question arrives.
  final String? answeredForQuestionId;

  const QuizRuntimeState({
    this.connectionStatus = SocketConnectionStatus.idle,
    this.connectionError,
    this.runtime,
    this.leaderboard = const [],
    this.myQuestionResult,
    this.myFinalResult,
    this.totalParticipants = 0,
    this.selectedOptionId,
    this.submissionStatus = SubmissionStatus.none,
    this.submissionError,
    this.answeredForQuestionId,
  });

  QuizPhase get phase => runtime?.phase ?? QuizPhase.waiting;

  /// Best current estimate of the SERVER's clock, derived from the most
  /// recent runtime snapshot's `serverTime` plus however long ago that
  /// snapshot was received. Every screen that compares against
  /// `phaseEndsAt`/`phaseStartedAt` should use this instead of a raw
  /// `DateTime.now()`, so a device with a skewed system clock still shows
  /// a countdown that lines up with when the server actually fires the
  /// phase-end / reveal events. Falls back to the device clock if we
  /// haven't received a `serverTime` yet (e.g. very first frame).
  DateTime estimatedServerNow() {
    final offset = runtime?.clockOffsetMs;
    if (offset == null) return DateTime.now();
    return DateTime.now().add(Duration(milliseconds: offset));
  }

  QuizRuntimeState copyWith({
    SocketConnectionStatus? connectionStatus,
    String? connectionError,
    bool clearConnectionError = false,
    RuntimeState? runtime,
    List<LeaderboardEntry>? leaderboard,
    QuestionResult? myQuestionResult,
    bool clearQuestionResult = false,
    FinalResult? myFinalResult,
    int? totalParticipants,
    String? selectedOptionId,
    bool clearSelectedOptionId = false,
    SubmissionStatus? submissionStatus,
    String? submissionError,
    bool clearSubmissionError = false,
    String? answeredForQuestionId,
    bool clearAnsweredForQuestionId = false,
  }) {
    return QuizRuntimeState(
      connectionStatus: connectionStatus ?? this.connectionStatus,
      connectionError: clearConnectionError
          ? null
          : (connectionError ?? this.connectionError),
      runtime: runtime ?? this.runtime,
      leaderboard: leaderboard ?? this.leaderboard,
      myQuestionResult: clearQuestionResult
          ? null
          : (myQuestionResult ?? this.myQuestionResult),
      myFinalResult: myFinalResult ?? this.myFinalResult,
      totalParticipants: totalParticipants ?? this.totalParticipants,
      selectedOptionId: clearSelectedOptionId
          ? null
          : (selectedOptionId ?? this.selectedOptionId),
      submissionStatus: submissionStatus ?? this.submissionStatus,
      submissionError: clearSubmissionError
          ? null
          : (submissionError ?? this.submissionError),
      answeredForQuestionId: clearAnsweredForQuestionId
          ? null
          : (answeredForQuestionId ?? this.answeredForQuestionId),
    );
  }
}

class QuizRuntimeController extends StateNotifier<QuizRuntimeState> {
  QuizRuntimeController(
    this._quizId,
    this._repository, {
    QuizSocketService? socket,
  }) : _socket = socket ?? QuizSocketService(),
       super(const QuizRuntimeState());

  final String _quizId;
  final QuizRepository _repository;
  final QuizSocketService _socket;

  bool _disposed = false;
  Timer? _connectTimeoutTimer;

  AppLifecycleListener? _lifecycle;
  Timer? _recovery;
  Timer? _answerTimeout;
  int _version = -1;
  int _attempt = 0;
  final _random = Random();
  int _retryMs = 1500;

  Duration _retryDelay() {
    final delay = _retryMs + _random.nextInt(400);
    _retryMs = (_retryMs * 2).clamp(1500, 6000);
    return Duration(milliseconds: delay);
  }

  bool _accept(JsonMap payload) {
    if (payload['quizId'] != null && payload['quizId'] != _quizId) return false;
    final version = payload['version'] as int? ?? -1;
    if (version < _version) return false;
    _version = version;
    return true;
  }

  void _resync() {
    if (_disposed || _lifecycle == null) return;
    _answerTimeout?.cancel();
    _recovery?.cancel();
    if (_socket.isConnected) {
      _socket.joinQuiz(_quizId);
      // A half-open socket can report connected but never acknowledge.
      _recovery = Timer(const Duration(seconds: 4), () {
        _connectionFailed(
          'The quiz server didn’t respond. Check your connection and retry.',
        );
      });
    } else {
      _reconnect();
    }
  }

  void retryConnection() {
    if (_disposed ||
        _lifecycle == null ||
        state.connectionStatus == SocketConnectionStatus.connecting ||
        state.connectionStatus == SocketConnectionStatus.connected) {
      return;
    }
    _reconnect();
  }

  void _reconnect() {
    if (_disposed || _lifecycle == null) return;
    // Ignore callbacks from the old socket before disconnecting it.
    _attempt++;
    _answerTimeout?.cancel();
    _socket.disconnect();
    state = state.copyWith(
      connectionStatus: SocketConnectionStatus.disconnected,
    );
    unawaited(connectAndJoin());
  }

  void _connectionFailed([String? message]) {
    if (_disposed || _lifecycle == null) return;
    _clearConnectTimeout();
    _answerTimeout?.cancel();
    _recovery?.cancel();
    state = state.copyWith(
      connectionStatus: message == null
          ? SocketConnectionStatus.disconnected
          : SocketConnectionStatus.error,
      connectionError: message,
      clearConnectionError: message == null,
    );
    if (state.phase != QuizPhase.completed || state.myFinalResult == null) {
      _recovery = Timer(const Duration(seconds: 3), retryConnection);
    }
  }

  void _applySnapshot(JsonMap payload) {
    if (!_accept(payload)) return;
    _clearConnectTimeout();
    _answerTimeout?.cancel();
    _recovery?.cancel();
    final runtime = RuntimeState.fromJson(payload);
    final newQuestion =
        runtime.phase == QuizPhase.question &&
        runtime.question?.id != state.answeredForQuestionId;
    final options = payload['selectedOptionIds'] as List?;
    final restored = options != null && options.isNotEmpty;
    final unconfirmed =
        payload.containsKey('selectedOptionIds') &&
        (state.submissionStatus == SubmissionStatus.pending ||
            state.submissionStatus == SubmissionStatus.error) &&
        !restored;
    state = state.copyWith(
      runtime: runtime,
      connectionStatus: SocketConnectionStatus.connected,
      clearConnectionError: true,
      clearSelectedOptionId: newQuestion && !restored,
      selectedOptionId: restored ? options.first as String : null,
      submissionStatus: restored
          ? SubmissionStatus.submitted
          : newQuestion || unconfirmed
          ? SubmissionStatus.none
          : null,
      clearSubmissionError: newQuestion || restored || unconfirmed,
      clearQuestionResult: newQuestion,
      answeredForQuestionId: runtime.question?.id,
    );
    if (runtime.phase == QuizPhase.completed && state.myFinalResult != null) {
      return;
    }
    final deadline =
        payload['nextDeadline'] as int? ??
        runtime.phaseEndsAt?.millisecondsSinceEpoch;
    final remaining =
        (deadline ?? 0) - state.estimatedServerNow().millisecondsSinceEpoch;
    if (remaining > 0) _retryMs = 1500;
    _recovery = Timer(
      remaining > 0
          ? Duration(milliseconds: remaining + 750 + _random.nextInt(400))
          : _retryDelay(),
      _resync,
    );
  }

  void _stopRecovery() {
    _attempt++;
    _version = -1;
    _retryMs = 1500;
    _lifecycle?.dispose();
    _lifecycle = null;
    _answerTimeout?.cancel();
    _recovery?.cancel();
    _clearConnectTimeout();
  }

  void _clearConnectTimeout() {
    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = null;
  }

  void _startConnectTimeout() {
    _clearConnectTimeout();
    _connectTimeoutTimer = Timer(const Duration(seconds: 12), () {
      if (_disposed) return;
      if (state.connectionStatus == SocketConnectionStatus.connecting) {
        _connectionFailed(
          'Connection timed out. Check your internet connection and retry.',
        );
      }
    });
  }

  /// Opens the socket connection (if not already connecting/connected) and
  /// joins the quiz room. Safe to call multiple times — subsequent calls
  /// while already connecting/connected are no-ops.
  Future<void> connectAndJoin() async {
    if (state.connectionStatus == SocketConnectionStatus.connecting ||
        state.connectionStatus == SocketConnectionStatus.connected) {
      return;
    }

    _lifecycle ??= AppLifecycleListener(onResume: _resync);
    _recovery?.cancel();
    final attempt = ++_attempt;
    state = state.copyWith(
      connectionStatus: SocketConnectionStatus.connecting,
      clearConnectionError: true,
    );
    _startConnectTimeout();

    bool active() => !_disposed && attempt == _attempt;
    String? token;
    try {
      token = await _repository.getSocketToken();
    } catch (_) {
      if (active()) _connectionFailed();
      return;
    }
    if (!active()) return;
    if (token == null) {
      _connectionFailed('You need to be signed in to join this quiz.');
      return;
    }

    _socket.connect(
      token: token,
      onConnect: () {
        if (active()) _resync();
      },
      onConnectError: (_) {
        if (active()) _connectionFailed();
      },
      onDisconnect: () {
        if (active()) _connectionFailed();
      },
      onQuizJoined: (data) {
        if (!active()) return;
        if (data['success'] == false) {
          _connectionFailed(
            data['message'] as String? ?? 'Could not join this quiz.',
          );
          return;
        }
        _applySnapshot(data['data'] as JsonMap);
      },
      onJoinQuizError: (data) {
        if (active()) {
          _connectionFailed(
            data['message'] as String? ?? 'Could not join this quiz.',
          );
        }
      },
      onRuntimeUpdated: (data) {
        if (!active()) return;
        if (data['data'] == null) return;
        _applySnapshot(data['data'] as JsonMap);
      },
      onLeaderboardUpdated: (data) {
        if (!active()) return;
        final payload = data['data'] as Map<String, dynamic>?;
        if (payload == null || !_accept(payload)) return;
        final list = (payload['leaderboard'] as List?) ?? [];
        state = state.copyWith(
          leaderboard: list
              .map((e) => LeaderboardEntry.fromJson(e as Map<String, dynamic>))
              .toList(),
          totalParticipants:
              (payload['totalParticipants'] as num?)?.toInt() ??
              state.totalParticipants,
        );
      },
      onQuestionResults: (data) {
        if (!active()) return;
        final payload = data['data'] as Map<String, dynamic>?;
        if (payload == null || !_accept(payload)) return;
        if (state.phase == QuizPhase.question) {
          _recovery?.cancel();
          _recovery = Timer(const Duration(seconds: 3), _resync);
        }
        _answerTimeout?.cancel();
        final questionResult = QuestionResult.fromJson(payload);
        state = state.copyWith(
          myQuestionResult: questionResult,
          totalParticipants: questionResult.totalParticipants,
        );
      },
      onFinalResults: (data) {
        if (!active()) return;
        final payload = data['data'] as Map<String, dynamic>?;
        if (payload == null || !_accept(payload)) return;
        _recovery?.cancel();
        if (state.phase != QuizPhase.completed &&
            state.phase != QuizPhase.results) {
          _recovery = Timer(const Duration(seconds: 2), _resync);
        }
        final finalResult = FinalResult.fromJson(payload);
        state = state.copyWith(
          myFinalResult: finalResult,
          totalParticipants: finalResult.totalParticipants,
        );
      },
      onAnswerSubmitted: (data) {
        if (!active() ||
            (data['questionId'] != null &&
                data['questionId'] != state.answeredForQuestionId)) {
          return;
        }
        _answerTimeout?.cancel();
        state = state.copyWith(submissionStatus: SubmissionStatus.submitted);
      },
      onAnswerSubmissionError: (data) {
        if (!active() ||
            state.submissionStatus == SubmissionStatus.submitted ||
            (data['questionId'] != null &&
                data['questionId'] != state.answeredForQuestionId)) {
          return;
        }
        final message = data['message'] as String? ?? 'Could not submit answer';
        _resync();
        state = state.copyWith(
          submissionStatus: SubmissionStatus.error,
          submissionError: message,
        );
      },
    );
  }

  void selectOption(String optionId) {
    if (state.submissionStatus != SubmissionStatus.none) return;
    state = state.copyWith(selectedOptionId: optionId);
  }

  /// Deselects the current pick — only allowed before submitting.
  void clearSelection() {
    if (state.submissionStatus != SubmissionStatus.none) return;
    state = state.copyWith(clearSelectedOptionId: true);
  }

  void submitSelectedAnswer() {
    if (state.connectionStatus != SocketConnectionStatus.connected) return;
    if (!_socket.isConnected) {
      _connectionFailed();
      return;
    }
    final deadline = state.runtime?.phaseEndsAt;
    if (state.phase != QuizPhase.question ||
        state.myQuestionResult != null ||
        (deadline != null && !state.estimatedServerNow().isBefore(deadline))) {
      return;
    }
    final questionId = state.runtime?.question?.id;
    final selected = state.selectedOptionId;
    if (questionId == null || selected == null) return;
    if (state.submissionStatus != SubmissionStatus.none) return;

    state = state.copyWith(
      submissionStatus: SubmissionStatus.pending,
      clearSubmissionError: true,
    );
    // A dropped acknowledgement must never cause a second submission.
    // Rejoin to check which answer, if any, the server accepted.
    _answerTimeout = Timer(const Duration(seconds: 3), _resync);
    _socket.submitAnswer(questionId: questionId, selectedOptionIds: [selected]);
  }

  /// Fully tears down the socket connection. Call this when the student
  /// leaves the quiz flow (back out of the lobby, or finishes on the
  /// results screen) — not on every screen transition within the flow.
  void leaveQuiz() {
    _stopRecovery();
    _socket.disconnect();
    state = const QuizRuntimeState();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopRecovery();
    _socket.disconnect();
    super.dispose();
  }
}

final quizRuntimeControllerProvider =
    StateNotifierProvider.family<
      QuizRuntimeController,
      QuizRuntimeState,
      String
    >((ref, quizId) {
      return QuizRuntimeController(quizId, ref.read(quizRepositoryProvider));
    });
