use std::{
    collections::{HashMap, HashSet},
    ffi::c_void,
    sync::{Arc, Mutex},
};

use crate::{
    codec::{enable_vram_option, EncoderApi, EncoderCfg},
    hwcodec::HwCodecConfig,
    AdapterDevice, CodecFormat, EncodeInput, EncodeYuvFormat, Pixfmt,
};
use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames, VideoFrame};
use hbb_common::{
    anyhow::{anyhow, bail, Context},
    bytes::Bytes,
    log, ResultType,
};
pub use hwcodec::common::Driver;
use hwcodec::{
    common::{DataFormat, MAX_GOP},
    vram::{
        decode::{self, DecodeFrame, Decoder},
        encode::{self, EncodeFrame, Encoder},
        Available, DecodeContext, DynamicContext, EncodeContext, FeatureContext,
    },
};

#[cfg(test)]
mod repeat_tests;

// https://www.reddit.com/r/buildapc/comments/d2m4ny/two_graphics_cards_two_monitors/
// https://www.reddit.com/r/techsupport/comments/t2v9u6/dual_monitor_setup_with_dual_gpu/
// https://cybersided.com/two-monitors-two-gpus/
// https://learn.microsoft.com/en-us/windows/win32/api/d3d12/nf-d3d12-id3d12device-getadapterluid#remarks
lazy_static::lazy_static! {
    static ref ENOCDE_NOT_USE: Arc<Mutex<HashMap<String, bool>>> = Default::default();
    static ref FALLBACK_GDI_DISPLAYS: Arc<Mutex<HashSet<String>>> = Default::default();
}

#[derive(Debug, Clone)]
pub struct VRamEncoderConfig {
    pub device: AdapterDevice,
    pub width: usize,
    pub height: usize,
    pub quality: f32,
    pub feature: FeatureContext,
    pub keyframe_interval: Option<usize>,
}

pub struct VRamEncoder {
    encoder: Encoder,
    pub format: DataFormat,
    ctx: EncodeContext,
    bitrate: u32,
}

impl VRamEncoder {
    pub(crate) fn new_with_fps(cfg: EncoderCfg, fps: i32) -> ResultType<Self> {
        match cfg {
            EncoderCfg::VRAM(config) => {
                let bitrate = Self::bitrate(
                    config.feature.data_format,
                    config.width,
                    config.height,
                    config.quality,
                );
                let gop = config.keyframe_interval.unwrap_or(MAX_GOP as _) as i32;
                let ctx = EncodeContext {
                    f: config.feature.clone(),
                    d: DynamicContext {
                        device: Some(config.device.device),
                        width: config.width as _,
                        height: config.height as _,
                        kbitrate: bitrate as _,
                        framerate: fps,
                        gop,
                    },
                };
                match Encoder::new(ctx.clone()) {
                    Ok(encoder) => Ok(VRamEncoder {
                        encoder,
                        ctx,
                        format: config.feature.data_format,
                        bitrate,
                    }),
                    Err(_) => Err(anyhow!(format!("Failed to create encoder"))),
                }
            }
            _ => Err(anyhow!("encoder type mismatch")),
        }
    }
}

impl EncoderApi for VRamEncoder {
    fn new(cfg: EncoderCfg, _i444: bool) -> ResultType<Self> {
        Self::new_with_fps(cfg, crate::hwcodec::DEFAULT_FPS)
    }

    fn encode_to_message(
        &mut self,
        frame: EncodeInput,
        ms: i64,
    ) -> ResultType<base::message_proto::VideoFrame> {
        #[cfg(all(windows, feature = "vram"))]
        let repeated = matches!(&frame, EncodeInput::Repeat);
        #[cfg(not(all(windows, feature = "vram")))]
        let repeated = false;
        let (texture, rotation) = if repeated {
            (std::ptr::null_mut(), 0)
        } else {
            frame.texture()?
        };
        if rotation != 0 {
            // to-do: support rotation
            // Both the encoder and display(w,h) information need to be changed.
            bail!("rotation not supported");
        }
        let mut vf = VideoFrame::new();
        let result = if repeated {
            self.encode_repeat(ms)
        } else {
            self.encode(texture, ms)
        };
        let packets = result.with_context(|| "Failed to encode")?;
        let mut frames = Vec::new();
        #[cfg(windows)]
        frames.reserve_exact(packets.len());
        for frame in packets {
            frames.push(EncodedVideoFrame {
                data: Bytes::from(frame.data),
                pts: frame.pts,
                key: frame.key == 1,
                ..Default::default()
            });
        }
        if repeated && frames.is_empty() {
            return Ok(vf);
        }
        if frames.len() > 0 {
            let frames = EncodedVideoFrames {
                frames: frames.into(),
                ..Default::default()
            };
            match self.format {
                DataFormat::H264 => vf.set_h264s(frames),
                DataFormat::H265 => vf.set_h265s(frames),
                _ => bail!("{:?} not supported", self.format),
            }
            Ok(vf)
        } else {
            Err(anyhow!("no valid frame"))
        }
    }

