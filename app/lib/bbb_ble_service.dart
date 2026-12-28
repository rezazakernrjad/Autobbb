import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

class BbbScanResult {
  const BbbScanResult({
    required this.device,
    required this.rssi,
  });

  final BluetoothDevice device;
  final int rssi;
}

class BbbBleException implements Exception {
  const BbbBleException(this.message);

  final String message;

  @override
  String toString() => message;
}

class BbbBleService {
  static const String serviceUuid = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E';
  static const String rxUuid = '6E400002-B5A3-F393-E0A9-E50E24DCCA9E';
  static const String txUuid = '6E400003-B5A3-F393-E0A9-E50E24DCCA9E';

  final StreamController<List<BbbScanResult>> _scanResultsController =
      StreamController<List<BbbScanResult>>.broadcast();
  final StreamController<String> _responseController =
      StreamController<String>.broadcast();
  final StreamController<BluetoothConnectionState> _connectionController =
      StreamController<BluetoothConnectionState>.broadcast();

  StreamSubscription<List<ScanResult>>? _platformScanSubscription;
  StreamSubscription<List<int>>? _txSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;

  BluetoothDevice? _connectedDevice;
  BluetoothCharacteristic? _rxCharacteristic;
  BluetoothCharacteristic? _txCharacteristic;
  bool _isConnected = false;
  bool _isDisconnecting = false;
  int _mtu = 23;

  final Map<String, BbbScanResult> _scanResults = {};

  Stream<BluetoothAdapterState> get adapterState =>
      FlutterBluePlus.adapterState;
  Stream<List<BbbScanResult>> get scanResults => _scanResultsController.stream;
  Stream<String> get responses => _responseController.stream;
  Stream<BluetoothConnectionState> get connectionState =>
      _connectionController.stream;

  BluetoothDevice? get connectedDevice => _connectedDevice;
  bool get isConnected => _isConnected;
  bool get isDisconnecting => _isDisconnecting;
  int get mtu => _mtu;

  Future<void> requestPermissions() async {
    debugPrint('Requesting Bluetooth permissions...');
    try {
      await Permission.bluetooth.request();
      await Permission.bluetoothScan.request();
      await Permission.bluetoothConnect.request();
      await Permission.locationWhenInUse.request();
    } on MissingPluginException {
      // permission_handler has no platform implementation on macOS;
      // Bluetooth permissions are declared via Info.plist entitlements instead.
      debugPrint('⚠️ permission_handler not available on this platform');
    }
  }

  Future<void> scanForDevices(
      {Duration timeout = const Duration(seconds: 6)}) async {
    _scanResults.clear();
    _scanResultsController.add(const []);

    await FlutterBluePlus.startScan(timeout: timeout);
    await _platformScanSubscription?.cancel();
    _platformScanSubscription = FlutterBluePlus.scanResults.listen((results) {
      for (final result in results) {
        final name = result.device.platformName;
        if (name.isNotEmpty && name.toLowerCase().contains('bbb')) {
          final scanResult = BbbScanResult(
            device: result.device,
            rssi: result.rssi,
          );
          _scanResults[result.device.remoteId.toString()] = scanResult;
        }
      }
      _scanResultsController.add(_scanResults.values.toList());
    });

    await Future<void>.delayed(timeout);
    await stopScan();
  }

  Future<void> stopScan() async {
    await FlutterBluePlus.stopScan();
    await _platformScanSubscription?.cancel();
    _platformScanSubscription = null;
  }

