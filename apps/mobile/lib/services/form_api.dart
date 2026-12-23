import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:form_mobile/models/server_info.dart';

// Stable categories keep server messages and personal payloads out of UI/logs.
enum ApiFailure { unavailable, missingSession, incompatible, rejected }

class FormApiException implements Exception {
  const FormApiException(this.failure, {this.code});

  final String? code;

  final ApiFailure failure;
}

class FormApi {
  FormApi(this._dio, {String? Function()? token}) : _sessionToken = token;

  /// [token] returns the current session token. Requests go without one when
  /// it is null, which the private deployment accepts.
  factory FormApi.connect(Uri baseUrl, {String? Function()? token}) => FormApi(
    Dio(
        BaseOptions(
          baseUrl: baseUrl.toString(),
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
          sendTimeout: const Duration(seconds: 30),
          headers: {'Accept': 'application/json'},
        ),
      )
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final value = token?.call();
            if (value != null && options.uri.host == baseUrl.host) {
              options.headers['Authorization'] = 'Bearer $value';
            }
            handler.next(options);
          },
        ),
      ),
    token: token,
  );

  final Dio _dio;
  final String? Function()? _sessionToken;

  /// The server runs at most this many pipeline jobs per account at once
  /// (`maxActiveJobsPerAccount`) and rejects any submission beyond it.
  static const maxParallelJobs = 5;
  int _runningJobs = 0;
  final _waitingJobs = Queue<Completer<void>>();

  /// How long a job waits before resubmitting after the server reported all
  /// slots busy, multiplied by the attempt number.
  @visibleForTesting
  Duration busyRetryDelay = const Duration(seconds: 5);
  static const _maxBusyRetries = 4;

  /// Runs [job], which should submit a pipeline job and poll it to the end,
  /// once fewer than [maxParallelJobs] such jobs are running. Detection is
  /// polled by IntakeBloc and does not take a slot, so [job] is resubmitted
  /// when the server still answers `too-many-active-jobs`. That error comes
  /// from the submit request, so [job] must rebuild or clone its form data.
  ///
  /// Before each submit the job is dropped when the session changed since it
  /// was queued, or when [stillWanted] says its record is gone.
  Future<T> withJobSlot<T>(
    Future<T> Function() job, {
    Future<bool> Function()? stillWanted,
  }) async {
    final session = _sessionToken?.call();
    if (_runningJobs >= maxParallelJobs) {
      final turn = Completer<void>();
      _waitingJobs.add(turn);
      await turn.future;
    } else {
      _runningJobs++;
    }
    try {
      for (var attempt = 1; ; attempt++) {
        if (_sessionToken?.call() != session) {
          throw const FormApiException(
            ApiFailure.missingSession,
            code: 'session-changed',
          );
        }
        if (stillWanted != null && !await stillWanted()) {
          throw const FormApiException(
            ApiFailure.rejected,
            code: 'job-cancelled',
          );
        }
        try {
          return await job();
        } on FormApiException catch (error) {
          if (error.code != 'too-many-active-jobs' ||
              attempt > _maxBusyRetries) {
            rethrow;
          }
          await Future<void>.delayed(busyRetryDelay * attempt);
        }
      }
    } finally {
      // Hand the slot straight to the next waiter, or free it.
      if (_waitingJobs.isNotEmpty) {
        _waitingJobs.removeFirst().complete();
      } else {
        _runningJobs--;
      }
    }
  }

  Future<Map<String, dynamic>> _get(String path) async {
    try {
      final response = await _dio.get<Object?>(path);
      final data = response.data;
      if (data is! Map<String, dynamic>) {
        throw const FormApiException(ApiFailure.incompatible);
      }
      return data;
    } on DioException catch (error) {
      throw exception(error);
    }
  }

  static FormApiException exception(DioException error) {
    final data = error.response?.data;
    final body = data is Map<String, dynamic> ? data['error'] : null;
    return FormApiException(
      mapFailure(error),
      code: body is Map<String, dynamic> && body['code'] is String
          ? body['code'] as String
          : null,
    );
  }

  Future<void> upload(
    String url,
    Uint8List bytes,
    Map<String, dynamic> headers,
    void Function(int, int) progress,
  ) async {
    try {
      await _dio.put<Object?>(
        url,
        data: Stream.value(bytes),
        options: Options(headers: {...headers, 'Content-Length': bytes.length}),
        onSendProgress: progress,
      );
    } on DioException catch (error) {
      throw exception(error);
    }
  }

  Future<Map<String, dynamic>> postMultipart(
    String path,
    FormData formData, {
    void Function(int, int)? onSendProgress,
  }) async {
    try {
      final response = await _dio.post<Object?>(
        path,
        data: formData,
        options: Options(
          sendTimeout: const Duration(seconds: 60),
          receiveTimeout: const Duration(seconds: 60),
        ),
        onSendProgress: onSendProgress,
      );
      if (response.data is! Map<String, dynamic>) {
        throw const FormApiException(ApiFailure.incompatible);
      }
      return response.data! as Map<String, dynamic>;
    } on DioException catch (error) {
      throw exception(error);
    }
  }

  /// Polls `GET v1/pipeline/jobs/<jobId>` until the stateless pipeline job
  /// finishes and returns its result payload, or throws [FormApiException].
  /// Retries transient network errors up to 3 times and acknowledges completed
  /// jobs with `DELETE` so the server can evict them from RAM immediately.
  Future<Map<String, dynamic>> pollPipelineJob(
    String jobId, {
    Duration interval = const Duration(seconds: 2),
    Duration timeout = const Duration(minutes: 4),
    bool Function()? canContinue,
  }) async {
    final deadline = DateTime.now().add(timeout);
    var consecutiveTransient = 0;
    while (true) {
      if (canContinue != null && !canContinue()) {
        throw const FormApiException(ApiFailure.unavailable);
      }
      final Map<String, dynamic> response;
      try {
        response = await request('v1/pipeline/jobs/$jobId');
        consecutiveTransient = 0;
      } on FormApiException catch (error) {
        if (error.failure == ApiFailure.unavailable &&
            consecutiveTransient < 3 &&
            DateTime.now().isBefore(deadline)) {
          consecutiveTransient++;
          await Future<void>.delayed(interval);
          continue;
        }
        rethrow;
      }
      final status = response['status'];
      if (status == 'completed') {
        final result = response['result'];
        if (result is! Map<String, dynamic>) {
          throw const FormApiException(ApiFailure.incompatible);
        }
        unawaited(
          request('v1/pipeline/jobs/$jobId', method: 'DELETE').catchError(
            (Object _) => const <String, dynamic>{},
          ),
        );
        return result;
      }
      if (status == 'failed') {
        final error = response['error'];
        final code = error is Map<String, dynamic> && error['code'] is String
            ? error['code'] as String
            : 'pipeline-failed';
        unawaited(
          request('v1/pipeline/jobs/$jobId', method: 'DELETE').catchError(
            (Object _) => const <String, dynamic>{},
          ),
        );
        throw FormApiException(ApiFailure.rejected, code: code);
      }
      if (status != 'queued' && status != 'running') {
        throw const FormApiException(ApiFailure.incompatible);
      }
      if (DateTime.now().isAfter(deadline)) {
        throw const FormApiException(ApiFailure.unavailable, code: 'timeout');
      }
      await Future<void>.delayed(interval);
    }
  }

  static ApiFailure mapFailure(DioException error) {
    if (error.error is FormatException) return ApiFailure.incompatible;
    final data = error.response?.data;
    final code =
        data is Map<String, dynamic> && data['error'] is Map<String, dynamic>
        ? (data['error'] as Map<String, dynamic>)['code']
        : null;
    if (code == 'authentication-required') return ApiFailure.missingSession;
    if (error.response?.statusCode == 401) return ApiFailure.missingSession;
    if (error.response?.statusCode == 404) return ApiFailure.incompatible;
    if (error.type != DioExceptionType.badResponse ||
        (error.response?.statusCode ?? 0) >= 500) {
      return ApiFailure.unavailable;
    }
    return ApiFailure.rejected;
  }

  Future<ServerInfo> serverInfo() async {
    final data = await _get('v1/meta');
    try {
      return ServerInfo.fromJson(data);
    } on Object {
      throw const FormApiException(ApiFailure.incompatible);
    }
  }

  Future<PersonalSession> session() async {
    final data = await _get('v1/auth/session');
    try {
      final session = PersonalSession.fromJson(
        data['session'] as Map<String, dynamic>,
      );
      if (session.accountId.isEmpty) {
        throw const FormatException('Missing account identifier');
      }
      return session;
    } on Object {
      throw const FormApiException(ApiFailure.incompatible);
    }
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    try {
      final response = await _dio.request<Object?>(
        path,
        data: data,
        options: Options(method: method),
      );
      // A successful DELETE answers 204 without a body.
      if (response.statusCode == 204) return const {};
      if (response.data is! Map<String, dynamic>) {
        throw const FormApiException(ApiFailure.incompatible);
      }
      return response.data! as Map<String, dynamic>;
    } on DioException catch (error) {
      throw exception(error);
    }
  }

  Future<Uint8List> bytes(String path) async {
    try {
      final response = await _dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(response.data!);
    } on DioException catch (error) {
      throw exception(error);
    }
  }

  void close() => _dio.close();
}