    fn yuvfmt(&self) -> EncodeYuvFormat {
        // useless
        EncodeYuvFormat {
            pixfmt: Pixfmt::BGRA,
            w: self.ctx.d.width as _,
            h: self.ctx.d.height as _,
            stride: Vec::new(),
            u: 0,
            v: 0,
        }
    }

    #[cfg(feature = "vram")]
    fn input_texture(&self) -> bool {
        true
    }

    fn set_quality(&mut self, ratio: f32) -> ResultType<()> {
        let bitrate = Self::bitrate(
            self.ctx.f.data_format,
            self.ctx.d.width as _,
            self.ctx.d.height as _,
            ratio,
        );
        if bitrate > 0 {
            if self.encoder.set_bitrate((bitrate) as _).is_ok() {
                self.bitrate = bitrate;
            }
        }
        Ok(())
    }

    fn bitrate(&self) -> u32 {
        self.bitrate
    }

    fn support_changing_quality(&self) -> bool {
        true
    }

    fn latency_free(&self) -> bool {
        true
    }

    fn is_hardware(&self) -> bool {
        true
    }

    fn disable(&self) {
        HwCodecConfig::clear(true, true);
    }
}

impl VRamEncoder {
    pub fn try_get(device: &AdapterDevice, format: CodecFormat) -> Option<FeatureContext> {
        let v: Vec<_> = Self::available(format)
            .drain(..)
            .filter(|e| e.luid == device.luid)
            .collect();
        if v.len() > 0 {
            // prefer ffmpeg
            if let Some(ctx) = v.iter().find(|c| c.driver == Driver::FFMPEG) {
                return Some(ctx.clone());
            }
            Some(v[0].clone())
        } else {
            None
        }
    }

    pub fn available(format: CodecFormat) -> Vec<FeatureContext> {
        let fallbacks = FALLBACK_GDI_DISPLAYS.lock().unwrap().clone();
        if !fallbacks.is_empty() {
            log::info!("fallback gdi displays not empty: {fallbacks:?}");
            return vec![];
        }
        let not_use = ENOCDE_NOT_USE.lock().unwrap().clone();
        if not_use.values().any(|not_use| *not_use) {
            log::info!("currently not use vram encoders: {not_use:?}");
            return vec![];
        }
        let data_format = match format {
            CodecFormat::H264 => DataFormat::H264,
            CodecFormat::H265 => DataFormat::H265,
            _ => return vec![],
        };
        let v: Vec<_> = crate::hwcodec::HwCodecConfig::get()
            .vram_encode
            .drain(..)
            .filter(|c| c.driver == Driver::FFMPEG)
            .filter(|c| c.data_format == data_format)
            .collect();
        if crate::hwcodec::HwRamEncoder::try_get(format).is_some() {
            // has fallback, no need to require all adapters support
            v
        } else {
            let Ok(displays) = crate::Display::all() else {
                log::error!("failed to get displays");
                return vec![];
            };
            if displays.is_empty() {
                log::error!("no display found");
                return vec![];
            }
            let luids = displays
                .iter()
                .map(|d| d.adapter_luid())
                .collect::<Vec<_>>();
            if luids
                .iter()
                .all(|luid| v.iter().any(|f| Some(f.luid) == *luid))
            {
                v
            } else {
                log::info!("not all adapters support {data_format:?}, luids = {luids:?}");
                vec![]
            }
        }
    }

