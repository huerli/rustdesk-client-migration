import 'dart:async';
import 'dart:io';
import 'dart:math' show max;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ByteData, compute;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:qr_code_scanner/qr_code_scanner.dart';
import 'package:zxing2/qrcode.dart';

import '../../common.dart';
import '../../common/hbbs/qr_login.dart';
import '../../common/widgets/client_palette.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../widgets/account_ui.dart';
import '../widgets/dialog.dart';
import 'qr_login_page.dart';

typedef _ScanResult = ({String text, bool gallery});

Future<void> openScanner(BuildContext context) async {
  final navigator = Navigator.of(context);
  final value = await navigator
      .push<_ScanResult>(MaterialPageRoute(builder: (_) => ScanPage()));
  if (!context.mounted || value == null) return;
  final data = value.text;
  if (isAndroid && data.startsWith(qrLoginPrefix) && !bind.isDisableAccount()) {
    await navigator
        .push<void>(MaterialPageRoute(builder: (_) => QrLoginPage(data)));
    return;
  }
  if (value.gallery && data.startsWith(bind.mainUriPrefixSync())) {
    handleUriLink(uriString: data);
    return;
  }
  if (data.startsWith('config=')) {
    try {
      final config = ServerConfig.decode(data.substring(7));
      showServerSettingsWithValue(config, gFFI.dialogManager, null);
      return;
    } catch (_) {
      showToast('Invalid QR code');
      return;
    }
  }
  showToast('Invalid QR code');
}

// The Flutter decoder runs off the UI thread. Bound the decoded bitmap for
// high-resolution photos and release the engine handles before running ZXing.
Future<String> _readGalleryCode(String path) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  final (int, int, ByteData) pixels;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    const maxEdge = 2560;
    final scale = max(descriptor.width, descriptor.height) / maxEdge;
    codec = await descriptor.instantiateCodec(
      targetWidth:
          scale > 1 ? max(1, (descriptor.width / scale).round()) : null,
      targetHeight:
          scale > 1 ? max(1, (descriptor.height / scale).round()) : null,
    );
    image = (await codec.getNextFrame()).image;
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bytes == null) throw const FormatException();
    pixels = (image.width, image.height, bytes);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
  return compute(_decodeGalleryCode, pixels);
}

String _decodeGalleryCode((int, int, ByteData) pixels) {
  final (width, height, bytes) = pixels;
  // RGBLuminanceSource gives R and B the same weight, so an Android RGBA
  // buffer can be read as little-endian words without a channel shuffle.
  final source = RGBLuminanceSource(width, height,
      bytes.buffer.asInt32List(bytes.offsetInBytes, width * height));
  return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source))).text;
}

