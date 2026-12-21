import 'package:flutter/material.dart';
import 'package:flutter_gpu_texture_renderer/flutter_gpu_texture_renderer.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:get/get.dart';

import '../../common.dart';
import './platform_model.dart';

import 'package:texture_rgba_renderer/texture_rgba_renderer.dart'
    if (dart.library.html) 'package:flutter_hbb/web/texture_rgba_renderer.dart';

class _PixelbufferTexture {
  int _textureKey = -1;
  int _display = 0;
  SessionID? _sessionId;
  bool _destroying = false;
  int? _id;

  final textureRenderer = TextureRgbaRenderer();

  int get display => _display;

  create(int d, SessionID sessionId, FFI ffi) {
    _display = d;
    _textureKey = bind.getNextTextureKey();
    _sessionId = sessionId;

    textureRenderer.createTexture(_textureKey).then((id) async {
      _id = id;
      if (id != -1 && !_destroying && _textureKey != -1) {
        final ptr = await textureRenderer.getTexturePtr(_textureKey);
        // A display switch may already have replaced this texture.
        if (_destroying || _textureKey == -1 || ptr == 0) return;
        ffi.textureModel.setRgbaTextureId(display: d, id: id);
        platformFFI.registerPixelbufferTexture(sessionId, display, ptr);
        debugPrint(
            "create pixelbuffer texture: peerId: ${ffi.id} display:$_display, textureId:$id, texturePtr:$ptr");
      }
    });
  }

  Future<void> destroy(bool unregisterTexture) async {
    if (!_destroying && _textureKey != -1 && _sessionId != null) {
      _destroying = true;
      if (unregisterTexture) {
        platformFFI.registerPixelbufferTexture(_sessionId!, display, 0);
        // sleep for a while to avoid the texture is used after it's unregistered.
        await Future.delayed(Duration(milliseconds: 100));
      }
      await textureRenderer.closeTexture(_textureKey);
      _textureKey = -1;
      _destroying = false;
      debugPrint(
          "destroy pixelbuffer texture: display:$_display, textureId:$_id");
    }
  }
}

class _GpuTexture {
  int? _textureId;
  late final SessionID _sessionId;
  final support = bind.mainHasGpuTextureRender();
  bool _closed = false;
  bool _reportedFailure = false;
  Future<void>? _registration;
  late final int _display;

  final gpuTextureRenderer = FlutterGpuTextureRenderer();

  Future<void> create(int d, SessionID sessionId, FFI ffi) =>
      _registration ??= _register(d, sessionId, ffi);

  Future<void> _register(int d, SessionID sessionId, FFI ffi) async {
    if (!support || _closed) return;
    _sessionId = sessionId;
    _display = d;
    // The registering future owns the texture until the output is ready.
    // Closing a tab during either await must not resurrect its display.
    int? pending;
    try {
      final id = await gpuTextureRenderer.registerTexture();
      pending = id;
      if (_closed || id == null || id < 0) return;
      final output = await gpuTextureRenderer.output(id);
      if (_closed || output == null || output == 0) return;
      ffi.textureModel.setGpuTextureId(display: d, id: id);
      platformFFI.registerGpuTexture(sessionId, d, output);
      _textureId = id;
      pending = null;
    } catch (err) {
      debugPrint('Failed to register GPU texture: $err');
    } finally {
      if (!_closed && _textureId == null) {
        try {
          platformFFI.gpuTextureRegistrationFailed(sessionId, d);
          _reportedFailure = true;
        } catch (err) {
          debugPrint('Failed to report GPU registration error: $err');
        }
      }
      // Release any ID returned before cancellation or an output failure.
      if (pending != null) await _release(pending);
    }
  }

  Future<void> _release(int id) async {
    try {
      await gpuTextureRenderer.unregisterTexture(id);
    } catch (err) {
      debugPrint('Failed to release GPU texture: $err');
    }
  }

  Future<void> destroy(bool unregisterTexture) async {
    if (_closed) return;
    _closed = true;
    final id = _textureId;
    _textureId = null;
    if (id == null && !_reportedFailure) return;
    try {
      if (unregisterTexture) {
        platformFFI.registerGpuTexture(_sessionId, _display, 0);
      }
    } finally {
      // The native output retains its callback until Flutter unregisters it.
      if (id != null) await _release(id);
    }
  }
}

class _Control {
  RxInt textureID = (-1).obs;

  int _rgbaTextureId = -1;
  int get rgbaTextureId => _rgbaTextureId;
  int _gpuTextureId = -1;
  int get gpuTextureId => _gpuTextureId;
  bool _isGpuTexture = false;
  bool get isGpuTexture => _isGpuTexture;