    pub fn encode(
        &mut self,
        texture: *mut c_void,
        ms: i64,
    ) -> ResultType<std::vec::Drain<'_, EncodeFrame>> {
        match self.encoder.encode(texture, ms) {
            Ok(frames) => Ok(frames.drain(..)),
            Err(code) => Err(anyhow!("VRAM encode failed: {}", code)),
        }
    }

    fn encode_repeat(&mut self, ms: i64) -> ResultType<std::vec::Drain<'_, EncodeFrame>> {
        match self.encoder.encode_repeat(ms) {
            Ok(frames) => Ok(frames.drain(..)),
            Err(code) => Err(anyhow!("VRAM repeat encode failed: {}", code)),
        }
    }

    pub fn bitrate(fmt: DataFormat, width: usize, height: usize, ratio: f32) -> u32 {
        crate::hwcodec::HwRamEncoder::calc_bitrate(width, height, ratio, fmt == DataFormat::H264)
    }

    pub fn set_not_use(video_service_name: String, not_use: bool) {
        log::info!("set {video_service_name} not use vram encode to {not_use}");
        ENOCDE_NOT_USE
            .lock()
            .unwrap()
            .insert(video_service_name, not_use);
    }

    pub fn set_fallback_gdi(video_service_name: String, fallback: bool) {
        if fallback {
            FALLBACK_GDI_DISPLAYS
                .lock()
                .unwrap()
                .insert(video_service_name);
        } else {
            FALLBACK_GDI_DISPLAYS
                .lock()
                .unwrap()
                .remove(&video_service_name);
        }
    }
}

pub struct VRamDecoder {
    decoder: Decoder,
    #[cfg(windows)]
    device: Option<crate::dxgi::DecoderDevice>,
}

// hwcodec waits for D3D11 completion with Sleep(1) after its short poll.
// A coarse Windows timer can turn that wait into an entire display interval.
// Limit the request to this decode batch, including all error returns.
#[cfg(windows)]
struct DecodeTimer;

#[cfg(windows)]
impl DecodeTimer {
    const PERIOD_MS: u32 = 1;

    fn request() -> Option<Self> {
        let rc = unsafe { winapi::um::timeapi::timeBeginPeriod(Self::PERIOD_MS) };
        if rc == winapi::um::mmsystem::TIMERR_NOERROR {
            Some(Self)
        } else {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(30),
                warn,
                "D3D11 decode timer unavailable ({rc}), using the default resolution"
            );
            None
        }
    }
}

#[cfg(windows)]
impl Drop for DecodeTimer {
    fn drop(&mut self) {
        let rc = unsafe { winapi::um::timeapi::timeEndPeriod(Self::PERIOD_MS) };
        if rc != winapi::um::mmsystem::TIMERR_NOERROR {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(30),
                warn,
                "Failed to release D3D11 decode timer ({rc})"
            );
        }
    }
}

