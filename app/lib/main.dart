import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'dart:async';

import 'bbb_ble_service.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BBB Controller',
      theme: ThemeData(primarySwatch: Colors.blue),
      home: const BBBController(),
    );
  }
}

class BBBController extends StatefulWidget {
  const BBBController({super.key});

  @override
  BBBControllerState createState() => BBBControllerState();
}

class BBBControllerState extends State<BBBController> {
  final BbbBleService _ble = BbbBleService();
  StreamSubscription<BluetoothAdapterState>? _adapterStateSubscription;
  StreamSubscription<List<BbbScanResult>>? _scanSubscription;
  StreamSubscription<String>? _responseSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;

  bool isScanning = false;
  bool isConnected = false;
  bool isConnecting = false;
  List<BluetoothDevice> devicesList = [];
  double pwmValue = 0;
  double turnValue = 0;
  Map<String, int> deviceRSSIMap = {};
  String rssiValue = '';

  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;
  bool _isBluetoothReady = false;

  int _mtu = 23; // Default BLE MTU
  String lastResponse = '';
  List<String> responseHistory = [];

  @override
  void initState() {
    super.initState();
    _initBluetooth();
  }

  @override
  void dispose() {
    debugPrint('🗑️ Disposing widget...');
    _adapterStateSubscription?.cancel();
    _scanSubscription?.cancel();
    _responseSubscription?.cancel();
    _connectionSubscription?.cancel();
    _ble.dispose();
    super.dispose();
  }