Future<void> _removePickerCopy(File file) async {
  if (!isAndroid) return;
  try {
    // image_picker_android creates one private cache/<uuid>/<file> per pick.
    // Never remove a gallery original, a symlink, or a shared cache folder.
    final parent = file.parent;
    final guid = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    if (!guid.hasMatch(p.basename(parent.path)) ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await FileSystemEntity.type(parent.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return;
    }
    final cache = await getTemporaryDirectory();
    if (!await FileSystemEntity.identical(cache.path, parent.parent.path)) {
      return;
    }
    await file.delete();
    await parent.delete(); // Nonrecursive, only if empty.
  } catch (_) {
    // Failure to remove an OS-managed cache file must not retry a login.
    debugPrint('Could not release the temporary scanner image');
  }
}

class ScanPage extends StatefulWidget {
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> with WidgetsBindingObserver {
  static const _cameraPermission = 'android.permission.CAMERA';
  // After a denial use the settings action until the permission changes.
  // Reopening the scanner must not launch a hidden permission activity.
  static bool _cameraRequestDeclined = false;
  QRViewController? controller;
  final GlobalKey qrKey = GlobalKey(debugLabel: 'QR');
  StreamSubscription? scanSubscription;
  bool _busy = false;
  bool _cameraReady = !isAndroid;
  bool _checkingPermission = false;
  bool _opening = isAndroid;

  @override
  void initState() {
    super.initState();
    if (isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      unawaited(_checkCamera(request: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_cameraReady) {
      unawaited(_checkCamera(request: false));
    }
  }

  // The Android QR view requests CAMERA on every resume, including the
  // resume caused by a denial. Only attach it once permission is granted.
  Future<void> _checkCamera({required bool request}) async {
    if (_checkingPermission) return;
    _checkingPermission = true;
    var granted = false;
    try {
      granted = await AndroidPermissionManager.check(_cameraPermission);
      if (granted) {
        _cameraRequestDeclined = false;
      } else if (mounted && request && !_cameraRequestDeclined) {
        _cameraRequestDeclined = true;
        granted = await AndroidPermissionManager.request(_cameraPermission);
        _cameraRequestDeclined = !granted;
      }
    } catch (_) {
      // The gallery is still usable when the permission channel is unavailable.
    } finally {
      _checkingPermission = false;
      if (mounted && (_opening || _cameraReady != granted)) {
        setState(() {
          _opening = false;
          _cameraReady = granted;
        });
      }
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    if (isAndroid && controller != null) {
      controller!.pauseCamera();
    } else if (controller != null) {
      controller!.resumeCamera();
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = translate('Scan QR code');
    if (!_cameraReady) {
      final p = ClientPalette.of(context);
      return AccountActionPage(
        title: title,
        actions: _opening
            ? const []
            : [
                AccountAction(translate('Choose from gallery'),
                    icon: Icons.image_outlined, onPressed: _pickImage),
                const SizedBox(height: 8),
                AccountAction(translate('Open settings'),
                    icon: Icons.settings_outlined,
                    secondary: true,
                    onPressed: () => AndroidPermissionManager.startAction(
                        kActionApplicationDetailsSettings)),
              ],
        child: _opening
            ? const CircularProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                      color: p.recessedSurface,
                      border: Border.all(color: p.border),
                      borderRadius: BorderRadius.circular(18)),
                  child: Stack(alignment: Alignment.center, children: [
                    Icon(Icons.crop_free, size: 134, color: p.strongBorder),
                    CircleAvatar(
                      backgroundColor: p.warningBg,
                      radius: 26,
                      child: Icon(Icons.no_photography_outlined,
                          size: 24, color: p.warningFg),
                    ),
                  ]),
                ),
                const SizedBox(height: 20),
                Text(translate('Camera access is off'),
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: p.title),
                    textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                    translate(
                        'Choose a QR image from your gallery or allow camera access in system settings.'),
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 14, height: 1.55, color: p.label)),
              ]),
      );
    }
    final actions = [
      _buildImagePickerButton(),
      _buildFlashToggleButton(),
      _buildCameraSwitchButton(),
    ];
    return Scaffold(
      appBar: isAndroid
          ? accountAppBar(context, title, actions: actions)
          : AppBar(title: Text(title), actions: actions),
      body: _buildQrView(context),
    );
  }

  Widget _buildQrView(BuildContext context) {
    var scanArea = MediaQuery.of(context).size.width < 400 ||
            MediaQuery.of(context).size.height < 400
        ? 150.0
        : 300.0;
    final overlay = QrScannerOverlayShape(
      borderColor: isAndroid ? ClientPalette.accent : Colors.red,
      borderRadius: 10,
      borderLength: 30,
      borderWidth: isAndroid ? 4 : 10,
      cutOutSize: scanArea,
    );
    return QRView(
      key: qrKey,
      onQRViewCreated: _onQRViewCreated,
      overlay: overlay,
      onPermissionSet: (ctrl, p) => _onPermissionSet(context, ctrl, p),
    );
  }

  void _onQRViewCreated(QRViewController controller) {
    if (!mounted || !_cameraReady) {
      controller.dispose();
      return;
    }
    scanSubscription?.cancel();
    setState(() {
      this.controller = controller;
    });
    scanSubscription = controller.scannedDataStream.listen((scanData) {
      final code = scanData.code;
      if (code != null && !_busy && mounted) {
        _busy = true;
        _finish(code, gallery: false);
      }
    });
  }

  Future<void> _finish(String text, {required bool gallery}) async {
    await scanSubscription?.cancel();
    scanSubscription = null;
    if (!mounted) return;
    try {
      await controller?.pauseCamera();
    } catch (_) {
      debugPrint('Scanner is already closing');
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop((text: text, gallery: gallery));
    }
  }

  void _onPermissionSet(BuildContext context, QRViewController ctrl, bool p) {
    if (p || !mounted) return;
    if (!isAndroid) {
      showToast('No permission');
      return;
    }
    scanSubscription?.cancel();
    scanSubscription = null;
    controller?.dispose();
    controller = null;
    _cameraRequestDeclined = true;
    setState(() => _cameraReady = false);
  }

  Future<void> _pickImage() async {
    if (_busy) return;
    _busy = true;
    try {
      final file = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (file == null) return;
      final String code;
      try {
        if (!mounted) return;
        code = await _readGalleryCode(file.path);
      } finally {
        await _removePickerCopy(File(file.path));
      }
      if (mounted) await _finish(code, gallery: true);
    } catch (_) {
      if (mounted) showToast('No QR code found');
    } finally {
      // A cancelled pick must also release the guard without a camera stream.
      if (mounted && ModalRoute.of(context)?.isCurrent == true) _busy = false;
    }
  }

  Widget _buildImagePickerButton() {
    return IconButton(
      color: isAndroid ? null : Colors.white,
      tooltip: translate('Choose from gallery'),
      icon: Icon(Icons.image_search),
      iconSize: isAndroid ? 23 : 32,
      onPressed: _pickImage,
    );
  }

  Widget _buildFlashToggleButton() {
    return IconButton(
      color: isAndroid ? null : Colors.yellow,
      tooltip: translate('Flashlight'),
      icon: Icon(Icons.flash_on),
      iconSize: isAndroid ? 23 : 32,
      onPressed: () async {
        await controller?.toggleFlash();
      },
    );
  }

  Widget _buildCameraSwitchButton() {
    return IconButton(
      color: isAndroid ? null : Colors.white,
      tooltip: translate('Switch camera'),
      icon: Icon(Icons.switch_camera),
      iconSize: isAndroid ? 23 : 32,
      onPressed: () async {
        await controller?.flipCamera();
      },
    );
  }

  @override
  void dispose() {
    if (isAndroid) WidgetsBinding.instance.removeObserver(this);
    scanSubscription?.cancel();
    controller?.dispose();
    super.dispose();
  }
}