// Each display has a dedicated video thread. Its synchronous presentation
// callback and subsequent decoder resets must agree until that thread exits.
thread_local! {
    static OUTPUT_FAILED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    static REGISTRATION_FAILED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

impl VRamDecoder {
    pub fn mark_output_failed() -> bool {
        !OUTPUT_FAILED.replace(true)
    }

    pub fn output_failed() -> bool {
        OUTPUT_FAILED.get() || REGISTRATION_FAILED.get()
    }

    // Refreshed from the display's live renderer at each keyframe. A new
    // window can register successfully even after the previous one failed.
    pub fn set_registration_failed(failed: bool) {
        REGISTRATION_FAILED.set(failed);
    }

    pub fn try_get(format: CodecFormat, luid: Option<i64>) -> Option<DecodeContext> {
        let v: Vec<_> = Self::available(format, luid);
        if v.len() > 0 {
            // prefer ffmpeg
            if let Some(ctx) = v.iter().find(|c| c.driver == Driver::FFMPEG) {
                return Some(ctx.clone());
            }
            Some(v[0].clone())
        } else {
            None
        }
    }

    pub fn available(format: CodecFormat, luid: Option<i64>) -> Vec<DecodeContext> {
        let luid = luid.unwrap_or_default();
        let data_format = match format {
            CodecFormat::H264 => DataFormat::H264,
            CodecFormat::H265 => DataFormat::H265,
            _ => return vec![],
        };
        crate::hwcodec::HwCodecConfig::get()
            .vram_decode
            .drain(..)
            .filter(|c| c.driver == Driver::FFMPEG)
            .filter(|c| c.data_format == data_format && c.luid == luid && luid != 0)
            .collect()
    }

    pub fn possible_available_without_check() -> (bool, bool) {
        if !enable_vram_option(false) {
            return (false, false);
        }
        let v = crate::hwcodec::HwCodecConfig::get().vram_decode;
        (
            v.iter()
                .any(|d| d.driver == Driver::FFMPEG && d.data_format == DataFormat::H264),
            v.iter()
                .any(|d| d.driver == Driver::FFMPEG && d.data_format == DataFormat::H265),
        )
    }

    pub fn new(format: CodecFormat, luid: Option<i64>) -> ResultType<Self> {
        let ctx = Self::try_get(format, luid).ok_or(anyhow!("Failed to get decode context"))?;
        log::info!("try create vram decoder: {ctx:?}");
        match Decoder::new(ctx) {
            Ok(decoder) => Ok(Self {
                decoder,
                #[cfg(windows)]
                device: None,
            }),
            Err(_) => {
                HwCodecConfig::clear(true, false);
                Err(anyhow!(format!(
                    "Failed to create decoder, format: {:?}",
                    format
                )))
            }
        }
    }

    #[cfg(windows)]
    pub(crate) fn reopen(mut self, format: CodecFormat, luid: Option<i64>) -> Option<Self> {
        if Self::output_failed()
            || !enable_vram_option(false)
            || Some(self.decoder.ctx.luid) != luid
        {
            return None;
        }
        let device = self.device.take()?;
        let mut ctx = Self::try_get(format, luid)?;
        if ctx.vendor != Driver::NV || ctx.driver != Driver::FFMPEG {
            return None;
        }
        drop(self);
        ctx.device = Some(device.prepare()?);
        // hwcodec takes its own COM reference. A failure here must still let
        // the caller try a fresh device before falling back to RAM.
        match Decoder::new(ctx) {
            Ok(decoder) => Some(Self {
                decoder,
                device: Some(device),
            }),
            Err(_) => {
                hbb_common::throttled_log!(
                    std::time::Duration::from_secs(30),
                    warn,
                    "Could not reuse D3D11 device for {format:?}, retrying with a new device"
                );
                None
            }
        }
    }

    pub(crate) fn decode_texture(
        &mut self,
        frames: &EncodedVideoFrames,
    ) -> ResultType<crate::ImageTexture> {
        // Keep decoding queued delta frames until the requested keyframe.
        // Starting a fresh RAM decoder with a delta would disable the codec.
        if Self::output_failed() && frames.frames.iter().any(|f| f.key) {
            bail!("D3D11 presentation failed");
        }
        #[cfg(windows)]
        let _timer = DecodeTimer::request();
        #[cfg(windows)]
        let device = self.device.take();
        let mut image = crate::ImageTexture::default();
        for packet in &frames.frames {
            let decoded = self.decoder.decode(&packet.data).map_err(|e| anyhow!(e))?;
            // A subsequent decode can replace the texture pool on a resolution change.
            let frame = decoded.last().context("no D3D11 frame")?;
            if frame.texture.is_null() || frame.width <= 0 || frame.height <= 0 {
                bail!("invalid D3D11 frame");
            }
            image = crate::ImageTexture {
                texture: frame.texture,
                w: frame.width as _,
                h: frame.height as _,
            };
        }
        if image.texture.is_null() {
            bail!("empty D3D11 frame batch");
        }
        #[cfg(windows)]
        if self.decoder.ctx.vendor == Driver::NV && self.decoder.ctx.driver == Driver::FFMPEG {
            // Only retain a healthy device after successful decoding. The
            // texture pointer is valid until the next call into hwcodec.
            self.device = device
                .or_else(|| unsafe { crate::dxgi::DecoderDevice::from_texture(image.texture) });
        }
        Ok(image)
    }

    pub fn decode<'a>(&'a mut self, data: &[u8]) -> ResultType<Vec<VRamDecoderImage<'a>>> {
        match self.decoder.decode(data) {
            Ok(v) => Ok(v.iter().map(|f| VRamDecoderImage { frame: f }).collect()),
            Err(e) => Err(anyhow!(e)),
        }
    }
}

pub struct VRamDecoderImage<'a> {
    pub frame: &'a DecodeFrame,
}

impl VRamDecoderImage<'_> {}

pub(crate) fn check_available_vram() -> (Vec<FeatureContext>, Vec<DecodeContext>, String) {
    let d = DynamicContext {
        device: None,
        width: 1280,
        height: 720,
        kbitrate: 5000,
        framerate: 60,
        gop: MAX_GOP as _,
    };
    let encoders = encode::available(d);
    let decoders = decode::available();
    let available = Available {
        e: encoders.clone(),
        d: decoders.clone(),
    };
    (
        encoders,
        decoders,
        available.serialize().unwrap_or_default(),
    )
}