  Future<void> _initBluetooth() async {
    debugPrint('🔵 Initializing Bluetooth...');
    await _ble.requestPermissions();

    _adapterStateSubscription = _ble.adapterState.listen((state) {
      if (!mounted) return;
      debugPrint('🔵 Bluetooth adapter state changed: $state');
      setState(() {
        _adapterState = state;
        _isBluetoothReady = (state == BluetoothAdapterState.on);
      });
    });

    _scanSubscription = _ble.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        devicesList = results.map((result) => result.device).toSet().toList();
        for (final result in results) {
          deviceRSSIMap[result.device.remoteId.toString()] = result.rssi;
        }
      });
    });

    _responseSubscription = _ble.responses.listen((response) {
      if (!mounted) return;
      setState(() {
        lastResponse = response;
        responseHistory.insert(
          0,
          '${DateTime.now().toString().substring(11, 19)}: $response',
        );
        if (responseHistory.length > 10) {
          responseHistory.removeLast();
        }
        if (lastResponse.startsWith('RSSI') && lastResponse.contains(': ')) {
          rssiValue = lastResponse.split(': ')[1];
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('BBB: $response, RSSI: $rssiValue'),
          duration: const Duration(seconds: 2),
          backgroundColor: Colors.green[700],
        ),
      );
    });

    _connectionSubscription = _ble.connectionState.listen((state) {
      if (!mounted) return;
      if (state == BluetoothConnectionState.disconnected &&
          !_ble.isDisconnecting &&
          isConnected) {
        _resetState();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('⚠️ Device disconnected unexpectedly'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    });

    if (!mounted) return;
    if (Theme.of(context).platform == TargetPlatform.iOS) {
      await _initBluetoothIOS();
    }

    // Fallback: on macOS the adapter state stream may stay at `unknown`
    // even though Bluetooth is functional. Mark it ready after a short
    // delay so initialization completes instead of staying stuck.
    if (!mounted) return;
    if (!_isBluetoothReady) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!mounted) return;
      if (!_isBluetoothReady && _adapterState != BluetoothAdapterState.off) {
        debugPrint('🔵 Bluetooth initialization fallback: marking ready');
        setState(() {
          _isBluetoothReady = true;
        });
      }
    }
  }

  Future<void> _initBluetoothIOS() async {
    debugPrint('📱 iOS/iPadOS Bluetooth initialization');
    try {
      await Future.delayed(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('❌ iOS Bluetooth init error: $e');
    }
  }

  Future<void> scanForDevices() async {
    if (isScanning) return;

    if (!_isBluetoothReady) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Bluetooth is still initializing. Please wait a moment.'),
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }

    setState(() {
      isScanning = true;
      devicesList.clear();
      deviceRSSIMap.clear();
    });

    try {
      await _ble.scanForDevices();

      if (!mounted) return;

      if (devicesList.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'No Auto BBB devices found. Ensure device is on and nearby.'),
            duration: Duration(seconds: 3),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Found ${devicesList.length} Auto BBB device(s)'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('❌ Scan error: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Scan failed: $e')),
      );
    } finally {
      setState(() => isScanning = false);
    }
  }

  Future<void> connectToDevice(BluetoothDevice device) async {
    if (isConnecting) return;

    setState(() => isConnecting = true);
    try {
      await _ble.connect(device);
      if (!mounted) return;
      setState(() {
        isConnected = true;
        isConnecting = false;
        _mtu = _ble.mtu;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('🎉 Connected! RX:✓ TX:✓'),
          backgroundColor: Colors.green,
        ),
      );
    } on BbbBleException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('❌ $error')),
      );
      setState(() => isConnecting = false);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Connection failed: $error')),
      );
      setState(() => isConnecting = false);
    }
  }

  Future<void> sendCommand(String command) async {
    try {
      await _ble.sendCommand(command);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✅ Sent: $command'),
          duration: const Duration(seconds: 1),
        ),
      );
    } on BbbBleException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('❌ $error')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('❌ Send failed: $error')),
      );
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      isConnected = false;
      isConnecting = false;
    });
    await _ble.disconnect();
    _resetState();
  }

  void _resetState() {
    debugPrint('🔄 Resetting connection state...');

    if (mounted) {
      setState(() {
        isConnected = false;
        isConnecting = false;
        pwmValue = 0;
        turnValue = 0;
        // Don't clear devicesList - keep scan results for reconnection
        // devicesList.clear();
        lastResponse = '';
        responseHistory.clear();
      });
    }
    debugPrint('✅ State reset complete');
  }

  String _getRSSIStrength(int rssi) {
    if (rssi >= -50) return '📶 Excellent';
    if (rssi >= -60) return '📶 Very Good';
    if (rssi >= -70) return '📡 Good';
    if (rssi >= -80) return '📡 Fair';
    if (rssi >= -90) return '📉 Weak';
    return '⚠️ Very Weak';
  }

  Color _getRSSIColor(int rssi) {
    if (rssi >= -50) return Colors.green;
    if (rssi >= -60) return Colors.lightGreen;
    if (rssi >= -70) return Colors.blue;
    if (rssi >= -80) return Colors.orange;
    if (rssi >= -90) return Colors.deepOrange;
    return Colors.red;
  }

  String _getBluetoothStateMessage() {
    if (_isBluetoothReady) {
      return 'BlueTooth Intioilization Done';
    }
    switch (_adapterState) {
      case BluetoothAdapterState.on:
        return 'Bluetooth is ON - Ready to scan';
      case BluetoothAdapterState.off:
        return 'Bluetooth is OFF - Please enable in Settings';
      case BluetoothAdapterState.unknown:
        return 'Bluetooth Initializing...';
      default:
        return 'Bluetooth Status';
    }
  }

  Color _getBluetoothStateColor() {
    switch (_adapterState) {
      case BluetoothAdapterState.on:
        return Colors.green[100]!;
      case BluetoothAdapterState.off:
        return Colors.orange[100]!;
      default:
        return Colors.blue[100]!;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Auto BBB Controller'),
        backgroundColor: Colors.blue,
        actions: [
          if (isConnected)
            IconButton(
              icon: const Icon(Icons.bluetooth_disabled),
              onPressed: _disconnect,
              tooltip: 'Disconnect',
            ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            // Bluetooth Status Banner
            Container(
              padding: const EdgeInsets.all(16),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: _getBluetoothStateColor(),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    _isBluetoothReady
                        ? Icons.bluetooth
                        : Icons.bluetooth_disabled,
                    color: _isBluetoothReady ? Colors.green : Colors.orange,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _getBluetoothStateMessage(),
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),

            // Connection Status
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isConnected
                    ? Colors.green[100]
                    : (isConnecting ? Colors.orange[100] : Colors.red[100]),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    isConnected
                        ? Icons.bluetooth_connected
                        : (isConnecting
                            ? Icons.bluetooth_searching
                            : Icons.bluetooth_disabled),
                    color: isConnected
                        ? Colors.green
                        : (isConnecting ? Colors.orange : Colors.red),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isConnected
                          ? 'Connected (MTU: $_mtu) RSSI: $rssiValue dBm'
                          : (isConnecting ? 'Connecting...' : 'Not Connected'),
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Scan Button
            if (!isConnected && !isConnecting) ...[
              ElevatedButton(
                onPressed: isScanning ? null : scanForDevices,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isScanning)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    const SizedBox(width: 8),
                    Text(isScanning ? 'Scanning...' : 'Scan for Auto BBB'),
                  ],
                ),
              ),
              if (devicesList.isNotEmpty)
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.only(top: 16),
                    child: Column(
                      children: [
                        const Text(
                          'Found Auto BBB Devices:',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: ListView.builder(
                            itemCount: devicesList.length,
                            itemBuilder: (context, index) {
                              final device = devicesList[index];
                              final rssi =
                                  deviceRSSIMap[device.remoteId.toString()] ??
                                      0;

                              return Card(
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                child: ListTile(
                                  leading: const Icon(Icons.bluetooth,
                                      color: Colors.blue),
                                  title: Text(
                                    device.platformName.isEmpty
                                        ? 'Auto BBB Device'
                                        : device.platformName,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  subtitle: Text(
                                    'RSSI: $rssi dBm ${_getRSSIStrength(rssi)}',
                                    style: TextStyle(
                                      color: _getRSSIColor(rssi),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  trailing: isConnecting
                                      ? const CircularProgressIndicator()
                                      : const Icon(Icons.chevron_right,
                                          color: Colors.blue),
                                  onTap: () => connectToDevice(device),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],

            // Control Buttons (only show when connected)
            if (isConnected) ...[
              // Display last response from BBB
              if (lastResponse.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.green[50],
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.green),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.message, color: Colors.green),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'BBB: $lastResponse',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.green[900],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 10),
              const Text('Auto BBB Motor Control',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.blue)),
              const SizedBox(height: 20),

              const SizedBox(height: 30),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ElevatedButton(
                    onPressed: () => sendCommand("illumination 1"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('LAMPS',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  ElevatedButton(
                    onPressed: () => sendCommand("status"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color.fromARGB(255, 0, 30, 255),
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('STATUS'),
                  ),
                ],
              ),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Text('Acceleration: ${pwmValue.round()}%',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 10, width: 5),
                      VerticalSlider(
                        value: pwmValue,
                        min: 0,
                        max: 100,
                        quarterTurns: 3,
                        thickness: 30,
                        onChanged: (value) {
                          setState(() => pwmValue = value);
                          if (value < 50) {
                            sendCommand("reverse");
                          } else if (value >= 50) {
                            sendCommand("forward ${value.round()}");
                          }
                        },
                        onChangeEnd: (value) {
                          double zeroValue = 50;
                          setState(() => pwmValue = zeroValue);
                          value = 0;
                          sendCommand("forward ${value.round()}");
                          debugPrint('Stop on $value');
                        },
                        activeColor: Colors.blue,
                      ),
                    ],
                  ),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Text('Turning: ${turnValue.round()}%',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 10, width: 5),
                      VerticalSlider(
                        value: turnValue,
                        min: 0,
                        max: 100,
                        quarterTurns: 0,
                        thickness: 30,
                        onChanged: (value) {
                          setState(() => turnValue = value);
                          if (value < 50) {
                            sendCommand(
                                "turn_left ${(50 - value.round()) * 2}");
                          } else if (value > 50) {
                            sendCommand(
                                "turn_right ${(value.round() - 50) * 2}");
                          } else {
                            sendCommand("turn_dummy");
                          }
                        },
                        onChangeEnd: (value) {
                          double zeroValue = 50;
                          setState(() => turnValue = zeroValue);
                          sendCommand("turn_end");
                          debugPrint('Ended change on $turnValue');
                        },
                        activeColor: Colors.blue,
                      ),
                      const SizedBox(height: 10),
                      Text('${pwmValue.round()}%'),
                    ],
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class VerticalSlider extends StatelessWidget {
  final double value;
  final double min;
  final double max;
  final int divisions;
  final int quarterTurns;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final double thickness;
  final Color activeColor;
  final Color inactiveColor;

  const VerticalSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 100.0,
    this.divisions = 100,
    this.quarterTurns = 0,
    this.thickness = 100.0,
    this.activeColor = Colors.blue,
    this.inactiveColor = Colors.grey,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: thickness + 100, // Extra space for thumb
      height: 200,
      child: RotatedBox(
        quarterTurns: quarterTurns,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: thickness,
            trackShape: _CustomTrackShape(thickness: thickness),
            thumbShape: RoundSliderThumbShape(
              enabledThumbRadius: thickness / 2 + 5,
            ),
            overlayShape: RoundSliderOverlayShape(
              overlayRadius: thickness / 2 + 10,
            ),
            activeTrackColor: activeColor,
            inactiveTrackColor: inactiveColor,
            thumbColor: activeColor,
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
      ),
    );
  }
}

// Custom track shape for better control
class _CustomTrackShape extends RoundedRectSliderTrackShape {
  final double thickness;

  _CustomTrackShape({required this.thickness});

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = thickness;
    final double trackLeft = offset.dx;
    final double trackTop =
        offset.dy + (parentBox.size.height - trackHeight) / 2;
    final double trackWidth = parentBox.size.width;
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }
}
