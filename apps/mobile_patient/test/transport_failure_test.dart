import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';

DioException failure(
    {int? status,
    Object? body,
    DioExceptionType type = DioExceptionType.badResponse}) {
  final options = RequestOptions(path: '/api/v1/doctors', method: 'GET');
  return DioException(
      requestOptions: options,
      type: type,
      response: status == null
          ? null
          : Response(requestOptions: options, statusCode: status, data: body));
}

void main() {
  test('proxy-generated 502/503/504 are transport failures', () {
    expect(transportFailureKind(failure(status: 502, body: '')), 'GATEWAY_502');
    expect(transportFailureKind(failure(status: 503, body: '<html>')),
        'GATEWAY_503');
    expect(transportFailureKind(failure(status: 504)), 'GATEWAY_504');
  });

  test('errors the backend answered itself are not re-reported', () {
    final envelope = {
      'error': {'code': 'SERVICE_OVERLOADED', 'message': 'busy'}
    };
    expect(transportFailureKind(failure(status: 503, body: envelope)), isNull);
    expect(transportFailureKind(failure(status: 500, body: '')), isNull);
    expect(transportFailureKind(failure(status: 404, body: '')), isNull);
  });

  test('timeouts are transport failures; offline is not', () {
    for (final type in [
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.sendTimeout,
    ]) {
      expect(transportFailureKind(failure(type: type)), 'CLIENT_TIMEOUT');
    }
    expect(
        transportFailureKind(failure(type: DioExceptionType.connectionError)),
        isNull);
  });
}