  setTextureType({bool gpuTexture = false}) {
    _isGpuTexture = gpuTexture;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setRgbaTextureId(int id) {
    _rgbaTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setGpuTextureId(int id) {
    _gpuTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }
}

class TextureModel {
  final WeakReference<FFI> parent;
  final Map<int, _Control> _control = {};
  final Map<int, _PixelbufferTexture> _pixelbufferRenderTextures = {};
  final Map<int, _GpuTexture> _gpuRenderTextures = {};

  TextureModel(this.parent);

  // A forced subwindow close can destroy the engine before widget disposal.
  // Start unregistering every live tab while its method channel is still up.
  static Future<void> prepareWindowClose(Iterable<String> tabs) async {
    await Future.wait<void>([
      for (final id in tabs)
        if (Get.isRegistered<FFI>(tag: id))
          Get.find<FFI>(tag: id).textureModel.onRemotePageDispose(true),
    ]);
  }

  setTextureType({required int display, required bool gpuTexture}) {
    debugPrint("setTextureType: display=$display, isGpuTexture=$gpuTexture");
    ensureControl(display);
    _control[display]?.setTextureType(gpuTexture: gpuTexture);
    // For versions that do not support multiple displays, the display parameter is always 0, need set type of current display
    final ffi = parent.target;
    if (ffi == null) return;
    if (!ffi.ffiModel.pi.isSupportMultiDisplay) {
      final currentDisplay = CurrentDisplayState.find(ffi.id).value;
      if (currentDisplay != display) {
        debugPrint(
            "setTextureType: currentDisplay=$currentDisplay, isGpuTexture=$gpuTexture");
        ensureControl(currentDisplay);
        _control[currentDisplay]?.setTextureType(gpuTexture: gpuTexture);
      }
    }
  }

  setRgbaTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setRgbaTextureId(id);
  }

  setGpuTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setGpuTextureId(id);
  }

  RxInt getTextureId(int display) {
    ensureControl(display);
    return _control[display]!.textureID;
  }

  updateCurrentDisplay(int curDisplay) {
    if (isWeb) return;
    final ffi = parent.target;
    if (ffi == null) return;
    tryCreateTexture(int idx) {
      if (!_pixelbufferRenderTextures.containsKey(idx)) {
        final renderTexture = _PixelbufferTexture();
        _pixelbufferRenderTextures[idx] = renderTexture;
        renderTexture.create(idx, ffi.sessionId, ffi);
      }
      if (!_gpuRenderTextures.containsKey(idx)) {
        final renderTexture = _GpuTexture();
        _gpuRenderTextures[idx] = renderTexture;
        renderTexture.create(idx, ffi.sessionId, ffi);
      }
    }

    tryRemoveTexture(int idx) {
      _control.remove(idx);
      if (_pixelbufferRenderTextures.containsKey(idx)) {
        _pixelbufferRenderTextures[idx]!.destroy(true);
        _pixelbufferRenderTextures.remove(idx);
      }
      if (_gpuRenderTextures.containsKey(idx)) {
        _gpuRenderTextures[idx]!.destroy(true);
        _gpuRenderTextures.remove(idx);
      }
    }

    if (curDisplay == kAllDisplayValue) {
      final displays = ffi.ffiModel.pi.getCurDisplays();
      for (var i = 0; i < displays.length; i++) {
        tryCreateTexture(i);
      }
    } else {
      tryCreateTexture(curDisplay);
      for (var i = 0; i < ffi.ffiModel.pi.displays.length; i++) {
        if (i != curDisplay) {
          tryRemoveTexture(i);
        }
      }
    }
  }

  Future<void> onRemotePageDispose(bool closeSession) async {
    final gpu = _gpuRenderTextures.values.toList();
    final pixels = _pixelbufferRenderTextures.values.toList();
    _gpuRenderTextures.clear();
    _pixelbufferRenderTextures.clear();
    _control.clear();
    await Future.wait<void>([
      for (final texture in gpu) texture.destroy(closeSession),
      for (final texture in gpu)
        if (texture._registration != null) texture._registration!,
      for (final texture in pixels) texture.destroy(closeSession),
    ]);
  }

  Future<void> onViewCameraPageDispose(bool closeSession) =>
      onRemotePageDispose(closeSession);

  ensureControl(int display) {
    var ctl = _control[display];
    if (ctl == null) {
      ctl = _Control();
      _control[display] = ctl;
    }
  }
}
