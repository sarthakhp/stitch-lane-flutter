import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'file_log_output.dart';

class AppLogger {
  static Logger? _logger;
  static bool _fileLoggingEnabled = false;

  static Logger get logger {
    if (_logger == null) {
      _initializeLogger();
    }
    return _logger!;
  }

  static void _initializeLogger() {
    _logger = Logger(
      filter: ProductionFilter(),
      printer: PrettyPrinter(
        methodCount: 0,
        errorMethodCount: 5,
        lineLength: 80,
        colors: true,
        printEmojis: true,
        dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
      ),
      output: _fileLoggingEnabled
          ? (kDebugMode
              ? MultiOutput([ConsoleOutput(), FileLogOutput()])
              : FileLogOutput())
          : (kDebugMode ? null : null),
    );
  }

  static Future<void> enableFileLogging() async {
    try {
      if (_fileLoggingEnabled) return;

      _fileLoggingEnabled = true;
      await FileLogOutput.initialize();
      _initializeLogger();

      try {
        info('File logging enabled');
      } catch (_) {
        // Silently fail if logging the enable message fails
      }
    } catch (e) {
      _fileLoggingEnabled = false;
      _initializeLogger();
      try {
        warning('Failed to enable file logging: $e');
      } catch (_) {
        // Silently fail - don't let logging errors affect the app
      }
    }
  }

  static void disableFileLogging() {
    try {
      if (!_fileLoggingEnabled) return;

      _fileLoggingEnabled = false;
      _initializeLogger();

      try {
        info('File logging disabled');
      } catch (_) {
        // Silently fail if logging the disable message fails
      }
    } catch (e) {
      try {
        warning('Failed to disable file logging: $e');
      } catch (_) {
        // Silently fail - don't let logging errors affect the app
      }
    }
  }

  static bool get isFileLoggingEnabled => _fileLoggingEnabled;

  static Future<void> clearLogs() async {
    try {
      await FileLogOutput.clearLogs();
      try {
        info('Logs cleared');
      } catch (_) {
        // Silently fail if logging the clear message fails
      }
    } catch (e) {
      try {
        warning('Failed to clear logs: $e');
      } catch (_) {
        // Silently fail - don't let logging errors affect the app
      }
    }
  }

  static void debug(String message) {
    try {
      logger.d(message);
    } catch (_) {
      // Silently fail - don't let logging errors affect the app
    }
  }

  static void info(String message) {
    try {
      logger.i(message);
    } catch (_) {
      // Silently fail - don't let logging errors affect the app
    }
  }

  static void warning(String message) {
    try {
      logger.w(message);
    } catch (_) {
      // Silently fail - don't let logging errors affect the app
    }
    _crashlyticsLog('W', message);
  }

  static void error(String message, [dynamic error, StackTrace? stackTrace]) {
    try {
      logger.e(message, error: error, stackTrace: stackTrace);
    } catch (_) {
      // Silently fail - don't let logging errors affect the app
    }
    _crashlyticsLog('E', message);
    if (_crashlyticsReady) {
      FirebaseCrashlytics.instance
          .recordError(error ?? message, stackTrace, reason: message)
          .catchError((_) {});
    }
  }

  /// Tags Crashlytics reports with the signed-in uid (null clears it) so a
  /// tester's report can be found by account.
  static void setUser(String? uid) {
    if (!_crashlyticsReady) return;
    FirebaseCrashlytics.instance.setUserIdentifier(uid ?? '').catchError((_) {});
  }

  // Release only (debug keeps noise out of production data), and only once
  // Firebase is up — early startup logs just stay local.
  static bool get _crashlyticsReady => !kDebugMode && Firebase.apps.isNotEmpty;

  // Only warnings/errors go to Crashlytics, as breadcrumbs on the next
  // report. Info logs can contain customer transcripts, so they stay local.
  static void _crashlyticsLog(String level, String message) {
    if (!_crashlyticsReady) return;
    final line = message.length > 500 ? '${message.substring(0, 500)}…' : message;
    FirebaseCrashlytics.instance.log('$level $line').catchError((_) {});
  }
}