  Future<void> connect(BluetoothDevice device) async {
    if (_connectedDevice != null && _connectedDevice != device) {
      await disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    final currentState = await device.connectionState.first;
    if (currentState == BluetoothConnectionState.connected) {
      await device.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    await device.connect(
      timeout: const Duration(seconds: 15),
      autoConnect: false,
    );

    final verifyState =
        await device.connectionState.first.timeout(const Duration(seconds: 2));
    if (verifyState != BluetoothConnectionState.connected) {
      throw const BbbBleException('Device did not establish a connection');
    }

    await _connectionSubscription?.cancel();
    _connectionSubscription = device.connectionState.listen((state) {
      _connectionController.add(state);
      if (state == BluetoothConnectionState.disconnected) {
        if (!_isDisconnecting) {
          _resetConnectionState();
        }
      }
    });

    _connectedDevice = device;

    try {
      final mtu = await device.mtu.first;
      debugPrint('Current MTU: $mtu');
      await device.requestMtu(512);
      _mtu = await device.mtu.first;
      debugPrint('New MTU: $_mtu');
    } catch (error) {
      debugPrint('MTU request failed: $error');
    }

    await Future<void>.delayed(const Duration(seconds: 6));

    final connectionState = await device.connectionState.first;
    if (connectionState != BluetoothConnectionState.connected) {
      throw const BbbBleException(
        'Device disconnected before service discovery',
      );
    }

    await _discoverServicesWithRetry(device);
  }

  Future<void> _discoverServicesWithRetry(BluetoothDevice device) async {
    const retries = 5;

    for (var attempt = 0; attempt < retries; attempt++) {
      try {
        if (attempt > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }

        final state = await device.connectionState.first
            .timeout(const Duration(seconds: 2));
        if (state != BluetoothConnectionState.connected) {
          throw BbbBleException('Device not connected (state: $state)');
        }

        final services = await device.discoverServices();
        bool serviceFound = false;
        bool rxFound = false;
        bool txFound = false;

        for (final service in services) {
          if (service.uuid.toString().toUpperCase() ==
              serviceUuid.toUpperCase()) {
            serviceFound = true;

            for (final characteristic in service.characteristics) {
              final characteristicUuid =
                  characteristic.uuid.toString().toUpperCase();

              if (characteristicUuid == rxUuid.toUpperCase()) {
                _rxCharacteristic = characteristic;
                rxFound = true;
              }

              if (characteristicUuid == txUuid.toUpperCase()) {
                _txCharacteristic = characteristic;
                txFound = true;
              }
            }
            break;
          }
        }

        if (!serviceFound) {
          await disconnect();
          throw const BbbBleException(
            'BBB service not found. Check UUIDs.',
          );
        }
        if (!rxFound) {
          await disconnect();
          throw const BbbBleException('RX characteristic not found');
        }

        _isConnected = true;

        if (txFound) {
          await _subscribeToResponses();
        } else {
          debugPrint('TX characteristic not found - no responses from BBB');
        }

        await Future<void>.delayed(const Duration(milliseconds: 500));
        return;
      } catch (error) {
        if (attempt < retries - 1) {
          await Future<void>.delayed(const Duration(seconds: 1));
          continue;
        }
        await disconnect();
        if (error is BbbBleException) rethrow;
        throw BbbBleException(
          'Service discovery failed after $retries attempts: $error',
        );
      }
    }
  }

  Future<void> _subscribeToResponses() async {
    if (_txCharacteristic == null) return;

    await _txCharacteristic!.setNotifyValue(true);
    await _txSubscription?.cancel();
    _txSubscription = _txCharacteristic!.lastValueStream.listen(
      (value) {
        if (value.isEmpty) return;

        try {
          final response = utf8.decode(value);
          debugPrint('Response from BBB: "$response"');
          _responseController.add(response);
        } catch (error) {
          debugPrint('Failed to decode BBB response: $error');
        }
      },
      onError: (Object error) {
        debugPrint('TX subscription error: $error');
      },
    );

    await sendCommand('illumination 2');
  }

  Future<void> sendCommand(String command) async {
    if (!_isConnected || _rxCharacteristic == null) {
      throw const BbbBleException('Not connected to device');
    }

    final bytes = utf8.encode('$command\n');
    if (bytes.length > (_mtu - 3)) {
      throw const BbbBleException('Command too long');
    }
    if (!_rxCharacteristic!.properties.writeWithoutResponse) {
      throw const BbbBleException(
        'Device does not support required write mode',
      );
    }

    const maxChunkSize = 20;
    for (var i = 0; i < bytes.length; i += maxChunkSize) {
      final end =
          i + maxChunkSize < bytes.length ? i + maxChunkSize : bytes.length;
      await _rxCharacteristic!.write(
        bytes.sublist(i, end),
        withoutResponse: true,
      );

      if (end < bytes.length) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  Future<void> disconnect() async {
    _isDisconnecting = true;

    if (_connectedDevice == null && !_isConnected) {
      _resetConnectionState();
      _isDisconnecting = false;
      return;
    }

    await _connectionSubscription?.cancel();
    _connectionSubscription = null;

    if (_txCharacteristic != null) {
      try {
        await _txCharacteristic!.setNotifyValue(false).timeout(
              const Duration(seconds: 1),
            );
      } on TimeoutException {
        debugPrint('Disable notifications timeout');
      } catch (error) {
        debugPrint('Error disabling notifications: $error');
      }
    }

    await _txSubscription?.cancel();
    _txSubscription = null;

    await Future<void>.delayed(const Duration(milliseconds: 200));

    try {
      await _connectedDevice?.disconnect().timeout(
            const Duration(seconds: 2),
          );
    } on TimeoutException {
      debugPrint('Disconnect timeout - forcing cleanup');
    } catch (error) {
      debugPrint('Disconnect error: $error');
    }

    _resetConnectionState();
    _isDisconnecting = false;
  }

  void _resetConnectionState() {
    _rxCharacteristic = null;
    _txCharacteristic = null;
    _connectedDevice = null;
    _isConnected = false;
    _isDisconnecting = false;
    _mtu = 23;

    _txSubscription?.cancel();
    _txSubscription = null;
  }

  Future<void> dispose() async {
    await stopScan();
    await _connectionSubscription?.cancel();
    await _txSubscription?.cancel();
    if (_connectedDevice != null) {
      await _connectedDevice!.disconnect();
    }
    await _scanResultsController.close();
    await _responseController.close();
    await _connectionController.close();
  }
}
