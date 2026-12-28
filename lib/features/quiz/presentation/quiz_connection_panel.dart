import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../config/app_config.dart';
import '../providers/quiz_providers.dart';

class QuizConnectionPanel extends ConsumerWidget {
  const QuizConnectionPanel({super.key, required this.quizId});

  final String quizId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = quizRuntimeControllerProvider(quizId);
    final state = ref.watch(provider);
    final busy = state.connectionStatus == SocketConnectionStatus.connecting;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Semantics(
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  CircularProgressIndicator(
                    color: AppConfig.accentOnSurface(
                      isDark,
                      AppConfig.primaryColor,
                    ),
                  )
                else
                  const Icon(
                    Icons.wifi_off_rounded,
                    size: 44,
                    color: AppConfig.errorColor,
                  ),
                const SizedBox(height: 16),
                Text(
                  busy ? 'Reconnecting to quiz…' : 'Quiz connection lost',
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  busy
                      ? 'Checking the latest quiz state…'
                      : state.connectionError ??
                            'Check your internet connection. We’ll keep trying automatically.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppConfig.mutedTextColor(isDark)),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: busy
                      ? null
                      : ref.read(provider.notifier).retryConnection,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppConfig.primaryColor,
                    foregroundColor: AppConfig.bodyTextLight,
                    minimumSize: const Size(144, 48),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
